//! Structural validation uses raw task relationships, including hidden, completed
//! and trashed tasks. Presentation may resolve replicated conflicts differently.
use crate::{Error, Result, MAX_TASK_DEPTH};
use std::collections::HashMap;

pub type Parents = HashMap<String, Option<String>>;
type Depth = std::result::Result<usize, &'static str>;

/// Validate the whole post-transaction forest. An existing over-depth branch
/// may be repaired incrementally, but no individual task may get deeper past
/// the limit. Assignments are folded before checking, independent of row order.
pub fn validate_changes(mut parents: Parents, changes: Parents) -> Result<()> {
    let before = depths(&parents);
    let mut changed = Vec::new();
    for (id, parent) in changes {
        if parents.get(&id) != Some(&parent) {
            changed.push(id.clone());
            parents.insert(id, parent);
        }
    }
    let after = depths(&parents);
    for id in changed {
        if let Err(message) = after[&id] {
            return Err(message.into());
        }
    }
    for (id, depth) in after {
        let Ok(depth) = depth else { continue };
        let previous = before.get(&id).and_then(|result| result.ok()).unwrap_or(0);
        if depth > MAX_TASK_DEPTH && depth > previous {
            return Err(Error::TaskDepth {
                limit: MAX_TASK_DEPTH,
            });
        }
    }
    Ok(())
}

// Iterative and memoized so an arbitrarily deep archive cannot overflow the
// stack. Existing cycles and missing parents can arrive through replication.
// Keep unrelated edits possible while rejecting new edges into those chains.
fn depths(parents: &Parents) -> HashMap<String, Depth> {
    let mut depths: HashMap<String, Depth> = HashMap::new();
    let mut path = Vec::new();
    for start in parents.keys() {
        if depths.contains_key(start) {
            continue;
        }
        let mut id = start;
        let mut depth = loop {
            if let Some(&depth) = depths.get(id) {
                break depth.map(|d| d + 1);
            }
            // Until this path is resolved, revisiting one of its nodes is a cycle.
            depths.insert(id.clone(), Err("Cannot move an item under itself"));
            path.push(id);
            match &parents[id] {
                Some(parent) if parents.contains_key(parent) => id = parent,
                Some(_) => break Err("Referenced task unavailable"),
                None => break Ok(0),
            }
        };
        for id in path.drain(..).rev() {
            *depths.get_mut(id).unwrap() = depth;
            depth = depth.map(|d| d + 1);
        }
    }
    depths
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unrelated_remote_conflicts_do_not_block_local_edits() {
        let existing = Parents::from([
            ("a".into(), Some("b".into())),
            ("b".into(), Some("a".into())),
            ("orphan".into(), Some("missing".into())),
            ("root".into(), None),
        ]);
        let child = |id: &str| Parents::from([("new".into(), Some(id.into()))]);
        validate_changes(existing.clone(), child("root")).unwrap();
        for bad in ["a", "orphan", "unknown"] {
            assert!(validate_changes(existing.clone(), child(bad)).is_err());
        }
        validate_changes(existing, Parents::from([("a".into(), None)])).unwrap();
    }
}
