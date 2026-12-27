use crate::Result;
use haru_api::graph::*;
use std::collections::{BTreeMap, BTreeSet, VecDeque};

trait GraphLayoutEngine {
    fn position(&self, nodes: &mut [Node], levels: &[usize], w: f64, h: f64);
}

struct Layered<'a> {
    next: &'a [Vec<usize>],
    vertical: bool,
}
impl GraphLayoutEngine for Layered<'_> {
    fn position(&self, nodes: &mut [Node], levels: &[usize], w: f64, h: f64) {
        let mut ranks = vec![Vec::new(); levels.iter().max().copied().unwrap_or(0) + 1];
        let mut previous = vec![vec![]; nodes.len()];
        let mut slot = vec![0.; nodes.len()];
        for (i, &rank) in levels.iter().enumerate() {
            slot[i] = ranks[rank].len() as f64;
            ranks[rank].push(i);
            for &child in &self.next[i] {
                previous[child].push(i)
            }
        }
        // Alternating barycenter sweeps keep connected lanes together.
        // Stable sorting preserves ID order whenever neighbors tie.
        for forward in [true, false, true] {
            let links = if forward { &previous[..] } else { self.next };
            let mut reorder = |rank: &mut Vec<usize>| {
                let center = |i: usize| {
                    if links[i].is_empty() {
                        slot[i]
                    } else {
                        links[i].iter().map(|&j| slot[j]).sum::<f64>() / links[i].len() as f64
                    }
                };
                rank.sort_by(|&a, &b| center(a).total_cmp(&center(b)));
                for (position, &i) in rank.iter().enumerate() {
                    slot[i] = position as f64;
                }
            };
            if forward {
                ranks.iter_mut().for_each(&mut reorder)
            } else {
                ranks.iter_mut().rev().for_each(&mut reorder)
            }
        }
        for (i, node) in nodes.iter_mut().enumerate() {
            let rank = levels[i] as f64;
            let (col, row) = if self.vertical {
                (slot[i], rank)
            } else {
                (rank, slot[i])
            };
            node.x = col * (w + if self.vertical { 24. } else { 74. });
            node.y = row * (h + if self.vertical { 60. } else { 30. });
        }
    }
}

struct Radial;
impl GraphLayoutEngine for Radial {
    fn position(&self, nodes: &mut [Node], levels: &[usize], w: f64, h: f64) {
        let mut rings = BTreeMap::new();
        for (node, &distance) in nodes.iter_mut().zip(levels) {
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
    }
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
        .map(|(i, n)| (n.key.clone(), i))
        .collect();
    let mut incoming = vec![0; count];
    let mut outgoing = vec![vec![]; count];
    let mut levels = vec![0; count];
    for e in &g.edges {
        let (a, b) = (index[&e.source], index[&e.target]);
        outgoing[a].push(b);
        incoming[b] += 1;
        if !layered {
            outgoing[b].push(a)
        }
    }
    let engine: &dyn GraphLayoutEngine = if layered {
        let mut queue: BTreeSet<_> = (0..count).filter(|&i| incoming[i] == 0).collect();
        let mut cost = vec![0u64; count];
        let mut parent = vec![None; count];
        let mut complete = !g.truncated;
        while let Some(i) = queue.pop_first() {
            let node = &g.nodes[i];
            g.order.push(node.key.clone());
            if node.state == NodeState::Ready {
                g.ready.push(node.key.clone());
            }
            if let Some(d) = durations.get(&node.key) {
                cost[i] = cost[i].checked_add(*d).ok_or("Duration overflow")?
            } else {
                complete = false
            }
            for &j in &outgoing[i] {
                levels[j] = levels[j].max(levels[i] + 1);
                if cost[i] > cost[j] {
                    cost[j] = cost[i];
                    parent[j] = Some(i)
                }
                incoming[j] -= 1;
                if incoming[j] == 0 {
                    queue.insert(j);
                }
            }
        }
        if g.order.len() != count {
            return Err("Dependency graph is cyclic".into());
        }
        // Propagate the focused task's active blockers back through the
        // topological order. Completed tasks terminate a blocking path.
        let mut blocking = vec![false; count];
        if let Some(&root) = focus.as_ref().and_then(|k| index.get(k)) {
            blocking[root] = g.nodes[root].state == NodeState::Blocked;
            for key in g.order.iter().rev() {
                let i = index[key];
                if g.nodes[i].state != NodeState::Completed
                    && outgoing[i].iter().any(|&j| blocking[j])
                {
                    blocking[i] = true;
                }
            }
            for e in &mut g.edges {
                e.blocking = blocking[index[&e.source]] && blocking[index[&e.target]];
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
        &Layered {
            vertical,
            next: &outgoing,
        }
    } else {
        let root = focus.and_then(|f| index.get(&f).copied()).unwrap_or(0);
        levels.fill(usize::MAX);
        levels[root] = 0;
        let mut queue = VecDeque::from([root]);
        while let Some(i) = queue.pop_front() {
            for &next in &outgoing[i] {
                if levels[next] == usize::MAX {
                    levels[next] = levels[i] + 1;
                    queue.push_back(next)
                }
            }
        }
        &Radial
    };
    let (w, h) = (g.card_width, g.card_height);
    engine.position(&mut g.nodes, &levels, w, h);
    let left = g.nodes.iter().map(|n| n.x).fold(0., f64::min) - 44.;
    let top = g.nodes.iter().map(|n| n.y).fold(0., f64::min) - 44.;
    for n in &mut g.nodes {
        n.x -= left;
        n.y -= top;
        g.width = g.width.max(n.x + w + 44.);
        g.height = g.height.max(n.y + h + 44.);
    }
    for edge in &mut g.edges {
        let (a, b) = (index[&edge.source], index[&edge.target]);
        let (source, target) = (&g.nodes[a], &g.nodes[b]);
        let (x, y) = (source.x + w / 2., source.y + h / 2.);
        let (u, v) = (target.x + w / 2., target.y + h / 2.);
        edge.points = if !layered {
            if a == b {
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
            }
        } else if vertical {
            let (start, end) = (y + h / 2., v - h / 2.);
            if levels[b] > levels[a] + 1 {
                vec![
                    [x, start],
                    [x, start + 20.],
                    [20., start + 20.],
                    [20., end - 20.],
                    [u, end - 20.],
                    [u, end],
                ]
            } else {
                vec![
                    [x, start],
                    [x, (start + end) / 2.],
                    [u, (start + end) / 2.],
                    [u, end],
                ]
            }
        } else {
            let (start, end) = (x + w / 2., u - w / 2.);
            if levels[b] > levels[a] + 1 {
                vec![
                    [start, y],
                    [start + 24., y],
                    [start + 24., 20.],
                    [end - 24., 20.],
                    [end - 24., v],
                    [end, v],
                ]
            } else {
                vec![
                    [start, y],
                    [(start + end) / 2., y],
                    [(start + end) / 2., v],
                    [end, v],
                ]
            }
        };
    }
    Ok(())
}
