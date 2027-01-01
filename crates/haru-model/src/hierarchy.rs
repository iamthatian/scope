//! Deterministic bounded-depth list and task hierarchy projection and validation.
//!
//! Because Haru stores one Loro document per entity, concurrent offline moves
//! across replicas can produce cycles, missing/archived/trashed parents, or
//! chains deeper than the list or task limit. This module resolves all such states
//! deterministically from stable replicated fields without emitting CRDT repair
//! writes.

use crate::{Result, MAX_TASK_DEPTH};
use serde_json::{json, Value};
use std::borrow::Cow;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

pub const MAX_LIST_DEPTH: usize = 4;

/// Project the complete task forest before filtering. A cycle loses the edge
/// from its smallest ID. The first task beyond the limit becomes a new root,
/// retaining its own children. The underlying replica is never rewritten.
/// Return only the IDs whose parent links were cut for native view models.
pub fn project_tasks(mut rows: Cow<'_, [Value]>) -> (Cow<'_, [Value]>, BTreeSet<String>) {
    let mut roots = BTreeSet::new();
    if !rows.iter().any(|r| r["parentID"].is_string()) {
        return (rows, roots);
    }
    let mut parents = HashMap::new();
    for row in rows.iter() {
        if row.get("kind").is_none() && !row["habitOwner"].is_string() && row["purged"] != true {
            if let Some(id) = row["id"].as_str() {
                parents.insert(id, row["parentID"].as_str());
            }
        }
    }
    // A late-arriving parent is absent for this projection. Resolve in linear
    // time without recursion, even for arbitrarily long legacy chains.
    let mut depths = HashMap::new();
    let mut path: Vec<&str> = Vec::new();
    let mut offsets = HashMap::new();
    for &start in parents.keys() {
        if depths.contains_key(start) {
            continue;
        }
        let mut cursor = Some(start);
        while let Some(id) = cursor {
            let Some(&parent) = parents.get(id) else { break };
            if depths.contains_key(id) {
                break;
            }
            if let Some(offset) = offsets.insert(id, path.len()) {
                // Start at the deterministic cut and follow child edges back
                // around the cycle. Resolve any incoming tail afterwards.
                let cycle = &mut path[offset..];
                let index = cycle
                    .iter()
                    .enumerate()
                    .min_by_key(|(_, id)| **id)
                    .unwrap()
                    .0;
                roots.insert(cycle[index].to_owned());
                cycle.rotate_left(index + 1);
                break;
            }
            path.push(id);
            cursor = parent;
        }
        while let Some(id) = path.pop() {
            offsets.remove(id);
            let mut depth = parents[id]
                .and_then(|parent| depths.get(parent))
                .map_or(0, |d| d + 1);
            if depth > MAX_TASK_DEPTH {
                roots.insert(id.to_owned());
                depth = 0;
            }
            depths.insert(id, depth);
        }
    }
    if !roots.is_empty() {
        for row in rows.to_mut() {
            if row["id"].as_str().is_some_and(|id| roots.contains(id)) {
                row["parentID"] = Value::Null;
            }
        }
    }
    (rows, roots)
}

#[derive(Clone, Debug)]
struct NodeMeta {
    id: String,
    name: String,
    position: Option<u64>,
    raw_parent: Option<String>,
}

#[derive(Clone, Debug, Default)]
pub struct ListTree {
    /// Effective parent after deterministic missing-parent, cycle, and depth resolution.
    parents: BTreeMap<String, Option<String>>,
    /// Ordered children per parent (`None` = root).
    children: BTreeMap<Option<String>, Vec<String>>,
    /// 1-based depth (root = 1, max = `MAX_LIST_DEPTH`).
    depths: BTreeMap<String, usize>,
    /// Metadata for ordering.
    meta: BTreeMap<String, NodeMeta>,
}

impl ListTree {
    /// Build a deterministic valid list forest from `kind == "project"` rows.
    /// Excludes purged, trashed, and archived lists.
    pub fn from_rows(rows: &[Value]) -> Self {
        Self::build(rows, false)
    }

    /// Build a deterministic valid list forest, optionally including archived lists.
    pub fn build(rows: &[Value], include_archived: bool) -> Self {
        let mut meta = BTreeMap::new();
        for row in rows {
            if row["kind"] != "project" || row["purged"] == true || row["trashed"] == true {
                continue;
            }
            if !include_archived && row["archived"] == true {
                continue;
            }
            let Some(id) = row["id"].as_str() else {
                continue;
            };
            let name = row["name"].as_str().unwrap_or_default().to_owned();
            let position = row["position"].as_u64();
            let raw_parent = row["parentID"]
                .as_str()
                .filter(|p| !p.is_empty() && *p != id)
                .map(str::to_owned);
            meta.insert(
                id.to_owned(),
                NodeMeta {
                    id: id.to_owned(),
                    name,
                    position,
                    raw_parent,
                },
            );
        }

        // Step 1: Drop references to missing / inactive parents.
        let mut parents: BTreeMap<String, Option<String>> = meta
            .iter()
            .map(|(id, node)| {
                let p = node
                    .raw_parent
                    .as_ref()
                    .filter(|pid| meta.contains_key(*pid))
                    .cloned();
                (id.clone(), p)
            })
            .collect();

        // Step 2: Break any cycles deterministically by cutting the parent edge
        // of the lexicographically smallest ID in each cycle.
        let ids: Vec<String> = parents.keys().cloned().collect();
        for start_id in &ids {
            let mut visited: HashMap<String, usize> = HashMap::new();
            let mut chain: Vec<String> = Vec::new();
            let mut cur = Some(start_id.clone());
            while let Some(at) = cur {
                if let Some(&idx) = visited.get(&at) {
                    if let Some(min_id) = chain[idx..].iter().min().cloned() {
                        parents.insert(min_id, None);
                    }
                    break;
                }
                visited.insert(at.clone(), chain.len());
                chain.push(at.clone());
                cur = parents.get(&at).and_then(|p| p.clone());
            }
        }

        // Step 3: Enforce MAX_LIST_DEPTH deterministically.
        // Because cycles are gone, every node has a finite depth. Any node whose
        // depth exceeds MAX_LIST_DEPTH is promoted to root; repeat until stable.
        loop {
            let depths = Self::compute_depths(&parents);
            let mut overflow: Vec<String> = depths
                .iter()
                .filter_map(|(id, &d)| (d > MAX_LIST_DEPTH).then(|| id.clone()))
                .collect();
            if overflow.is_empty() {
                break;
            }
            // Cut the shallowest overflowing nodes (depth == MAX_LIST_DEPTH + 1)
            // first so their subtrees stay intact beneath them as a new root.
            overflow.sort();
            let min_overflow_depth = overflow
                .iter()
                .map(|id| depths[id])
                .min()
                .unwrap_or(MAX_LIST_DEPTH + 1);
            for id in overflow {
                if depths[&id] == min_overflow_depth {
                    parents.insert(id, None);
                }
            }
        }

        let depths = Self::compute_depths(&parents);

        // Step 4: Build deterministically ordered sibling lists.
        let mut children: BTreeMap<Option<String>, Vec<String>> = BTreeMap::new();
        for (id, parent) in &parents {
            children.entry(parent.clone()).or_default().push(id.clone());
        }
        for siblings in children.values_mut() {
            siblings.sort_by(|a, b| {
                let ma = &meta[a];
                let mb = &meta[b];
                (
                    ma.position.unwrap_or(u64::MAX),
                    ma.name.to_lowercase(),
                    &ma.id,
                )
                    .cmp(&(
                        mb.position.unwrap_or(u64::MAX),
                        mb.name.to_lowercase(),
                        &mb.id,
                    ))
            });
        }

        Self {
            parents,
            children,
            depths,
            meta,
        }
    }

    fn compute_depths(parents: &BTreeMap<String, Option<String>>) -> BTreeMap<String, usize> {
        let mut depths = BTreeMap::new();
        for id in parents.keys() {
            Self::depth_of(id, parents, &mut depths);
        }
        depths
    }

    fn depth_of(
        id: &str,
        parents: &BTreeMap<String, Option<String>>,
        memo: &mut BTreeMap<String, usize>,
    ) -> usize {
        if let Some(&d) = memo.get(id) {
            return d;
        }
        let d = match parents.get(id).and_then(|p| p.as_deref()) {
            Some(parent) => 1 + Self::depth_of(parent, parents, memo),
            None => 1,
        };
        memo.insert(id.to_owned(), d);
        d
    }

    pub fn contains(&self, id: &str) -> bool {
        self.parents.contains_key(id)
    }

    pub fn parent(&self, id: &str) -> Option<&str> {
        self.parents.get(id).and_then(|p| p.as_deref())
    }

    pub fn depth(&self, id: &str) -> usize {
        self.depths.get(id).copied().unwrap_or(0)
    }

    pub fn roots(&self) -> &[String] {
        self.children.get(&None).map(Vec::as_slice).unwrap_or(&[])
    }

    pub fn children(&self, parent: Option<&str>) -> &[String] {
        self.children
            .get(&parent.map(str::to_owned))
            .map(Vec::as_slice)
            .unwrap_or(&[])
    }

    /// Ancestors from root down to immediate parent (excluding `id` itself).
    pub fn ancestors(&self, id: &str) -> Vec<String> {
        let mut out = Vec::new();
        let mut cur = self.parent(id);
        while let Some(p) = cur {
            out.push(p.to_owned());
            cur = self.parent(p);
        }
        out.reverse();
        out
    }

    /// All descendant IDs in deterministic pre-order traversal (excluding `id`).
    pub fn descendants(&self, id: &str) -> Vec<String> {
        let mut out = Vec::new();
        self.collect_descendants(id, &mut out);
        out
    }

    fn collect_descendants(&self, id: &str, out: &mut Vec<String>) {
        for child in self.children(Some(id)) {
            out.push(child.clone());
            self.collect_descendants(child, out);
        }
    }

    /// Set containing `id` and all its descendants.
    pub fn subtree_ids(&self, id: &str) -> HashSet<String> {
        let mut set = HashSet::from([id.to_owned()]);
        for d in self.descendants(id) {
            set.insert(d);
        }
        set
    }

    /// Height of the subtree rooted at `id` (1 for a leaf list).
    pub fn subtree_height(&self, id: &str) -> usize {
        if !self.contains(id) {
            return 0;
        }
        let max_child = self
            .children(Some(id))
            .iter()
            .map(|c| self.subtree_height(c))
            .max()
            .unwrap_or(0);
        1 + max_child
    }

    /// Validate creating a new child list under `parent` (`None` = root).
    pub fn validate_create(&self, parent: Option<&str>) -> Result<()> {
        let Some(pid) = parent else {
            return Ok(());
        };
        if !self.contains(pid) {
            return Err("Parent list is unavailable".into());
        }
        if self.depth(pid) >= MAX_LIST_DEPTH {
            return Err("Lists can only be nested up to 4 levels deep".into());
        }
        Ok(())
    }

    /// Validate moving `id` (and its entire subtree) under `new_parent` (`None` = root).
    pub fn validate_move(&self, id: &str, new_parent: Option<&str>) -> Result<()> {
        if !self.contains(id) {
            return Err("List is unavailable".into());
        }
        let Some(pid) = new_parent else {
            return Ok(());
        };
        if pid == id {
            return Err("Cannot move a list inside itself".into());
        }
        if !self.contains(pid) {
            return Err("Destination list is unavailable".into());
        }
        if self.subtree_ids(id).contains(pid) {
            return Err("Cannot move a list inside one of its sublists".into());
        }
        let parent_depth = self.depth(pid);
        let height = self.subtree_height(id);
        if parent_depth + height > MAX_LIST_DEPTH {
            return Err("Moving this list here would exceed the 4-level nesting limit".into());
        }
        Ok(())
    }

    /// Serialize validated tree structure for native clients.
    pub fn to_json(&self) -> Value {
        let mut nodes = BTreeMap::new();
        for id in self.parents.keys() {
            let children = self.children(Some(id));
            let descendants = self.descendants(id);
            nodes.insert(
                id.clone(),
                json!({
                    "id": id,
                    "parentID": self.parents[id],
                    "depth": self.depths[id],
                    "position": self.meta[id].position,
                    "children": children,
                    "ancestors": self.ancestors(id),
                    "descendantIDs": descendants,
                    "subtreeHeight": self.subtree_height(id),
                }),
            );
        }
        json!({
            "maxDepth": MAX_LIST_DEPTH,
            "roots": self.roots(),
            "nodes": nodes,
        })
    }

    /// Return all node IDs in the tree.
    pub fn ids(&self) -> BTreeSet<String> {
        self.parents.keys().cloned().collect()
    }

    /// Compute the shared recursive summary for a list (Section 12 aggregation policy).
    /// Progress is always computed from combined unique eligible tasks, never averaged child percentages.
    pub fn summarize(
        &self,
        groups: &[Value],
        tasks: &[Value],
        list_id: &str,
        include_descendants: bool,
    ) -> Value {
        let scope_ids: HashSet<String> = if include_descendants {
            self.subtree_ids(list_id)
        } else {
            HashSet::from([list_id.to_owned()])
        };

        let mut open_count = 0usize;
        let mut completed_count = 0usize;
        let mut open_duration = 0u64;
        let mut estimated_open = 0usize;
        let mut unestimated_open = 0usize;
        let mut open_effort = 0u64;
        let mut completed_effort = 0u64;
        let mut historical_completions = 0usize;
        let mut derived_start: Option<f64> = None;
        let mut derived_target: Option<f64> = None;
        let mut seen_tasks = HashSet::new();

        for row in tasks {
            if row.get("kind").is_some()
                || row["trashed"] == true
                || row["purged"] == true
                || row["canceled"].is_number()
            {
                continue;
            }
            let Some(cid) = row["collectionID"].as_str() else {
                continue;
            };
            if !scope_ids.contains(cid) {
                continue;
            }
            let Some(tid) = row["id"].as_str() else {
                continue;
            };
            if !seen_tasks.insert(tid) {
                continue;
            }

            if let Some(history) = row["history"].as_array() {
                historical_completions += history
                    .iter()
                    .filter(|h| h["skipped"] != true)
                    .count();
            }

            let done = row["completed"].is_number();
            if done {
                completed_count += 1;
                if let Some(e) = row["effort"].as_u64() {
                    completed_effort += e;
                }
            } else {
                open_count += 1;
                if let Some(d) = crate::task_date::estimate(row) {
                    open_duration += d;
                    estimated_open += 1;
                } else {
                    unestimated_open += 1;
                }
                if let Some(e) = row["effort"].as_u64() {
                    open_effort += e;
                }
            }

            if let Some(date) = crate::task_date::get(row) {
                derived_start = Some(derived_start.map_or(date.start, |cur| cur.min(date.start)));
                let t = date.due();
                derived_target = Some(derived_target.map_or(t, |cur| cur.max(t)));
            }
        }

        // Summarize explicit child health & descendant planning date ranges separately.
        let mut child_health = BTreeMap::<String, usize>::new();
        for g in groups {
            let Some(gid) = g["id"].as_str() else {
                continue;
            };
            if gid == list_id || !scope_ids.contains(gid) {
                continue;
            }
            if let Some(h) = g["planning"]["health"].as_str().filter(|s| !s.is_empty()) {
                *child_health.entry(h.to_owned()).or_default() += 1;
            }
            if let Some(s) = g["planning"]["start"].as_f64() {
                derived_start = Some(derived_start.map_or(s, |cur| cur.min(s)));
            }
            if let Some(t) = g["planning"]["target"].as_f64() {
                derived_target = Some(derived_target.map_or(t, |cur| cur.max(t)));
            }
        }

        let total_count = open_count + completed_count;
        let progress = if total_count > 0 {
            json!(completed_count as f64 / total_count as f64)
        } else {
            Value::Null
        };

        json!({
            "id": list_id,
            "includeDescendants": include_descendants,
            "openCount": open_count,
            "completedCount": completed_count,
            "totalCount": total_count,
            "progress": progress,
            "openDuration": open_duration,
            "estimatedOpenCount": estimated_open,
            "unestimatedOpenCount": unestimated_open,
            "openEffort": open_effort,
            "completedEffort": completed_effort,
            "historicalCompletions": historical_completions,
            "childHealth": child_health,
            "derivedStart": derived_start,
            "derivedTarget": derived_target,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn list_row(id: &str, name: &str, parent: Option<&str>, pos: Option<u64>) -> Value {
        let mut v = json!({
            "id": id,
            "kind": "project",
            "name": name,
            "body": "",
            "revision": 1
        });
        if let Some(p) = parent {
            v["parentID"] = json!(p);
        }
        if let Some(p) = pos {
            v["position"] = json!(p);
        }
        v
    }

    #[test]
    fn four_level_nesting_and_fifth_level_rejection() {
        let rows = vec![
            list_row("group:1", "Development", None, Some(0)),
            list_row("group:2", "Haru Suite", Some("group:1"), Some(0)),
            list_row("group:3", "Haru Tasks", Some("group:2"), Some(0)),
            list_row("group:4", "Synchronization", Some("group:3"), Some(0)),
        ];
        let tree = ListTree::from_rows(&rows);
        assert_eq!(tree.depth("group:1"), 1);
        assert_eq!(tree.depth("group:2"), 2);
        assert_eq!(tree.depth("group:3"), 3);
        assert_eq!(tree.depth("group:4"), 4);
        assert!(tree.validate_create(Some("group:3")).is_ok());
        assert!(tree.validate_create(Some("group:4")).is_err());

        // Moving a 2-level subtree under depth 3 would create depth 5 -> rejected
        let mut rows2 = rows;
        rows2.push(list_row("group:5", "Other", None, Some(1)));
        rows2.push(list_row("group:6", "Child", Some("group:5"), Some(0)));
        let tree2 = ListTree::from_rows(&rows2);
        assert!(tree2.validate_move("group:5", Some("group:2")).is_ok()); // depth 2 + height 2 = 4
        assert!(tree2.validate_move("group:5", Some("group:3")).is_err()); // depth 3 + height 2 = 5
        assert!(tree2.validate_move("group:1", Some("group:3")).is_err()); // cycle
    }

    #[test]
    fn concurrent_cycle_and_overflow_resolve_deterministically() {
        let rows_a = vec![
            list_row("group:a", "A", Some("group:b"), Some(0)),
            list_row("group:b", "B", Some("group:a"), Some(0)),
            list_row("group:c", "C", Some("group:b"), Some(0)),
            list_row("group:d", "D", Some("group:c"), Some(0)),
            list_row("group:e", "E", Some("group:d"), Some(0)),
            list_row("group:f", "F", Some("group:e"), Some(0)),
        ];
        let mut rows_b = rows_a.clone();
        rows_b.reverse();

        let tree_a = ListTree::from_rows(&rows_a);
        let tree_b = ListTree::from_rows(&rows_b);
        assert_eq!(tree_a.to_json(), tree_b.to_json());
        for id in tree_a.ids() {
            assert!((1..=MAX_LIST_DEPTH).contains(&tree_a.depth(&id)));
        }
    }

    proptest! {
        #[test]
        fn arbitrary_concurrent_parent_graphs_converge_and_preserve_invariants(
            edges in prop::collection::vec((0usize..12, prop::option::of(0usize..12), prop::option::of(0u64..5)), 1..12)
        ) {
            let mut by_id = BTreeMap::new();
            for (idx, parent, pos) in edges {
                let id = format!("group:n{idx:02}");
                let p = parent.map(|p| format!("group:n{p:02}"));
                by_id.insert(id.clone(), list_row(&id, &format!("List {idx}"), p.as_deref(), pos));
            }
            let rows_forward: Vec<Value> = by_id.values().cloned().collect();
            let mut rows_reverse = rows_forward.clone();
            rows_reverse.reverse();

            let t1 = ListTree::from_rows(&rows_forward);
            let t2 = ListTree::from_rows(&rows_reverse);

            // Invariant 5 & 8: Deterministic convergence regardless of input order.
            prop_assert_eq!(t1.to_json(), t2.to_json());

            // Invariants 1, 2, 3, 4: Unique IDs, valid parents, acyclic, depth <= 4.
            for id in t1.ids() {
                let d = t1.depth(&id);
                prop_assert!((1..=MAX_LIST_DEPTH).contains(&d));
                let ancestors = t1.ancestors(&id);
                prop_assert!(!ancestors.contains(&id));
                prop_assert_eq!(ancestors.len() + 1, d);
                if let Some(p) = t1.parent(&id) {
                    prop_assert!(t1.contains(p));
                }
            }
        }
    }
}
