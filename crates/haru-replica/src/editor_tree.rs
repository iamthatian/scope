//! Phase 3 Loro concurrency prototype for Haru Editor V3.
//!
//! Empirically validates the four critical CRDT design decisions from V3 Part X & XI:
//! 1. `LoroTree` + per-node `LoroText` concurrent edits, moves, and deletes.
//! 2. Concurrent paragraph split + suffix edit (naive vs cursor-anchored recovery).
//! 3. Concurrent heading section movement + inner insertion (flat vs section-owner tag).
//! 4. Scoped local `UndoManager` isolating editor history from entity fields (`status`, `priority`).

use loro::{
    cursor::Side, ExportMode, LoroDoc, LoroMap, LoroText, LoroTree, LoroValue, TreeID, TreeParentId,
};
use std::borrow::Cow;
use std::collections::HashMap;

pub const EDITOR_ORIGIN: &str = "editor:";
pub const FIELD_ORIGIN: &str = "field:";

/// Snapshot of a normalized V3 node projected from a `LoroTree`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReplicatedNode {
    pub tree_id: String,
    pub node_id: String,
    pub kind: String,
    pub level: u8,
    pub text: String,
    pub section_owner: Option<String>,
    pub children: Vec<ReplicatedNode>,
}

/// Thin Loro-backed V3 prototype handle over one entity `LoroDoc`.
pub struct EditorTreeReplica {
    pub doc: LoroDoc,
    pub tree: LoroTree,
}

impl EditorTreeReplica {
    pub fn from_loro_doc(doc: LoroDoc) -> Self {
        let tree = doc.get_tree("v3_doc");
        tree.enable_fractional_index(0);
        Self { doc, tree }
    }

    pub fn new(peer_id: u64) -> Self {
        let doc = LoroDoc::new();
        doc.set_peer_id(peer_id).expect("set_peer_id");
        let tree = doc.get_tree("v3_doc");
        tree.enable_fractional_index(0);
        Self { doc, tree }
    }

    pub fn fork(&self, new_peer_id: u64) -> Self {
        let snap = self.doc.export(ExportMode::Snapshot).expect("snapshot");
        let doc = LoroDoc::from_snapshot(&snap).expect("from_snapshot");
        doc.set_peer_id(new_peer_id).expect("set_peer_id");
        let tree = doc.get_tree("v3_doc");
        tree.enable_fractional_index(0);
        Self { doc, tree }
    }

    pub fn sync_with(&self, other: &Self) {
        let a_to_b = self
            .doc
            .export(ExportMode::Updates {
                from: Cow::Owned(other.doc.oplog_vv()),
            })
            .expect("export a->b");
        let b_to_a = other
            .doc
            .export(ExportMode::Updates {
                from: Cow::Owned(self.doc.oplog_vv()),
            })
            .expect("export b->a");
        other.doc.import(&a_to_b).expect("import a->b");
        self.doc.import(&b_to_a).expect("import b->a");
    }

    pub fn append_node(
        &self,
        parent: TreeParentId,
        node_id: &str,
        kind: &str,
        level: u8,
        initial_text: &str,
        section_owner: Option<&str>,
    ) -> TreeID {
        let tid = self.tree.create(parent).expect("create node");
        let meta = self.tree.get_meta(tid).expect("get_meta");
        meta.insert("node_id", node_id).expect("node_id");
        meta.insert("kind", kind).expect("kind");
        meta.insert("level", level as i64).expect("level");
        if let Some(owner) = section_owner {
            meta.insert("section_owner", owner).expect("section_owner");
        }
        let text = meta
            .insert_container("text", LoroText::new())
            .expect("text container");
        if !initial_text.is_empty() {
            text.insert(0, initial_text).expect("insert text");
        }
        self.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
        tid
    }

    pub fn insert_node_at(
        &self,
        parent: TreeParentId,
        index: usize,
        node_id: &str,
        kind: &str,
        level: u8,
        initial_text: &str,
        section_owner: Option<&str>,
    ) -> TreeID {
        let tid = self.tree.create_at(parent, index).expect("create_at");
        let meta = self.tree.get_meta(tid).expect("get_meta");
        meta.insert("node_id", node_id).expect("node_id");
        meta.insert("kind", kind).expect("kind");
        meta.insert("level", level as i64).expect("level");
        if let Some(owner) = section_owner {
            meta.insert("section_owner", owner).expect("section_owner");
        }
        let text = meta
            .insert_container("text", LoroText::new())
            .expect("text container");
        if !initial_text.is_empty() {
            text.insert(0, initial_text).expect("insert text");
        }
        self.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
        tid
    }

    pub fn text_of(&self, tid: TreeID) -> LoroText {
        let meta = self.tree.get_meta(tid).expect("get_meta");
        meta.get("text")
            .expect("text key")
            .into_container()
            .expect("container")
            .into_text()
            .expect("LoroText")
    }

    pub fn meta_of(&self, tid: TreeID) -> LoroMap {
        self.tree.get_meta(tid).expect("get_meta")
    }

    /// Splits paragraph `tid` at UTF-8 byte offset `split_at`, moving the suffix into
    /// a newly created sibling `new_node_id` right after `tid`, and recording a Loro
    /// `Cursor` split anchor on `tid` so concurrent suffix edits can be deterministically
    /// recovered into `new_node_id` during normalization.
    pub fn split_paragraph(&self, tid: TreeID, split_at: usize, new_node_id: &str) -> TreeID {
        let text = self.text_of(tid);
        let full = text.to_string();
        let suffix = full[split_at..].to_string();
        // Record a stable Loro Cursor on the character immediately BEFORE the split
        // (with Side::Right, or at index 0 with Side::Left when splitting at 0).
        // Because that preceding character is NOT deleted by the split, any concurrent
        // insertion at `split_at` lands strictly AFTER `cursor`!
        let char_start = full[..split_at].chars().count();
        let (cursor, anchored_before) = if char_start > 0 {
            (
                text.get_cursor(char_start - 1, Side::Right)
                    .expect("split cursor"),
                true,
            )
        } else {
            (text.get_cursor(0, Side::Left).expect("split cursor"), false)
        };
        let cursor_bytes = cursor.encode();

        // Delete suffix from original paragraph.
        let char_len = suffix.chars().count();
        if char_len > 0 {
            text.delete(char_start, char_len).expect("delete suffix");
        }

        // Insert new sibling right after `tid`.
        let parent = self.tree.parent(tid).unwrap_or(TreeParentId::Root);
        let siblings = self.tree.children(parent).unwrap_or_default();
        let idx = siblings
            .iter()
            .position(|&x| x == tid)
            .unwrap_or(siblings.len())
            + 1;
        let owner = self.read_string(&self.meta_of(tid), "section_owner");
        let new_tid = self.tree.create_at(parent, idx).expect("create_at split");
        let new_meta = self.tree.get_meta(new_tid).expect("new meta");
        new_meta.insert("node_id", new_node_id).expect("node_id");
        new_meta.insert("kind", "paragraph").expect("kind");
        new_meta.insert("level", 0i64).expect("level");
        if let Some(o) = owner {
            new_meta.insert("section_owner", o.as_str()).expect("owner");
        }
        let new_text = new_meta
            .insert_container("text", LoroText::new())
            .expect("new text");
        if !suffix.is_empty() {
            new_text.insert(0, &suffix).expect("insert suffix");
        }

        // Store split recovery metadata on `tid` (deterministic, read-only during view projection).
        let orig_meta = self.meta_of(tid);
        orig_meta
            .insert("split_cursor", LoroValue::Binary(cursor_bytes.into()))
            .expect("split_cursor");
        orig_meta
            .insert("split_anchored_before", anchored_before)
            .expect("split_anchored_before");
        orig_meta
            .insert("split_target", new_node_id)
            .expect("split_target");

        self.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
        new_tid
    }

    /// Moves a logical heading section (the heading + all nodes belonging to its range)
    /// to `dest_index` under `TreeParentId::Root`.
    pub fn move_section(&self, section_tids: &[TreeID], mut dest_index: usize) {
        for &tid in section_tids {
            let current_siblings = self.tree.children(TreeParentId::Root).unwrap_or_default();
            let cur_idx = current_siblings.iter().position(|&x| x == tid);
            let target = if let Some(c) = cur_idx {
                if c < dest_index {
                    dest_index.saturating_sub(1)
                } else {
                    dest_index
                }
            } else {
                dest_index
            };
            let clamped = target.min(current_siblings.len().saturating_sub(1));
            self.tree
                .mov_to(tid, TreeParentId::Root, clamped)
                .expect("mov_to");
            if cur_idx.is_none_or(|c| c >= dest_index) {
                dest_index += 1;
            }
        }
        self.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
    }

    /// Deliberately moves a single node to final position `target_index` under `parent`
    /// and updates its `section_owner` metadata in the same CRDT commit, so moving a
    /// paragraph across heading boundaries updates ownership rather than letting Pass 2
    /// revert it. `target_index` is the node's final zero-based index in the parent's
    /// children after the move (valid range `0..=remaining_len` for another parent,
    /// `0..=len-1` for the current parent).
    pub fn move_node_with_section_owner(
        &self,
        tid: TreeID,
        parent: TreeParentId,
        target_index: usize,
        new_section_owner: Option<&str>,
    ) {
        let current_siblings = self.tree.children(parent).unwrap_or_default();
        let cur_idx = current_siblings.iter().position(|&x| x == tid);
        let max_idx = if cur_idx.is_some() {
            current_siblings.len().saturating_sub(1)
        } else {
            current_siblings.len()
        };
        if cur_idx != Some(target_index.min(max_idx)) {
            self.tree
                .mov_to(tid, parent, target_index.min(max_idx))
                .expect("mov_to");
        }
        let meta = self.meta_of(tid);
        match new_section_owner {
            Some(owner) => {
                meta.insert("section_owner", owner).expect("section_owner");
            }
            None => {
                let _ = meta.delete("section_owner");
            }
        }
        self.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
    }

    /// Sets an entity-level field (e.g. `status`, `priority`) using `FIELD_ORIGIN`
    /// so editor-scoped `UndoManager` never undoes entity metadata.
    pub fn set_entity_field(&self, key: &str, value: &str) {
        let fields = self.doc.get_map("fields");
        fields.insert(key, value).expect("insert field");
        self.doc
            .commit_with(loro::CommitOptions::new().origin(FIELD_ORIGIN));
    }

    pub fn entity_field(&self, key: &str) -> Option<String> {
        let fields = self.doc.get_map("fields");
        self.read_string(&fields, key)
    }

    fn read_string(&self, map: &LoroMap, key: &str) -> Option<String> {
        match map.get(key) {
            Some(loro::ValueOrContainer::Value(LoroValue::String(s))) => Some(s.to_string()),
            _ => None,
        }
    }

    fn read_i64(&self, map: &LoroMap, key: &str) -> i64 {
        match map.get(key) {
            Some(loro::ValueOrContainer::Value(LoroValue::I64(n))) => n,
            _ => 0,
        }
    }

    /// Projects the `LoroTree` into a deterministic normalized view, applying:
    /// 1. Cursor-anchored split recovery (purely deterministic read-time view normalization
    ///    that never mutates the replica!).
    /// 2. Section-owner grouping recovery (if a concurrent inner insertion stayed behind
    ///    after its owning heading moved, deterministically re-attaches it to the end of
    ///    its owning heading's section in the normalized view!).
    pub fn project_normalized(&self) -> Vec<ReplicatedNode> {
        let mut roots = self.project_children(TreeParentId::Root);

        // Pass 1: Deterministic cursor-anchored split recovery.
        // If a node has `split_cursor` + `split_target`, any text that appeared *after*
        // `split_cursor` due to a concurrent suffix edit is deterministically prepended
        // to `split_target` in the normalized view.
        let mut split_transfers: HashMap<String, String> = HashMap::new();
        let root_tids = self.tree.children(TreeParentId::Root).unwrap_or_default();
        for tid in &root_tids {
            let meta = self.meta_of(*tid);
            if let (
                Some(loro::ValueOrContainer::Value(LoroValue::Binary(cursor_bytes))),
                Some(target_id),
            ) = (
                meta.get("split_cursor"),
                self.read_string(&meta, "split_target"),
            ) {
                if let Ok(cursor) = loro::cursor::Cursor::decode(&cursor_bytes) {
                    if let Ok(pos) = self.doc.get_cursor_pos(&cursor) {
                        let text_str = self.text_of(*tid).to_string();
                        let anchored_before = matches!(
                            meta.get("split_anchored_before"),
                            Some(loro::ValueOrContainer::Value(LoroValue::Bool(true)))
                        );
                        let char_pos = if anchored_before {
                            pos.current.pos.saturating_add(1)
                        } else {
                            pos.current.pos
                        };
                        let byte_pos = text_str
                            .char_indices()
                            .nth(char_pos)
                            .map(|(b, _)| b)
                            .unwrap_or(text_str.len());
                        if byte_pos < text_str.len() {
                            let trailing = text_str[byte_pos..].to_string();
                            let orig_id = self.read_string(&meta, "node_id").unwrap_or_default();
                            if let Some(node) = roots.iter_mut().find(|n| n.node_id == orig_id) {
                                node.text = text_str[..byte_pos].to_string();
                            }
                            split_transfers.insert(target_id, trailing);
                        }
                    }
                }
            }
        }
        for node in &mut roots {
            if let Some(prefix) = split_transfers.remove(&node.node_id) {
                node.text = format!("{prefix}{}", node.text);
            }
        }

        // Pass 2: Deterministic section-owner recovery for concurrent section move + inner insert.
        // Compute current heading ownership for each root node; if a non-heading node has an
        // explicit `section_owner` that exists elsewhere as a heading and differs from its
        // current enclosing heading, deterministically relocate it to the end of its owner's section.
        let heading_ids: HashMap<String, usize> = roots
            .iter()
            .enumerate()
            .filter(|(_, n)| n.kind == "heading")
            .map(|(i, n)| (n.node_id.clone(), i))
            .collect();

        let mut current_heading: Option<String> = None;
        let mut misplaced: Vec<(usize, String)> = Vec::new();
        for (idx, node) in roots.iter().enumerate() {
            if node.kind == "heading" {
                current_heading = Some(node.node_id.clone());
            } else if let Some(owner) = &node.section_owner {
                if heading_ids.contains_key(owner) && current_heading.as_ref() != Some(owner) {
                    misplaced.push((idx, owner.clone()));
                }
            }
        }
        // Remove misplaced nodes from highest index down, then insert at end of owner's section.
        let mut detached: Vec<(ReplicatedNode, String)> = Vec::new();
        for (idx, owner) in misplaced.into_iter().rev() {
            detached.push((roots.remove(idx), owner));
        }
        detached.reverse();
        for (node, owner) in detached {
            if let Some(h_idx) = roots.iter().position(|n| n.node_id == owner) {
                let h_level = roots[h_idx].level;
                let mut insert_at = h_idx + 1;
                while insert_at < roots.len() {
                    if roots[insert_at].kind == "heading" && roots[insert_at].level <= h_level {
                        break;
                    }
                    insert_at += 1;
                }
                roots.insert(insert_at, node);
            } else {
                roots.push(node);
            }
        }

        roots
    }

    /// Reconciles a validated `DocumentV3` into this replica's `v3_doc` LoroTree using
    /// incremental, identity-preserving CRDT operations (reusing existing `TreeID`s,
    /// applying minimal `LoroText` diffs, updating `section_owner` when nodes cross
    /// heading boundaries, and deleting only genuinely removed nodes).
    pub fn load_v3(&self, v3: &haru_model::editor_v3::DocumentV3) -> haru_model::Result<()> {
        haru_model::editor_v3::validate(v3)?;
        let mut existing_by_id: HashMap<String, TreeID> = HashMap::new();
        self.collect_existing_nodes(TreeParentId::Root, &mut existing_by_id);
        let mut retained: std::collections::HashSet<TreeID> = std::collections::HashSet::new();

        self.reconcile_v3_children(
            TreeParentId::Root,
            &v3.nodes,
            true,
            &mut existing_by_id,
            &mut retained,
        )?;

        // Delete only nodes that were genuinely removed from the document.
        for (_, tid) in existing_by_id {
            if !retained.contains(&tid) {
                let _ = self.tree.delete(tid);
            }
        }
        self.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
        Ok(())
    }

    fn collect_existing_nodes(&self, parent: TreeParentId, out: &mut HashMap<String, TreeID>) {
        if let Some(children) = self.tree.children(parent) {
            for tid in children {
                let meta = self.meta_of(tid);
                if let Some(id) = self.read_string(&meta, "node_id") {
                    out.insert(id, tid);
                }
                self.collect_existing_nodes(TreeParentId::Node(tid), out);
            }
        }
    }

    fn reconcile_v3_children(
        &self,
        parent: TreeParentId,
        nodes: &[haru_model::editor_v3::Node],
        track_section_owner: bool,
        existing_by_id: &mut HashMap<String, TreeID>,
        retained: &mut std::collections::HashSet<TreeID>,
    ) -> haru_model::Result<()> {
        use haru_model::editor_v3::NodeKind;
        let mut current_heading: Option<&str> = None;

        for (target_idx, node) in nodes.iter().enumerate() {
            let (kind_tag, level, text_str) = match &node.kind {
                NodeKind::Paragraph { content } => ("paragraph", 0u8, content.text.as_str()),
                NodeKind::Heading { level, content, .. } => {
                    ("heading", *level, content.text.as_str())
                }
                NodeKind::CodeBlock { source, .. } => ("code_block", 0, source.as_str()),
                NodeKind::Equation { source, .. } => ("equation", 0, source.as_str()),
                NodeKind::Diagram { source, .. } => ("diagram", 0, source.as_str()),
                _ => ("structured", 0, ""),
            };

            let desired_owner: Option<&str> = if track_section_owner {
                if matches!(node.kind, NodeKind::Heading { .. }) {
                    current_heading = Some(node.id.as_str());
                    None
                } else {
                    current_heading
                }
            } else {
                None
            };

            let kind_json = serde_json::to_string(&node.kind)?;

            let tid = if let Some(&existing_tid) = existing_by_id.get(node.id.as_str()) {
                retained.insert(existing_tid);
                let cur_parent = self.tree.parent(existing_tid).unwrap_or(TreeParentId::Root);
                let siblings = self.tree.children(parent).unwrap_or_default();
                let cur_pos = siblings.iter().position(|&x| x == existing_tid);
                if cur_parent != parent || cur_pos != Some(target_idx) {
                    let max_idx = if cur_parent == parent {
                        siblings.len().saturating_sub(1)
                    } else {
                        siblings.len()
                    };
                    self.tree
                        .mov_to(existing_tid, parent, target_idx.min(max_idx))
                        .map_err(haru_model::Error::replica)?;
                }
                let meta = self
                    .tree
                    .get_meta(existing_tid)
                    .map_err(haru_model::Error::replica)?;
                if self.read_string(&meta, "kind").as_deref() != Some(kind_tag) {
                    meta.insert("kind", kind_tag)
                        .map_err(haru_model::Error::replica)?;
                }
                if self.read_i64(&meta, "level") != level as i64 {
                    meta.insert("level", level as i64)
                        .map_err(haru_model::Error::replica)?;
                }
                if self.read_string(&meta, "kind_json").as_deref() != Some(kind_json.as_str()) {
                    meta.insert("kind_json", kind_json.as_str())
                        .map_err(haru_model::Error::replica)?;
                }
                let cur_owner = self.read_string(&meta, "section_owner");
                if cur_owner.as_deref() != desired_owner {
                    match desired_owner {
                        Some(owner) => {
                            meta.insert("section_owner", owner)
                                .map_err(haru_model::Error::replica)?;
                        }
                        None => {
                            let _ = meta.delete("section_owner");
                        }
                    }
                }
                // Apply minimal incremental LoroText diff instead of replacing the container.
                let text = self.text_of(existing_tid);
                Self::apply_incremental_text_diff(&text, text_str)?;
                existing_tid
            } else {
                let siblings_len = self.tree.children(parent).map(|v| v.len()).unwrap_or(0);
                let tid = self
                    .tree
                    .create_at(parent, target_idx.min(siblings_len))
                    .map_err(haru_model::Error::replica)?;
                retained.insert(tid);
                let meta = self
                    .tree
                    .get_meta(tid)
                    .map_err(haru_model::Error::replica)?;
                meta.insert("node_id", node.id.as_str())
                    .map_err(haru_model::Error::replica)?;
                meta.insert("kind", kind_tag)
                    .map_err(haru_model::Error::replica)?;
                meta.insert("level", level as i64)
                    .map_err(haru_model::Error::replica)?;
                meta.insert("kind_json", kind_json.as_str())
                    .map_err(haru_model::Error::replica)?;
                if let Some(owner) = desired_owner {
                    meta.insert("section_owner", owner)
                        .map_err(haru_model::Error::replica)?;
                }
                let text = meta
                    .insert_container("text", LoroText::new())
                    .map_err(haru_model::Error::replica)?;
                if !text_str.is_empty() {
                    text.insert(0, text_str)
                        .map_err(haru_model::Error::replica)?;
                }
                tid
            };

            if let Some(children) = node.children() {
                self.reconcile_v3_children(
                    TreeParentId::Node(tid),
                    children,
                    false,
                    existing_by_id,
                    retained,
                )?;
            }
        }
        Ok(())
    }

    fn apply_incremental_text_diff(text: &LoroText, target: &str) -> haru_model::Result<()> {
        let current = text.to_string();
        if current == target {
            return Ok(());
        }
        let cur_chars: Vec<char> = current.chars().collect();
        let tgt_chars: Vec<char> = target.chars().collect();
        let mut prefix = 0;
        let min_len = cur_chars.len().min(tgt_chars.len());
        while prefix < min_len && cur_chars[prefix] == tgt_chars[prefix] {
            prefix += 1;
        }
        let mut suffix = 0;
        while suffix < (min_len - prefix)
            && cur_chars[cur_chars.len() - 1 - suffix] == tgt_chars[tgt_chars.len() - 1 - suffix]
        {
            suffix += 1;
        }
        let del_len = cur_chars.len() - prefix - suffix;
        if del_len > 0 {
            text.delete(prefix, del_len)
                .map_err(haru_model::Error::replica)?;
        }
        let ins_slice: String = tgt_chars[prefix..tgt_chars.len() - suffix].iter().collect();
        if !ins_slice.is_empty() {
            text.insert(prefix, &ins_slice)
                .map_err(haru_model::Error::replica)?;
        }
        Ok(())
    }

    /// Reconstructs a normalized `DocumentV3` from this replica's `v3_doc` LoroTree.
    pub fn project_v3(&self) -> haru_model::Result<haru_model::editor_v3::DocumentV3> {
        let nodes = self.read_v3_children(TreeParentId::Root)?;
        let mut doc = haru_model::editor_v3::DocumentV3::new(nodes);
        haru_model::editor_v3::normalize(&mut doc);
        haru_model::editor_v3::validate(&doc)?;
        Ok(doc)
    }

    fn read_v3_children(
        &self,
        parent: TreeParentId,
    ) -> haru_model::Result<Vec<haru_model::editor_v3::Node>> {
        use haru_model::editor_v3::{Node, NodeId, NodeKind, TextContent};
        let Some(children) = self.tree.children(parent) else {
            return Ok(Vec::new());
        };
        let mut out = Vec::with_capacity(children.len());
        for tid in children {
            let meta = self.meta_of(tid);
            let node_id = NodeId::new(self.read_string(&meta, "node_id").unwrap_or_default());
            let live_text = self.text_of(tid).to_string();
            let live_children = self.read_v3_children(TreeParentId::Node(tid))?;
            let mut kind: NodeKind = if let Some(raw) = self.read_string(&meta, "kind_json") {
                serde_json::from_str(&raw)?
            } else {
                let tag = self
                    .read_string(&meta, "kind")
                    .unwrap_or_else(|| "paragraph".into());
                let level = self.read_i64(&meta, "level") as u8;
                if tag == "heading" {
                    NodeKind::Heading {
                        level: level.clamp(1, 6),
                        content: TextContent::plain(live_text.clone()),
                        attrs: Default::default(),
                    }
                } else {
                    NodeKind::Paragraph {
                        content: TextContent::plain(live_text.clone()),
                    }
                }
            };
            // Always prefer live CRDT LoroText for text-bearing nodes and live LoroTree children.
            match &mut kind {
                NodeKind::Paragraph { content } | NodeKind::Heading { content, .. } => {
                    content.text = live_text;
                }
                NodeKind::CodeBlock { source, .. }
                | NodeKind::Equation { source, .. }
                | NodeKind::Diagram { source, .. } => {
                    *source = live_text;
                }
                NodeKind::Callout { children, .. }
                | NodeKind::Blockquote { children, .. }
                | NodeKind::ListItem { children, .. } => {
                    *children = live_children;
                }
                NodeKind::BulletList { items }
                | NodeKind::OrderedList { items, .. }
                | NodeKind::Checklist { items } => {
                    *items = live_children;
                }
                _ => {}
            }
            out.push(Node { id: node_id, kind });
        }
        Ok(out)
    }

    fn project_children(&self, parent: TreeParentId) -> Vec<ReplicatedNode> {
        let Some(children) = self.tree.children(parent) else {
            return Vec::new();
        };
        children
            .into_iter()
            .map(|tid| {
                let meta = self.meta_of(tid);
                let node_id = self.read_string(&meta, "node_id").unwrap_or_default();
                let kind = self
                    .read_string(&meta, "kind")
                    .unwrap_or_else(|| "paragraph".into());
                let level = self.read_i64(&meta, "level") as u8;
                let section_owner = self.read_string(&meta, "section_owner");
                let text = self.text_of(tid).to_string();
                let kids = self.project_children(TreeParentId::Node(tid));
                ReplicatedNode {
                    tree_id: format!("{}:{}", tid.peer, tid.counter),
                    node_id,
                    kind,
                    level,
                    text,
                    section_owner,
                    children: kids,
                }
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn concurrent_paragraph_edits_and_moves_converge() {
        let a = EditorTreeReplica::new(1);
        let p1 = a.append_node(
            TreeParentId::Root,
            "p1",
            "paragraph",
            0,
            "Hello world",
            None,
        );
        let p2 = a.append_node(
            TreeParentId::Root,
            "p2",
            "paragraph",
            0,
            "Second para",
            None,
        );
        let b = a.fork(2);

        // Peer A moves p2 before p1; Peer B concurrently edits p2's text.
        a.tree.mov_to(p2, TreeParentId::Root, 0).unwrap();
        a.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));

        b.text_of(p2).insert(6, " edited").unwrap();
        b.text_of(p1).insert(5, " Haru").unwrap();
        b.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));

        a.sync_with(&b);
        let norm_a = a.project_normalized();
        let norm_b = b.project_normalized();
        assert_eq!(norm_a, norm_b, "Replicas must converge identically");
        assert_eq!(norm_a.len(), 2);
        assert_eq!(norm_a[0].node_id, "p2");
        assert_eq!(norm_a[0].text, "Second edited para");
        assert_eq!(norm_a[1].node_id, "p1");
        assert_eq!(norm_a[1].text, "Hello Haru world");
    }

    #[test]
    fn concurrent_paragraph_split_and_suffix_edit_recovers_content_deterministically() {
        let a = EditorTreeReplica::new(1);
        let p1 = a.append_node(
            TreeParentId::Root,
            "p1",
            "paragraph",
            0,
            "The editor uses native rendering.",
            None,
        );
        let b = a.fork(2);

        // Device A splits after "The editor uses " (byte offset 16).
        let _p2 = a.split_paragraph(p1, 16, "p2");

        // Device B concurrently inserts "fast " before "native rendering." (char offset 16).
        b.text_of(p1).insert(16, "fast ").unwrap();
        b.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));

        a.sync_with(&b);
        let norm_a = a.project_normalized();
        let norm_b = b.project_normalized();
        assert_eq!(
            norm_a, norm_b,
            "Split + suffix edit must converge identically"
        );
        assert_eq!(norm_a.len(), 2);
        assert_eq!(norm_a[0].text, "The editor uses ");
        assert_eq!(norm_a[1].text, "fast native rendering.");
    }

    #[test]
    fn concurrent_section_move_and_inner_insertion_keeps_section_coherent() {
        let a = EditorTreeReplica::new(1);
        let _h_arch = a.append_node(
            TreeParentId::Root,
            "h-arch",
            "heading",
            1,
            "Architecture",
            None,
        );
        let _p_intro = a.append_node(
            TreeParentId::Root,
            "p-intro",
            "paragraph",
            0,
            "Introduction.",
            Some("h-arch"),
        );
        let h_rend = a.append_node(
            TreeParentId::Root,
            "h-rend",
            "heading",
            2,
            "Rendering",
            None,
        );
        let p_tk = a.append_node(
            TreeParentId::Root,
            "p-tk",
            "paragraph",
            0,
            "TextKit info.",
            Some("h-rend"),
        );
        let _h_test = a.append_node(TreeParentId::Root, "h-test", "heading", 2, "Testing", None);
        let _p_suite = a.append_node(
            TreeParentId::Root,
            "p-suite",
            "paragraph",
            0,
            "Conformance.",
            Some("h-test"),
        );

        let b = a.fork(2);

        // Device A moves section "Rendering" ([h-rend, p-tk]) after "Testing" (index 6).
        a.move_section(&[h_rend, p_tk], 6);

        // Device B concurrently inserts a new paragraph inside "Rendering" (right after p-tk, index 4).
        let _p_new = b.insert_node_at(
            TreeParentId::Root,
            4,
            "p-new",
            "paragraph",
            0,
            "Incremental layout.",
            Some("h-rend"),
        );

        a.sync_with(&b);
        let norm_a = a.project_normalized();
        let norm_b = b.project_normalized();
        assert_eq!(
            norm_a, norm_b,
            "Section move + inner insert must converge identically"
        );
        let ids: Vec<&str> = norm_a.iter().map(|n| n.node_id.as_str()).collect();
        assert_eq!(
            ids,
            vec!["h-arch", "p-intro", "h-test", "p-suite", "h-rend", "p-tk", "p-new"],
            "Newly inserted paragraph inside Rendering must stay with Rendering after move"
        );
    }

    #[test]
    fn scoped_undo_manager_isolates_editor_from_entity_fields() {
        let a = EditorTreeReplica::new(1);
        let mut editor_undo = loro::UndoManager::new(&a.doc);
        editor_undo.add_exclude_origin_prefix(FIELD_ORIGIN);

        let p1 = a.append_node(TreeParentId::Root, "p1", "paragraph", 0, "Initial", None);
        editor_undo.clear();

        // 1. User edits editor text.
        a.text_of(p1).insert(7, " draft").unwrap();
        a.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));

        // 2. User changes task status & priority in the inspector (same LoroDoc!).
        a.set_entity_field("status", "in_progress");
        a.set_entity_field("priority", "high");

        // 3. User presses Cmd+Z in the editor -> MUST undo " draft" ONLY, never status/priority!
        assert!(editor_undo.undo().unwrap());
        assert_eq!(a.text_of(p1).to_string(), "Initial");
        assert_eq!(a.entity_field("status").as_deref(), Some("in_progress"));
        assert_eq!(a.entity_field("priority").as_deref(), Some("high"));

        // 4. Redo restores " draft" cleanly.
        assert!(editor_undo.redo().unwrap());
        assert_eq!(a.text_of(p1).to_string(), "Initial draft");
    }

    proptest::proptest! {
        #[test]
        fn randomized_two_peer_tree_operations_converge(
            ops_a in proptest::collection::vec((0u8..4, 0usize..5, "[a-z가-힣]{1,6}"), 1..12),
            ops_b in proptest::collection::vec((0u8..4, 0usize..5, "[a-z가-힣]{1,6}"), 1..12),
        ) {
            let a = EditorTreeReplica::new(1);
            let _h1 = a.append_node(TreeParentId::Root, "h1", "heading", 1, "Title", None);
            let _p1 = a.append_node(TreeParentId::Root, "p1", "paragraph", 0, "Alpha beta", Some("h1"));
            let _p2 = a.append_node(TreeParentId::Root, "p2", "paragraph", 0, "Gamma delta", Some("h1"));
            let b = a.fork(2);

            let apply = |rep: &EditorTreeReplica, ops: &[(u8, usize, String)], prefix: &str| {
                for (step, (kind, idx_seed, text)) in ops.iter().enumerate() {
                    let kids = rep.tree.children(TreeParentId::Root).unwrap_or_default();
                    if kids.is_empty() { continue; }
                    let target = kids[*idx_seed % kids.len()];
                    match kind {
                        0 => {
                            let t = rep.text_of(target);
                            let len = t.len_unicode();
                            let pos = if len == 0 { 0 } else { *idx_seed % (len + 1) };
                            let _ = t.insert(pos, text);
                            rep.doc.commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
                        }
                        1 => {
                            let new_id = format!("{prefix}-n{step}");
                            let _ = rep.append_node(TreeParentId::Root, &new_id, "paragraph", 0, text, Some("h1"));
                        }
                        2 => {
                            if kids.len() > 1 {
                                let dest = (*idx_seed + 1) % kids.len();
                                let _ = rep.tree.mov_to(target, TreeParentId::Root, dest);
                                rep.doc.commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
                            }
                        }
                        _ => {
                            let t = rep.text_of(target);
                            let s = t.to_string();
                            let chars = s.chars().count();
                            if chars > 1 {
                                let del_pos = *idx_seed % chars;
                                let _ = t.delete(del_pos, 1);
                                rep.doc.commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
                            }
                        }
                    }
                }
            };

            apply(&a, &ops_a, "a");
            apply(&b, &ops_b, "b");
            a.sync_with(&b);
            proptest::prop_assert_eq!(a.project_normalized(), b.project_normalized());
        }
    }

    #[test]
    fn document_v3_replica_roundtrip_and_v2_version_gate() {
        use haru_model::editor_v3::{
            CalloutVariant, DocumentV3, Node, NodeId, NodeKind, TextContent,
        };
        use haru_model::Domain;

        let v3 = DocumentV3::new(vec![
            Node::heading("h-1", 1, "Architecture"),
            Node {
                id: NodeId::new("c-1"),
                kind: NodeKind::Callout {
                    variant: CalloutVariant::Note,
                    children: vec![Node::paragraph("p-in", "Inside callout")],
                },
            },
            Node {
                id: NodeId::new("eq-1"),
                kind: NodeKind::Equation {
                    source: "E=mc^2".into(),
                    display: true,
                },
            },
            Node {
                id: NodeId::new("check-list"),
                kind: NodeKind::Checklist {
                    items: vec![Node {
                        id: NodeId::new("check-item"),
                        kind: NodeKind::ListItem {
                            checked: Some(true),
                            children: vec![Node {
                                id: NodeId::new("check-text"),
                                kind: NodeKind::Paragraph {
                                    content: TextContent::plain("Persist this checklist"),
                                },
                            }],
                        },
                    }],
                },
            },
        ]);

        let rep = crate::Document::restore(None).expect("new replica");
        let change = rep
            .write_v3(Domain::Notes, "note-1", &v3, 1)
            .expect("write_v3 must succeed");
        assert!(rep.is_v3());
        assert!(!rep.is_rich(), "V3 must not masquerade as V2");

        // Mixed-version sync gate: V2 project/edit must reject V3 replica cleanly!
        let v2_err = rep.project(Domain::Notes, "note-1", 1);
        assert!(v2_err.is_err(), "V2 client must reject V3 document");
        let v2_edit_err = rep.edit(
            Domain::Notes,
            &serde_json::json!({"id": "note-1", "richVersion": 2, "body": "overwrite"}),
            2,
        );
        assert!(
            v2_edit_err.is_err(),
            "V2 client must not overwrite V3 document"
        );

        // Snapshot restore + read_v3 must preserve exact tree and IDs!
        let restored = crate::Document::restore(Some(&change.snapshot)).expect("restore");
        let projected = restored.read_v3().expect("read_v3");
        assert_eq!(projected, v3);

        // V3-enabled row projection & edit path (`project_with_v3(..., true)` + `edit` with `richVersion: 3`)
        let v3_row = restored
            .project_with_v3(Domain::Notes, "note-1", 2, true)
            .expect("project_with_v3(allow_v3=true) must succeed");
        assert_eq!(v3_row["richVersion"], 3);
        assert_eq!(v3_row["richDocumentV3"]["version"], 3);
        assert!(v3_row.get("richBlocks").is_none(), "unsupported V3 nodes retain typed reads without a lossy V2 projection");
        let edited = restored
            .edit(
                Domain::Notes,
                &serde_json::json!({
                    "id": "note-1",
                    "body": "Architecture\nInside callout",
                    "richVersion": 3,
                    "richDocumentV3": v3_row["richDocumentV3"],
                }),
                3,
            )
            .expect("V3 edit must succeed");
        let reopened = crate::Document::restore(Some(&edited.snapshot)).expect("reopen");
        assert_eq!(reopened.read_v3().expect("read_v3 after edit"), v3);
    }

    #[test]
    fn load_v3_reconciles_incrementally_and_tracks_section_ownership() {
        use haru_model::editor_v3::{DocumentV3, Node};

        let rep = EditorTreeReplica::new(1);
        let v1 = DocumentV3::new(vec![
            Node::heading("h1", 1, "One"),
            Node::paragraph("p1", "First"),
            Node::heading("h2", 1, "Two"),
            Node::paragraph("p2", "Second"),
        ]);
        rep.load_v3(&v1).expect("initial load");
        assert_eq!(rep.project_v3().unwrap(), v1);
        let ids_before: Vec<TreeID> = rep.tree.children(TreeParentId::Root).unwrap();

        // Reorder p2 across the heading boundary and edit p1 in place.
        let v2 = DocumentV3::new(vec![
            Node::heading("h1", 1, "One"),
            Node::paragraph("p1", "First edited"),
            Node::paragraph("p2", "Second"),
            Node::heading("h2", 1, "Two"),
        ]);
        rep.load_v3(&v2).expect("incremental load");
        assert_eq!(rep.project_v3().unwrap(), v2);

        let ids_after: Vec<TreeID> = rep.tree.children(TreeParentId::Root).unwrap();
        assert_eq!(ids_before.len(), ids_after.len());
        for tid in &ids_after {
            assert!(
                ids_before.contains(tid),
                "existing TreeID must be preserved"
            );
        }
        let p2_tid = ids_after[2];
        assert_eq!(
            rep.read_string(&rep.meta_of(p2_tid), "section_owner")
                .as_deref(),
            Some("h1"),
            "p2 moved into h1's section must replicate updated ownership"
        );
        let norm_ids: Vec<String> = rep
            .project_normalized()
            .into_iter()
            .map(|n| n.node_id)
            .collect();
        assert_eq!(norm_ids, vec!["h1", "p1", "p2", "h2"]);

        // Deliberately move p1 to the end and update ownership to h2 in one commit.
        let p1_tid = ids_after[1];
        rep.move_node_with_section_owner(p1_tid, TreeParentId::Root, 3, Some("h2"));
        let moved = rep.project_v3().unwrap();
        let moved_ids: Vec<&str> = moved.nodes.iter().map(|n| n.id.as_str()).collect();
        assert_eq!(moved_ids, vec!["h1", "p2", "h2", "p1"]);
        assert_eq!(
            rep.read_string(&rep.meta_of(p1_tid), "section_owner")
                .as_deref(),
            Some("h2")
        );
        // Normalization must keep the deliberate move instead of pulling p1 back to h1.
        let norm_ids: Vec<String> = rep
            .project_normalized()
            .into_iter()
            .map(|n| n.node_id)
            .collect();
        assert_eq!(norm_ids, vec!["h1", "p2", "h2", "p1"]);
    }
}
