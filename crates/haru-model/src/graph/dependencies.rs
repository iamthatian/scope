//! A convergent view over independently synchronized task documents.
//! Visit stable IDs in lexical order and exclude exactly the edges pointing
//! back into the active DFS stack. Never write the decision into Loro.
use petgraph::{graph::DiGraph, visit::DfsPostOrder};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet, HashMap};

#[derive(Default)]
pub struct Dependencies<'a> {
    pub conflicts: BTreeMap<&'a str, BTreeSet<&'a str>>,
}

impl<'a> Dependencies<'a> {
    pub fn new(rows: &'a [Value]) -> Self {
        let mut edges = Vec::new();
        for row in rows {
            if row["trashed"] == true || row.get("kind").is_some() {
                continue;
            }
            if let Some(id) = row["id"].as_str() {
                edges.extend(raw(row).map(|dep| (dep, id)));
            }
        }
        if edges.is_empty() {
            return Self::default();
        }
        // DiGraph enumerates outgoing edges in reverse insertion order.
        // DfsPostOrder pushes them onto a LIFO stack, restoring lexical order.
        edges.sort_unstable();
        edges.dedup();
        let mut graph = DiGraph::<&str, ()>::with_capacity(rows.len(), edges.len());
        let mut index = HashMap::with_capacity(rows.len());
        for &(a, b) in &edges {
            let source = *index.entry(a).or_insert_with(|| graph.add_node(a));
            let target = *index.entry(b).or_insert_with(|| graph.add_node(b));
            graph.add_edge(source, target, ());
        }
        let mut dfs = DfsPostOrder::empty(&graph);
        let mut finish = vec![0; graph.node_count()];
        let mut time = 0;
        for &(source, _) in &edges {
            let root = index[source];
            if finish[root.index()] != 0 {
                continue;
            }
            dfs.move_to(root);
            while let Some(node) = dfs.next(&graph) {
                time += 1;
                finish[node.index()] = time;
            }
        }
        // An edge to a DFS ancestor finishes at or after its source.
        // This identifies the same conflicts without recursive calls on
        // unbounded replica histories or relying on the layout engine.
        let mut result = Self::default();
        for (source, target) in graph.raw_edges().iter().map(|e| (e.source(), e.target())) {
            if finish[source.index()] <= finish[target.index()] {
                result
                    .conflicts
                    .entry(graph[target])
                    .or_default()
                    .insert(graph[source]);
            }
        }
        result
    }
    pub fn effective(&self, row: &'a Value) -> impl Iterator<Item = &'a str> + '_ {
        let excluded = self.conflicts.get(row["id"].as_str().unwrap_or(""));
        raw(row).filter(move |d| !excluded.is_some_and(|s| s.contains(d)))
    }
}
fn raw(row: &Value) -> impl Iterator<Item = &str> {
    row["dependencies"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
}
