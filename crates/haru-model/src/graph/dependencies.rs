//! A convergent view over independently synchronized task documents.
//! Visit stable IDs in lexical order and exclude exactly the edges pointing
//! back into the active DFS stack. Never write the decision into Loro.
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet, HashMap};

#[derive(Default)]
pub struct Dependencies<'a> {
    pub conflicts: BTreeMap<&'a str, BTreeSet<&'a str>>,
}

impl<'a> Dependencies<'a> {
    pub fn new(rows: &'a [Value]) -> Self {
        let mut graph = BTreeMap::new();
        for row in rows {
            if row["trashed"] == true || row.get("kind").is_some() {
                continue;
            }
            let Some(id) = row["id"].as_str() else {
                continue;
            };
            for dep in raw(row) {
                graph.entry(dep).or_insert_with(Vec::new).push(id);
            }
        }
        for targets in graph.values_mut() {
            targets.sort_unstable();
            targets.dedup();
        }
        let mut result = Self::default();
        let mut active = HashMap::new();
        for &root in graph.keys() {
            if active.contains_key(root) {
                continue;
            }
            active.insert(root, true);
            let mut stack = vec![(root, 0)];
            while let Some((source, i)) = stack.pop() {
                let Some(&target) = graph.get(source).and_then(|v| v.get(i)) else {
                    active.insert(source, false);
                    continue;
                };
                stack.push((source, i + 1));
                match active.get(target) {
                    Some(true) => {
                        result.conflicts.entry(target).or_default().insert(source);
                    }
                    Some(false) => {}
                    None => {
                        active.insert(target, true);
                        stack.push((target, 0));
                    }
                }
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
