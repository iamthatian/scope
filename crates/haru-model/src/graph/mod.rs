//! Relationships are projections of existing records, never a second source of truth.
mod dependencies;
mod layout;
mod references;
use crate::{Domain, Result};
pub use dependencies::Dependencies;
pub use haru_api::graph::Relation;
use haru_api::{graph::*, Graph};
use petgraph::{
    graphmap::DiGraphMap,
    visit::{Bfs, VisitMap, Visitable},
};
pub use references::{references, Reference};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

const LIMIT: usize = 500;
type Edges = BTreeMap<(String, String, Relation), Option<String>>;
pub struct Incoming {
    pub domain: Domain,
    pub source: String,
    pub target: String,
    pub kind: Relation,
}

fn key(domain: Domain, id: &str) -> String {
    format!("{}/{}", domain.name(), id)
}

fn linked(domain: Domain, id: &str, state: NodeState) -> Node {
    Node {
        key: key(domain, id),
        domain,
        id: id.to_owned(),
        title: format!(
            "{} · {}",
            domain.name(),
            id.chars().take(8).collect::<String>()
        ),
        state,
        revision: None,
        x: 0.,
        y: 0.,
    }
}

fn neighborhood(
    edges: &Edges,
    roots: &[String],
    depth: u8,
    direction: Direction,
    dag: bool,
) -> BTreeMap<String, u8> {
    let mut distances = BTreeMap::new();
    if roots.is_empty() || depth == 0 || edges.is_empty() {
        return roots.iter().cloned().map(|k| (k, 0)).collect();
    }
    // For a DAG, walk upstream and downstream independently. Crossing from
    // parents to siblings would otherwise bring unrelated branches into focus.
    let passes = if dag && direction == Direction::Both {
        &[Direction::Incoming, Direction::Outgoing][..]
    } else {
        std::slice::from_ref(&direction)
    };
    for &pass in passes {
        let mut graph = DiGraphMap::<&str, ()>::new();
        for (a, b, _) in edges.keys() {
            if pass != Direction::Incoming {
                graph.add_edge(a, b, ());
            }
            if pass != Direction::Outgoing {
                graph.add_edge(b, a, ());
            }
        }
        let mut bfs = Bfs {
            stack: Default::default(),
            discovered: graph.visit_map(),
        };
        for root in roots {
            if bfs.discovered.visit(root.as_str()) {
                bfs.stack.push_back(root.as_str());
            }
        }
        for level in 0..=depth {
            if bfs.stack.is_empty() {
                break;
            }
            for _ in 0..bfs.stack.len() {
                let id = bfs.next(&graph).expect("nonempty BFS frontier");
                let distance = distances.entry(id.to_owned()).or_insert(level);
                *distance = (*distance).min(level);
            }
        }
    }
    distances
}

pub fn snapshot(
    domain: Domain,
    rows: &[Value],
    query: &Graph,
    incoming: Vec<Incoming>,
) -> Result<Snapshot> {
    let tasks = domain == Domain::Tasks;
    // Native spatial clients measure their own labels and place components locally.
    let spatial = query.flow == Some(Flow::Spatial);
    let mode = query.projection.unwrap_or(if tasks {
        Projection::Dependencies
    } else {
        Projection::Backlinks
    });
    let layered = mode == Projection::Dependencies;
    if !tasks && layered {
        return Err("Dependencies require Tasks".into());
    }
    if query.depth.is_some_and(|n| n > MAX_DEPTH) {
        return Err("Maximum graph depth is 12".into());
    }
    let projected =
        tasks.then(|| crate::hierarchy::project_tasks(std::borrow::Cow::Borrowed(rows)).0);
    let rows = projected.as_deref().unwrap_or(rows);
    let dag = Dependencies::new(if tasks { rows } else { &[] });
    let mut nodes = BTreeMap::new();
    let mut edges = Edges::new();
    let mut durations = BTreeMap::new();
    let mut conflicts = Vec::new();
    let mut roots = Vec::new();
    let ids = query
        .ids
        .as_ref()
        .map(|v| v.iter().collect::<BTreeSet<_>>());
    let mut active = BTreeMap::new();
    let mut sequential = std::collections::HashSet::new();
    let mut started = BTreeSet::new();
    for row in rows {
        if row["trashed"] == true || row["removed"] == true {
            continue;
        }
        let Some(id) = row["id"].as_str() else {
            continue;
        };
        if row.get("kind").is_none() {
            active.insert(id, row);
        } else if row["kind"] == "project" {
            if row["sequential"] == true {
                sequential.insert(id);
            }
            for stage in row["planning"]["stages"]
                .as_array()
                .into_iter()
                .flatten()
                .filter(|s| s["category"] == "started")
            {
                for field in ["id", "name"] {
                    if let Some(value) = stage[field].as_str() {
                        started.insert((id, value));
                    }
                }
            }
        }
    }
    let canonical: BTreeMap<_, _> = active
        .keys()
        .map(|id| (id.to_ascii_uppercase(), *id))
        .collect();
    let first = crate::tasks::sequential_heads(rows, &sequential)?;
    for row in rows {
        let Some(id) = row["id"].as_str() else {
            continue;
        };
        let project = tasks
            && !spatial
            && row["kind"] == "project"
            && mode == Projection::All
            && row["removed"] != true;
        if !project && !active.contains_key(id) {
            continue;
        }
        let k = key(domain, id);
        let mut node = linked(domain, id, NodeState::Linked);
        node.revision = row["revision"].as_i64();
        let title = row[if project { "name" } else { "title" }]
            .as_str()
            .filter(|s| !s.trim().is_empty())
            .or_else(|| row["body"].as_str()?.lines().find(|s| !s.trim().is_empty()))
            .unwrap_or("Untitled");
        node.title = references::preview(title, 100);
        if project {
            node.state = NodeState::Project
        } else if tasks {
            let deferred = row["collectionID"]
                .as_str()
                .and_then(|p| first.get(&(p, row["parentID"].as_str())))
                .is_some_and(|(_, current)| *current != id);
            node.state = if row["completed"].is_number() {
                NodeState::Completed
            } else if row["canceled"].is_number() {
                NodeState::Canceled
            } else if deferred
                || row["waiting"] == true
                || dag
                    .effective(row)
                    .any(|d| active.get(d).is_none_or(|r| !r["completed"].is_number()))
            {
                NodeState::Blocked
            } else if row["someday"] == true {
                NodeState::Someday
            } else if row["focusStart"].is_number()
                || matches!(row["status"].as_str(), Some("In progress" | "started"))
                || started.contains(&(
                    row["collectionID"].as_str().unwrap_or(""),
                    row["status"].as_str().unwrap_or(""),
                ))
            {
                NodeState::InProgress
            } else {
                NodeState::Ready
            };
            if let Some(minutes) = crate::task_date::estimate(row).filter(|m| *m > 0) {
                durations.insert(k.clone(), minutes);
            }
            if mode != Projection::Backlinks {
                for dep in dag.effective(row) {
                    let source = key(domain, dep);
                    if !active.contains_key(dep) {
                        nodes.insert(source.clone(), linked(domain, dep, NodeState::Unavailable));
                    }
                    edges.insert((source, k.clone(), Relation::Blocks), None);
                }
                for dep in dag.conflicts.get(id).into_iter().flatten() {
                    conflicts.push(Edge {
                        source: key(domain, dep),
                        target: k.clone(),
                        kind: Relation::Blocks,
                        context: None,
                        points: vec![],
                        blocking: false,
                    });
                }
            }
        }
        if !layered {
            for r in references(row) {
                if r.domain == Domain::Journal && domain != Domain::Journal {
                    continue;
                }
                let target = if r.domain == domain {
                    let Some(id) = canonical.get(&r.id.to_ascii_uppercase()) else {
                        continue;
                    };
                    key(domain, id)
                } else {
                    let target = key(r.domain, &r.id);
                    nodes
                        .entry(target.clone())
                        .or_insert_with(|| linked(r.domain, &r.id, NodeState::Linked));
                    target
                };
                edges
                    .entry((k.clone(), target, r.kind))
                    .or_insert(r.context);
            }
            if mode == Projection::All {
                if let Some(parent) = row["parentID"].as_str() {
                    edges.insert((key(domain, parent), k.clone(), Relation::ParentOf), None);
                }
                if tasks {
                    if let Some(p) = row["collectionID"].as_str().filter(|_| !spatial) {
                        edges.insert((key(domain, p), k.clone(), Relation::ParentOf), None);
                    }
                    if let Some(orig) = row["duplicateOf"].as_str() {
                        edges.insert((k.clone(), key(domain, orig), Relation::DuplicateOf), None);
                    }
                }
            }
        }
        if query.focus.as_ref().map_or_else(
            || {
                ids.as_ref().is_none_or(|ids| ids.contains(&node.id))
                    && query
                        .projectID
                        .as_ref()
                        .is_none_or(|p| row["collectionID"] == p.as_str() || p == id)
            },
            |focus| focus == id,
        ) {
            roots.push(k.clone())
        }
        nodes.insert(k, node);
    }
    if !layered && domain != Domain::Journal {
        for r in incoming {
            if r.domain == domain
                || r.domain == Domain::Journal
                || !active.contains_key(r.target.as_str())
            {
                continue;
            }
            let source = key(r.domain, &r.source);
            nodes
                .entry(source.clone())
                .or_insert_with(|| linked(r.domain, &r.source, NodeState::Linked));
            edges.insert((source, key(domain, &r.target), r.kind), None);
        }
    }
    if query.focus.is_some() && roots.is_empty() {
        return Err("Item unavailable".into());
    }
    nodes.retain(|_, n| {
        query.domains.as_ref().is_none_or(|v| v.contains(&n.domain))
            && !(query.hide_completed == Some(true)
                && n.state == NodeState::Completed
                && query.focus.as_ref() != Some(&n.id))
    });
    roots.retain(|k| nodes.contains_key(k));
    edges.retain(|(a, b, r), _| {
        nodes.contains_key(a)
            && nodes.contains_key(b)
            && query.relations.as_ref().is_none_or(|v| v.contains(r))
    });
    let depth = query
        .depth
        .unwrap_or(if query.focus.is_some() { 2 } else { 1 });
    // Unfiltered snapshots already include every visible node.
    let distances = if roots.len() == nodes.len() {
        roots.into_iter().map(|k| (k, 0)).collect()
    } else {
        neighborhood(
            &edges,
            &roots,
            depth,
            query.direction.unwrap_or(Direction::Both),
            layered,
        )
    };
    let mut chosen: Vec<_> = distances.iter().map(|(id, d)| (*d, id)).collect();
    chosen.sort_unstable();
    let limit = if spatial { 2000 } else { LIMIT };
    let truncated = chosen.len() > limit;
    let selected: BTreeSet<_> = chosen.into_iter().take(limit).map(|(_, k)| k).collect();
    nodes.retain(|k, _| selected.contains(k));
    conflicts.retain(|e| nodes.contains_key(&e.target));
    conflicts.sort_by(|a, b| (&a.source, &a.target).cmp(&(&b.source, &b.target)));
    let edges = edges
        .into_iter()
        .filter(|((a, b, _), _)| nodes.contains_key(a) && nodes.contains_key(b))
        .map(|((source, target, kind), context)| Edge {
            source,
            target,
            kind,
            context,
            points: vec![],
            blocking: false,
        })
        .collect();
    let mut graph = Snapshot {
        nodes: nodes.into_values().collect(),
        edges,
        conflicts,
        order: vec![],
        ready: vec![],
        critical_path: vec![],
        critical_minutes: None,
        width: 0.,
        height: 0.,
        card_width: 184.,
        card_height: 76.,
        truncated,
    };
    layout::arrange(
        &mut graph,
        layered,
        query.flow,
        query.focus.as_ref().map(|s| key(domain, s)),
        durations,
    )?;
    Ok(graph)
}

#[cfg(test)]
mod tests;
