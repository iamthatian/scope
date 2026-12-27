//! The renderer consumes top-left card origins and absolute edge waypoints.
//! Semantics and the execution order are independent of Dagre's rank choices.
use crate::Result;
use haru_api::graph::*;
use petgraph::{
    algo::{dijkstra, toposort},
    graphmap::DiGraphMap,
};
use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex},
};

type Endpoints = Vec<(usize, usize)>;
trait GraphLayoutEngine {
    fn layout(&self, g: &mut Snapshot, edges: Endpoints) -> Result<()>;
}

pub(super) fn arrange(
    g: &mut Snapshot,
    layered: bool,
    vertical: bool,
    focus: Option<String>,
    durations: BTreeMap<String, u64>,
) -> Result<()> {
    let count = g.nodes.len();
    if count == 0 {
        return Ok(());
    }
    let index: BTreeMap<_, _> = g
        .nodes
        .iter()
        .enumerate()
        .map(|(i, n)| (n.key.as_str(), i))
        .collect();
    // Keep endpoint pairs in snapshot order, including multiple kinds
    // of reference between the same entities.
    let edges: Endpoints = g
        .edges
        .iter()
        .map(|e| (index[e.source.as_str()], index[e.target.as_str()]))
        .collect();
    let root = focus.as_deref().and_then(|s| index.get(s)).copied();
    if layered {
        let mut network = DiGraphMap::<usize, ()>::with_capacity(count, edges.len());
        // Reverse insertion keeps independent tasks in ascending ID order.
        for i in (0..count).rev() {
            network.add_node(i);
        }
        network.extend(edges.iter().copied());
        let order = toposort(&network, None).map_err(|_| "Dependency graph is cyclic")?;
        let mut cost = vec![0u64; count];
        let mut parent = vec![None; count];
        let mut complete = !g.truncated;
        for &i in &order {
            let node = &g.nodes[i];
            g.order.push(node.key.clone());
            if node.state == NodeState::Ready {
                g.ready.push(node.key.clone());
            }
            if let Some(d) = durations.get(&node.key) {
                cost[i] = cost[i].checked_add(*d).ok_or("Duration overflow")?;
            } else {
                complete = false
            }
            for j in network.neighbors(i) {
                if cost[i] > cost[j] || (cost[i] == cost[j] && parent[j].is_some_and(|p| i < p)) {
                    cost[j] = cost[i];
                    parent[j] = Some(i);
                }
            }
        }
        // Completed prerequisites terminate a blocking path.
        if let Some(root) = root {
            let mut blocking = vec![false; count];
            blocking[root] = g.nodes[root].state == NodeState::Blocked;
            for &i in order.iter().rev() {
                if g.nodes[i].state != NodeState::Completed
                    && network.neighbors(i).any(|j| blocking[j])
                {
                    blocking[i] = true;
                }
            }
            for edge in &mut g.edges {
                edge.blocking =
                    blocking[index[edge.source.as_str()]] && blocking[index[edge.target.as_str()]];
            }
        }
        if complete {
            let mut cursor = (0..count).max_by_key(|&i| cost[i]);
            g.critical_minutes = cursor.map(|i| cost[i]);
            while let Some(i) = cursor {
                g.critical_path.push(g.nodes[i].key.clone());
                cursor = parent[i];
            }
            g.critical_path.reverse();
        }
        Dagre { vertical }.layout(g, edges)
    } else {
        Radial {
            root: root.unwrap_or(0),
        }
        .layout(g, edges)
    }
}

struct Dagre {
    vertical: bool,
}
impl GraphLayoutEngine for Dagre {
    fn layout(&self, g: &mut Snapshot, edges: Endpoints) -> Result<()> {
        let shape = Shape {
            count: g.nodes.len(),
            vertical: self.vertical,
            w: g.card_width,
            h: g.card_height,
            edges,
        };
        let geometry = shape.geometry()?;
        (g.width, g.height) = geometry.bounds;
        for (node, &(x, y)) in g.nodes.iter_mut().zip(&geometry.origins) {
            (node.x, node.y) = (x, y);
        }
        for (edge, path) in g.edges.iter_mut().zip(&geometry.paths) {
            edge.points.clone_from(path);
        }
        Ok(())
    }
}

// Dense numeric IDs avoid collisions with Dagre's synthetic nodes. Retain
// geometry alone on status/title edits, never user IDs, text or private rows.
#[derive(PartialEq)]
struct Shape {
    count: usize,
    vertical: bool,
    w: f64,
    h: f64,
    edges: Vec<(usize, usize)>,
}
struct Geometry {
    bounds: (f64, f64),
    origins: Vec<(f64, f64)>,
    paths: Vec<Vec<[f64; 2]>>,
}

impl Shape {
    fn geometry(self) -> Result<Arc<Geometry>> {
        static LAST: Mutex<Option<(Shape, Arc<Geometry>)>> = Mutex::new(None);
        if let Some((_, geometry)) = LAST.lock().unwrap().as_ref().filter(|(s, _)| s == &self) {
            return Ok(Arc::clone(geometry));
        }
        // Dagre 0.1 uses recursive walks. Swift concurrency worker stacks
        // are small, so isolate these passes on a bounded, larger stack.
        let geometry = std::thread::scope(|scope| {
            std::thread::Builder::new()
                .name("haru-dagre".into())
                .stack_size(16 * 1024 * 1024)
                .spawn_scoped(scope, || self.solve())
                .map_err(|_| "Unable to start graph layout")?
                .join()
                .map_err(|_| "Graph layout failed")?
        })?;
        let geometry = Arc::new(geometry);
        *LAST.lock().unwrap() = Some((self, Arc::clone(&geometry)));
        Ok(geometry)
    }

    fn solve(&self) -> std::result::Result<Geometry, &'static str> {
        use dagre_rust::{
            layout_with_opts, EdgeLabel, GraphLabel, LayoutGraph, LayoutOpts, NodeLabel, RankDir,
            Ranker,
        };
        // Dagre splits a long edge into a chain of synthetic nodes. The
        // visible card limit alone permits millions of these on a dense DAG.
        const MAX_DUMMIES: usize = 4096;
        const DENSE: &str =
            "Too many dependency routes. Focus on a task or reduce the graph depth.";
        if self.edges.len() > MAX_DUMMIES {
            return Err(DENSE);
        }
        let mut dag = LayoutGraph::new();
        dag.set_graph(GraphLabel {
            rankdir: if self.vertical {
                RankDir::TB
            } else {
                RankDir::LR
            },
            rankdir_explicit: true,
            // Dagre 0.1 breaks equal-width alignment ties using hash
            // iteration. Pin one pass so a cold layout stays reproducible.
            align: Some(dagre_rust::Align::UL),
            ranker: Ranker::LongestPath,
            ranksep: if self.vertical { 60. } else { 74. },
            nodesep: if self.vertical { 24. } else { 30. },
            marginx: 44.,
            marginy: 44.,
            ..Default::default()
        });
        let ids: Vec<_> = (0..self.count).map(|i| format!("n{i}")).collect();
        for id in &ids {
            dag.set_node(
                id,
                Some(NodeLabel {
                    width: self.w,
                    height: self.h,
                    ..Default::default()
                }),
            );
        }
        for &(a, b) in &self.edges {
            dag.set_edge(&ids[a], &ids[b], Some(EdgeLabel::default()), None);
        }
        if self.edges.len() * self.count * 2 > MAX_DUMMIES {
            // The label pass doubles rank distances for unit-length edges.
            dagre_rust::rank::rank(&mut dag);
            let rank = |i: usize| dag.node(&ids[i]).and_then(|n| n.rank).unwrap_or_default();
            let dummies: usize = self
                .edges
                .iter()
                .map(|&(a, b)| (rank(b) - rank(a)) as usize * 2 - 1)
                .sum();
            if dummies > MAX_DUMMIES {
                return Err(DENSE);
            }
        }
        // A forest with at most one prerequisite per node has no
        // converging branches to reorder in a chain or star.
        let mut seen_target = vec![false; self.count];
        let simple = self
            .edges
            .iter()
            .all(|&(_, b)| !std::mem::replace(&mut seen_target[b], true));
        layout_with_opts(
            &mut dag,
            &LayoutOpts {
                disable_optimal_order_heuristic: simple,
            },
        );
        let (width, height) = (dag.graph().width, dag.graph().height);
        let mut origins = Vec::with_capacity(self.count);
        let mut paths = Vec::with_capacity(self.edges.len());
        for id in &ids {
            let node = dag.node(id).ok_or("Missing graph node")?;
            let x = node.x.ok_or("Missing graph coordinate")? - self.w / 2.;
            let y = node.y.ok_or("Missing graph coordinate")? - self.h / 2.;
            if !(x >= 0. && y >= 0. && x + self.w <= width && y + self.h <= height) {
                return Err("Invalid node bounds");
            }
            origins.push((x, y));
        }
        for &(a, b) in &self.edges {
            let points = &dag
                .edge(&ids[a], &ids[b], None)
                .ok_or("Missing graph edge")?
                .points;
            let mut path: Vec<_> = points.iter().map(|p| [p.x, p.y]).collect();
            path.dedup();
            if path.len() < 2 || path.iter().any(|[x, y]| !x.is_finite() || !y.is_finite()) {
                return Err("Invalid edge route");
            }
            // Dagre intersects rays with the entire rectangle. A steep
            // first or last segment can then cut through a sibling in
            // the same rank. Keep the waypoints and attach inside the
            // straight part of the facing card edge, clear of its corners.
            let last = path.len() - 1;
            for (i, (x, y)) in [(0, origins[a]), (last, origins[b])] {
                let [px, py] = path[i];
                path[i] = if self.vertical {
                    [
                        px.clamp(x + 12., x + self.w - 12.),
                        if i == 0 { y + self.h } else { y },
                    ]
                } else {
                    [
                        if i == 0 { x + self.w } else { x },
                        py.clamp(y + 12., y + self.h - 12.),
                    ]
                };
            }
            paths.push(path);
        }
        Ok(Geometry {
            bounds: (width, height),
            origins,
            paths,
        })
    }
}

struct Radial {
    root: usize,
}
impl GraphLayoutEngine for Radial {
    fn layout(&self, g: &mut Snapshot, edges: Endpoints) -> Result<()> {
        let network =
            petgraph::graphmap::UnGraphMap::<usize, ()>::from_edges(edges.iter().copied());
        let distances = dijkstra(&network, self.root, None, |_| 1usize);
        let (w, h) = (g.card_width, g.card_height);
        let mut rings = BTreeMap::new();
        for (i, node) in g.nodes.iter_mut().enumerate() {
            let distance = distances.get(&i).copied().unwrap_or(usize::MAX);
            rings.entry(distance).or_insert_with(Vec::new).push(node);
        }
        let mut radius = 0.0_f64;
        for (distance, ring) in rings {
            if distance == 0 {
                continue;
            }
            // Unit-square coordinates. A chord >= sqrt(2) guarantees no
            // pair of card rectangles can overlap, even on the diagonal.
            let count = ring.len() as f64;
            radius = (radius + 1.5).max(0.75 / (std::f64::consts::PI / count.max(2.)).sin());
            for (i, node) in ring.into_iter().enumerate() {
                let angle = std::f64::consts::TAU * i as f64 / count;
                node.x = radius * w * angle.cos();
                node.y = radius * h * angle.sin();
            }
        }
        let left = g.nodes.iter().map(|n| n.x).fold(0., f64::min) - 44.;
        let top = g.nodes.iter().map(|n| n.y).fold(0., f64::min) - 44.;
        for n in &mut g.nodes {
            n.x -= left;
            n.y -= top;
            g.width = g.width.max(n.x + w + 44.);
            g.height = g.height.max(n.y + h + 44.);
        }
        for (edge, (a, b)) in g.edges.iter_mut().zip(edges) {
            let (source, target) = (&g.nodes[a], &g.nodes[b]);
            let (x, y) = (source.x + w / 2., source.y + h / 2.);
            let (u, v) = (target.x + w / 2., target.y + h / 2.);
            edge.points = if a == b {
                vec![
                    [x, y - h / 2.],
                    [x, y - h / 2. - 20.],
                    [x + w / 2. + 20., y - h / 2. - 20.],
                    [x + w / 2. + 20., y],
                    [x + w / 2., y],
                ]
            } else {
                let scale = 0.5 / ((u - x).abs() / w).max((v - y).abs() / h);
                let (dx, dy) = ((u - x) * scale, (v - y) * scale);
                let length = (u - x).hypot(v - y);
                let mid = [
                    (x + u) / 2. - (v - y) * 12. / length,
                    (y + v) / 2. + (u - x) * 12. / length,
                ];
                vec![[x + dx, y + dy], mid, [u - dx, v - dy]]
            };
        }
        Ok(())
    }
}
