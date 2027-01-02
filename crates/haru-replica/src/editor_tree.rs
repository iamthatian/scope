//! Phase 3 Loro concurrency prototype for Haru Editor V3.
//!
//! Empirically validates the four critical CRDT design decisions from V3 Part X & XI:
//! 1. `LoroTree` + per-node `LoroText` concurrent edits, moves, and deletes.
//! 2. Concurrent paragraph split + suffix edit (naive vs cursor-anchored recovery).
//! 3. Concurrent heading section movement + inner insertion (flat vs section-owner tag).
//! 4. Scoped local `UndoManager` isolating editor history from entity fields (`status`, `priority`).

use loro::{
    cursor::Side, ExportMode, LoroDoc, LoroMap, LoroText, LoroTree, LoroValue, ToJson, TreeID,
    TreeParentId,
};
use std::borrow::Cow;
use std::collections::HashMap;

pub const EDITOR_ORIGIN: &str = "editor:";
pub const FIELD_ORIGIN: &str = "field:";

fn table_cell_container_name(node_id: &str, cell_id: &str) -> String {
    let encode = |value: &str| {
        value
            .as_bytes()
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect::<String>()
    };
    format!("v3_table_cell_{}_{}", encode(node_id), encode(cell_id))
}

fn v3_mark_style(kind: &haru_model::editor_v3::MarkKind) -> haru_model::Result<(String, String)> {
    let value = serde_json::to_string(kind)?;
    use haru_model::editor_v3::MarkKind;
    let family = match kind {
        MarkKind::Bold => "bold",
        MarkKind::Italic => "italic",
        MarkKind::Underline => "underline",
        MarkKind::Strike => "strike",
        MarkKind::Code => "code",
        MarkKind::Highlight { .. } => "highlight",
        MarkKind::TextColor { .. } => "text_color",
        MarkKind::Link { .. } => "link",
        MarkKind::EntityRef { .. } => "entity_ref",
        MarkKind::Superscript => "superscript",
        MarkKind::Subscript => "subscript",
        MarkKind::InlineMath { .. } => "inline_math",
        MarkKind::Footnote { .. } => "footnote",
        MarkKind::Wiki { .. } => "wiki",
        MarkKind::Term { .. } => "term",
        MarkKind::Definition { .. } => "definition",
        MarkKind::Html { .. } => "html",
        MarkKind::Image { .. } => "image",
        MarkKind::Native { name, .. } => return Ok((format!("v3mark_native_{name}"), value)),
        MarkKind::Object { .. } => "object",
    };
    let key = format!("v3mark_{family}");
    Ok((key, value))
}

const V3_MARK_STYLE_KEYS: [&str; 19] = [
    "v3mark_bold",
    "v3mark_italic",
    "v3mark_underline",
    "v3mark_strike",
    "v3mark_code",
    "v3mark_highlight",
    "v3mark_text_color",
    "v3mark_link",
    "v3mark_entity_ref",
    "v3mark_superscript",
    "v3mark_subscript",
    "v3mark_inline_math",
    "v3mark_footnote",
    "v3mark_wiki",
    "v3mark_term",
    "v3mark_definition",
    "v3mark_html",
    "v3mark_image",
    "v3mark_object",
];

pub(crate) fn configure_styles(doc: &LoroDoc) {
    let mut styles = loro::StyleConfigMap::new();
    for key in crate::body::STYLES
        .into_iter()
        .chain(std::iter::once(crate::body::EMBED))
        .chain(crate::inline::KEYS)
        .chain(V3_MARK_STYLE_KEYS)
    {
        styles.insert(
            key.into(),
            loro::StyleConfig {
                expand: loro::ExpandType::None,
            },
        );
    }
    // Nested structural spans (for example quote and heading) can
    // occupy the same UTF-16 range. They need independent Loro styles.
    for name in haru_model::rich::KINDS {
        styles.insert(
            format!("v3mark_native_{name}").into(),
            loro::StyleConfig {
                expand: loro::ExpandType::None,
            },
        );
    }
    doc.config_text_style(styles);
}

pub(crate) fn utf16_to_char_offset(text: &str, target: usize) -> Option<usize> {
    let mut units = 0;
    for (index, ch) in text.chars().enumerate() {
        if units == target {
            return Some(index);
        }
        units += ch.len_utf16();
        if units > target {
            return None;
        }
    }
    (units == target).then_some(text.chars().count())
}

pub(crate) fn char_to_utf16_offset(text: &str, target: usize) -> usize {
    text.chars().take(target).map(char::len_utf16).sum()
}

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
    /// Builds the canonical first V3 tree for an entity on a deterministic
    /// bootstrap peer. Multiple devices migrating the same V2 frontier import
    /// identical Loro operations instead of creating duplicate tree nodes.
    pub fn bootstrap_v3(
        v3: &haru_model::editor_v3::DocumentV3,
        peer_id: u64,
    ) -> haru_model::Result<LoroDoc> {
        let doc = LoroDoc::new();
        doc.set_peer_id(peer_id)
            .map_err(haru_model::Error::replica)?;
        Self::from_loro_doc(doc.clone()).load_v3(v3)?;
        Ok(doc)
    }

    pub fn from_loro_doc(doc: LoroDoc) -> Self {
        configure_styles(&doc);
        let tree = doc.get_tree("v3_doc");
        tree.enable_fractional_index(0);
        Self { doc, tree }
    }

    pub fn new(peer_id: u64) -> Self {
        let doc = LoroDoc::new();
        doc.set_peer_id(peer_id).expect("set_peer_id");
        Self::from_loro_doc(doc)
    }

    pub fn fork(&self, new_peer_id: u64) -> Self {
        let snap = self.doc.export(ExportMode::Snapshot).expect("snapshot");
        let doc = LoroDoc::from_snapshot(&snap).expect("from_snapshot");
        doc.set_peer_id(new_peer_id).expect("set_peer_id");
        Self::from_loro_doc(doc)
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
            (0, None),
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

    /// A root splice can only change section ownership until the next
    /// heading. Unaffected roots already occupy the correct relative order.
    pub(crate) fn splice_native_roots(
        &self,
        old: std::ops::Range<usize>,
        target: &haru_model::editor_v3::DocumentV3,
        inserted: usize,
    ) -> haru_model::Result<()> {
        use haru_model::editor_v3::{Node, NodeKind};
        let roots = self.tree.children(TreeParentId::Root).unwrap_or_default();
        let mut existing = HashMap::new();
        for &id in roots.get(old.clone()).ok_or("Invalid root splice")? {
            let name = self
                .read_string(&self.meta_of(id), "node_id")
                .ok_or("Missing root identity")?;
            existing.insert(name, id);
            self.collect_existing_nodes(TreeParentId::Node(id), &mut existing);
        }
        let heading = |n: &Node| matches!(n.kind, NodeKind::Heading { .. });
        let owner = target.nodes[..old.start]
            .iter()
            .rev()
            .find(|n| heading(n))
            .map(|n| n.id.as_str());
        let end = old.start + inserted;
        let mut retained = std::collections::HashSet::new();
        self.reconcile_v3_children(
            TreeParentId::Root,
            &target.nodes[old.start..end],
            (old.start, owner),
            &mut existing,
            &mut retained,
        )?;
        for (_, id) in existing {
            if !retained.contains(&id) && !self.tree.is_node_deleted(&id).unwrap_or(false) {
                self.tree.delete(id).map_err(haru_model::Error::replica)?;
            }
        }
        let ids = self.tree.children(TreeParentId::Root).unwrap_or_default();
        if ids.len() != target.nodes.len()
            || ids[..old.start] != roots[..old.start]
            || ids[end..] != roots[old.end..]
        {
            return Err("Native splice changed unrelated roots".into());
        }
        let next_owner = target.nodes[..end]
            .iter()
            .rev()
            .find(|n| heading(n))
            .map(|n| n.id.as_str());
        for (&id, node) in ids[end..].iter().zip(&target.nodes[end..]) {
            if heading(node) {
                break;
            }
            let meta = self.meta_of(id);
            if self.read_string(&meta, "section_owner").as_deref() == next_owner {
                break;
            }
            if let Some(owner) = next_owner {
                meta.insert("section_owner", owner)
                    .map_err(haru_model::Error::replica)?;
            } else {
                meta.delete("section_owner")
                    .map_err(haru_model::Error::replica)?;
            }
        }
        self.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
        if inserted > 0 {
            let mut slice =
                haru_model::editor_v3::DocumentV3::new(self.read_v3_nodes(&ids[old.start..end])?);
            haru_model::editor_v3::normalize(&mut slice);
            if slice.nodes != target.nodes[old.start..end] {
                return Err("Native splice projection mismatch".into());
            }
        }
        Ok(())
    }

    pub(crate) fn collect_existing_nodes(
        &self,
        parent: TreeParentId,
        out: &mut HashMap<String, TreeID>,
    ) {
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

    /// Native line identity and presentation metadata are replicated as a
    /// separate per-node value so they can evolve without replacing kind data.
    fn sync_native_layout(
        &self,
        meta: &LoroMap,
        native: Option<&haru_model::editor_v3::NativeLayout>,
    ) -> haru_model::Result<()> {
        match native {
            Some(layout) => {
                let encoded = serde_json::to_string(layout)?;
                if self.read_string(meta, "native_json").as_deref() != Some(encoded.as_str()) {
                    meta.insert("native_json", encoded.as_str())
                        .map_err(haru_model::Error::replica)?;
                }
            }
            None => {
                if meta.get("native_json").is_some() {
                    meta.delete("native_json")
                        .map_err(haru_model::Error::replica)?;
                }
            }
        }
        Ok(())
    }

    fn sync_kind_payload(
        &self,
        meta: &LoroMap,
        node: &haru_model::editor_v3::Node,
    ) -> haru_model::Result<()> {
        let mut attrs = serde_json::to_value(&node.kind)?;
        let table_payload = if let haru_model::editor_v3::NodeKind::Table { header, rows, .. } =
            &node.kind
        {
            for cell in header
                .cells
                .iter()
                .chain(rows.iter().flat_map(|row| row.cells.iter()))
            {
                let cell_text = self.doc.get_text(table_cell_container_name(
                    node.id.as_str(),
                    cell.id.as_str(),
                ));
                Self::apply_incremental_text_diff(&cell_text, &cell.content.text)?;
                Self::sync_v3_marks(&cell_text, &cell.content.text, &cell.content.marks)?;
            }
            let mut table = attrs.clone();
            fn strip_cell_text(value: &mut serde_json::Value) {
                if let Some(object) = value.as_object_mut() {
                    if let Some(content) = object.get_mut("content").and_then(|v| v.as_object_mut())
                    {
                        content.remove("text");
                        content.remove("marks");
                    }
                    for child in object.values_mut() {
                        strip_cell_text(child);
                    }
                } else if let Some(array) = value.as_array_mut() {
                    for child in array {
                        strip_cell_text(child);
                    }
                }
            }
            strip_cell_text(&mut table);
            Some(serde_json::to_string(&table)?)
        } else {
            None
        };
        if let Some(value) = attrs.as_object_mut() {
            value.remove("children");
            value.remove("items");
            if matches!(
                node.kind,
                haru_model::editor_v3::NodeKind::CodeBlock { .. }
                    | haru_model::editor_v3::NodeKind::Equation { .. }
                    | haru_model::editor_v3::NodeKind::Diagram { .. }
            ) {
                value.remove("source");
            }
            if let Some(content) = value.get_mut("content").and_then(|v| v.as_object_mut()) {
                content.remove("text");
                content.remove("marks");
            }
            if value.get("kind").and_then(|v| v.as_str()) == Some("table") {
                value.retain(|key, _| key == "kind");
            }
        }
        let attrs_json = serde_json::to_string(&attrs)?;
        if self.read_string(meta, "attrs_json").as_deref() != Some(attrs_json.as_str()) {
            meta.insert("attrs_json", attrs_json.as_str())
                .map_err(haru_model::Error::replica)?;
        }
        match table_payload {
            Some(payload) => {
                if self.read_string(meta, "table_json").as_deref() != Some(payload.as_str()) {
                    meta.insert("table_json", payload.as_str())
                        .map_err(haru_model::Error::replica)?;
                }
            }
            None => {
                if meta.get("table_json").is_some() {
                    meta.delete("table_json")
                        .map_err(haru_model::Error::replica)?;
                }
            }
        }
        Ok(())
    }

    fn reconcile_v3_children(
        &self,
        parent: TreeParentId,
        nodes: &[haru_model::editor_v3::Node],
        placement: (usize, Option<&str>),
        existing_by_id: &mut HashMap<String, TreeID>,
        retained: &mut std::collections::HashSet<TreeID>,
    ) -> haru_model::Result<()> {
        use haru_model::editor_v3::NodeKind;
        let (offset, mut current_heading) = placement;

        for (index, node) in nodes.iter().enumerate() {
            let target_idx = offset + index;
            let (kind_tag, level, text_str) = match &node.kind {
                NodeKind::Paragraph { content } => ("paragraph", 0u8, content.text.as_str()),
                NodeKind::Heading { level, content, .. } => {
                    ("heading", *level, content.text.as_str())
                }
                NodeKind::CodeBlock { source, .. } => ("code_block", 0, source.as_str()),
                NodeKind::Equation { source, .. } => ("equation", 0, source.as_str()),
                NodeKind::Diagram { source, .. } => ("diagram", 0, source.as_str()),
                NodeKind::Section { .. } => ("section", 0, ""),
                _ => ("structured", 0, ""),
            };

            let desired_owner: Option<&str> = if parent == TreeParentId::Root {
                if matches!(node.kind, NodeKind::Heading { .. }) {
                    current_heading = Some(node.id.as_str());
                    None
                } else {
                    current_heading
                }
            } else {
                None
            };

            let kind_json = serde_json::to_string(&serde_json::json!({"kind": kind_tag}))?;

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
                self.sync_kind_payload(&meta, node)?;
                self.sync_native_layout(&meta, node.native.as_ref())?;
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
                self.sync_kind_payload(&meta, node)?;
                self.sync_native_layout(&meta, node.native.as_ref())?;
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
                    (0, None),
                    existing_by_id,
                    retained,
                )?;
            }
            if let haru_model::editor_v3::NodeKind::Paragraph { content }
            | haru_model::editor_v3::NodeKind::Heading { content, .. } = &node.kind
            {
                Self::sync_v3_marks(&self.text_of(tid), &content.text, &content.marks)?;
            }
        }
        Ok(())
    }

    /// A content-only splice has already proved the entire subtree shape,
    /// object identities and attributes unchanged. Touch only live text leaves.
    pub(crate) fn write_native_content(
        &self,
        tids: &[TreeID],
        nodes: &[haru_model::editor_v3::Node],
        map: &mut haru_model::editor_v3::PositionMap,
    ) -> haru_model::Result<()> {
        if tids.len() != nodes.len() {
            return Err("Native subtree changed".into());
        }
        for (&tid, node) in tids.iter().zip(nodes) {
            if let Some(content) = node.text_content() {
                let text = self.text_of(tid);
                if let Some((start, removed_len, inserted_len)) =
                    Self::apply_incremental_text_diff(&text, &content.text)?
                {
                    map.push(haru_model::editor_v3::PositionTransform::ReplaceText {
                        node_id: node.id.clone(),
                        start,
                        removed_len,
                        inserted_len,
                    });
                }
                Self::sync_v3_marks(&text, &content.text, &content.marks)?;
            } else if let Some(children) = node.children() {
                let ids = self
                    .tree
                    .children(TreeParentId::Node(tid))
                    .unwrap_or_default();
                self.write_native_content(&ids, children, map)?;
            }
        }
        Ok(())
    }

    fn apply_incremental_text_diff(
        text: &LoroText,
        target: &str,
    ) -> haru_model::Result<Option<(usize, usize, usize)>> {
        let current = text.to_string();
        if current == target {
            return Ok(None);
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
        let units = |chars: &[char]| chars.iter().map(|c| c.len_utf16()).sum();
        Ok(Some((
            units(&cur_chars[..prefix]),
            units(&cur_chars[prefix..prefix + del_len]),
            ins_slice.encode_utf16().count(),
        )))
    }

    fn v3_mark_ranges(text: &LoroText) -> HashMap<String, Vec<(usize, usize, String)>> {
        let mut out: HashMap<String, Vec<(usize, usize, String)>> = HashMap::new();
        let mut cursor = 0;
        for delta in text.to_delta() {
            if let loro::TextDelta::Insert { insert, attributes } = delta {
                let end = cursor + insert.chars().count();
                if let Some(attributes) = attributes {
                    for (key, value) in attributes.iter() {
                        if !key.starts_with("v3mark_") {
                            continue;
                        }
                        if let Some(value) = value.to_json_value().as_str() {
                            out.entry(key.clone()).or_default().push((
                                cursor,
                                end,
                                value.to_owned(),
                            ));
                        }
                    }
                }
                cursor = end;
            }
        }
        out
    }

    fn sync_v3_marks(
        text: &LoroText,
        content_text: &str,
        marks: &[haru_model::editor_v3::InlineMark],
    ) -> haru_model::Result<()> {
        let current = Self::v3_mark_ranges(text);
        let mut desired: HashMap<String, Vec<(usize, usize, String)>> = HashMap::new();
        for mark in marks {
            let Some(start) = utf16_to_char_offset(content_text, mark.start) else {
                return Err("Invalid V3 mark start boundary".into());
            };
            let Some(end) = utf16_to_char_offset(content_text, mark.start + mark.length) else {
                return Err("Invalid V3 mark end boundary".into());
            };
            let (key, value) = v3_mark_style(&mark.kind)?;
            desired.entry(key).or_default().push((start, end, value));
        }
        let mut keys: std::collections::BTreeSet<String> = current.keys().cloned().collect();
        keys.extend(desired.keys().cloned());
        for key in keys {
            let before = current.get(&key);
            let after = desired.get(&key);
            let mut points = before
                .into_iter()
                .flat_map(|entry| entry.iter())
                .chain(after.into_iter().flat_map(|entry| entry.iter()))
                .flat_map(|(start, end, _)| [*start, *end])
                .collect::<Vec<_>>();
            points.sort_unstable();
            points.dedup();
            for pair in points.windows(2) {
                let (start, end) = (pair[0], pair[1]);
                let old_value = before.and_then(|ranges| {
                    ranges
                        .iter()
                        .find(|(a, b, _)| *a <= start && end <= *b)
                        .map(|(_, _, value)| value)
                });
                let new_value = after.and_then(|ranges| {
                    ranges
                        .iter()
                        .find(|(a, b, _)| *a <= start && end <= *b)
                        .map(|(_, _, value)| value)
                });
                if old_value == new_value {
                    continue;
                }
                if let Some(value) = new_value {
                    text.mark(start..end, &key, value.as_str())
                        .map_err(haru_model::Error::replica)?;
                } else {
                    text.unmark(start..end, &key)
                        .map_err(haru_model::Error::replica)?;
                }
            }
        }
        Ok(())
    }

    fn project_v3_marks(
        text: &LoroText,
    ) -> haru_model::Result<Vec<haru_model::editor_v3::InlineMark>> {
        let live_text = text.to_string();
        let mut marks = Vec::new();
        for ranges in Self::v3_mark_ranges(text).into_values() {
            for (start, end, value) in ranges {
                let kind: haru_model::editor_v3::MarkKind = serde_json::from_str(&value)?;
                marks.push(haru_model::editor_v3::InlineMark {
                    start: char_to_utf16_offset(&live_text, start),
                    length: char_to_utf16_offset(&live_text, end)
                        - char_to_utf16_offset(&live_text, start),
                    kind: kind.clone(),
                });
            }
        }
        marks.sort_by(|a, b| (a.start, a.length, &a.kind).cmp(&(b.start, b.length, &b.kind)));
        Ok(marks)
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
        let Some(children) = self.tree.children(parent) else {
            return Ok(Vec::new());
        };
        self.read_v3_nodes(&children)
    }

    pub(crate) fn read_v3_nodes(
        &self,
        children: &[TreeID],
    ) -> haru_model::Result<Vec<haru_model::editor_v3::Node>> {
        use haru_model::editor_v3::{Node, NodeId, NodeKind, TextContent};
        let mut out = Vec::with_capacity(children.len());
        for &tid in children {
            let meta = self.meta_of(tid);
            let node_id = NodeId::new(self.read_string(&meta, "node_id").unwrap_or_default());
            let live_text = self.text_of(tid).to_string();
            let live_children = self.read_v3_children(TreeParentId::Node(tid))?;
            let mut kind: NodeKind = if let Some(raw) = self.read_string(&meta, "attrs_json") {
                let mut value: serde_json::Value = serde_json::from_str(&raw)?;
                if let Some(table) = self.read_string(&meta, "table_json") {
                    let mut table_value: serde_json::Value = serde_json::from_str(&table)?;
                    fn restore_cell_text(
                        value: &mut serde_json::Value,
                        doc: &LoroDoc,
                        node_id: &str,
                    ) -> haru_model::Result<()> {
                        if let Some(object) = value.as_object_mut() {
                            if let Some(cell_id) =
                                object.get("id").and_then(|v| v.as_str()).map(str::to_owned)
                            {
                                if let Some(content) =
                                    object.get_mut("content").and_then(|v| v.as_object_mut())
                                {
                                    let cell_text =
                                        doc.get_text(table_cell_container_name(node_id, &cell_id));
                                    content.insert(
                                        "text".into(),
                                        serde_json::Value::String(cell_text.to_string()),
                                    );
                                    let marks = EditorTreeReplica::project_v3_marks(&cell_text)?;
                                    content.insert("marks".into(), serde_json::to_value(marks)?);
                                }
                            }
                            for child in object.values_mut() {
                                restore_cell_text(child, doc, node_id)?;
                            }
                        } else if let Some(array) = value.as_array_mut() {
                            for child in array {
                                restore_cell_text(child, doc, node_id)?;
                            }
                        }
                        Ok(())
                    }
                    restore_cell_text(&mut table_value, &self.doc, node_id.as_str())?;
                    serde_json::from_value(table_value)?
                } else {
                    let object = value
                        .as_object_mut()
                        .ok_or_else(|| haru_model::Error::from("invalid V3 node attributes"))?;
                    let tag = object.get("kind").and_then(|v| v.as_str()).unwrap_or("");
                    match tag {
                        "paragraph" | "heading" => {
                            let marks = object
                                .get("content")
                                .and_then(|v| v.get("marks"))
                                .cloned()
                                .unwrap_or_else(|| serde_json::json!([]));
                            object.insert(
                                "content".into(),
                                serde_json::json!({"text": live_text, "marks": marks}),
                            );
                        }
                        "codeBlock" | "equation" | "diagram" => {
                            object.insert(
                                "source".into(),
                                serde_json::Value::String(live_text.clone()),
                            );
                        }
                        "bulletList" | "orderedList" | "checklist" => {
                            object.insert("items".into(), serde_json::to_value(&live_children)?);
                        }
                        "listItem" | "blockquote" | "callout" | "section" => {
                            object.insert("children".into(), serde_json::to_value(&live_children)?);
                        }
                        _ => {}
                    }
                    let value_debug = value.to_string();
                    serde_json::from_value(value).map_err(|error| {
                        haru_model::Error::from(format!(
                            "invalid V3 attributes {value_debug}: {error}"
                        ))
                    })?
                }
            } else if let Some(raw) = self.read_string(&meta, "kind_json") {
                // Read compatibility for snapshots written before kind payloads were split.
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
                    let live_marks = Self::project_v3_marks(&self.text_of(tid))?;
                    // Preserve marks from pre-style V3 snapshots until a new
                    // writer has materialized them into the LoroText container.
                    if !live_marks.is_empty() || content.marks.is_empty() {
                        content.marks = live_marks;
                    }
                }
                NodeKind::CodeBlock { source, .. }
                | NodeKind::Equation { source, .. }
                | NodeKind::Diagram { source, .. } => {
                    *source = live_text;
                }
                NodeKind::Callout { children, .. }
                | NodeKind::Blockquote { children, .. }
                | NodeKind::ListItem { children, .. }
                | NodeKind::Section { children } => {
                    *children = live_children;
                }
                NodeKind::BulletList { items }
                | NodeKind::OrderedList { items, .. }
                | NodeKind::Checklist { items } => {
                    *items = live_children;
                }
                _ => {}
            }
            let native = self
                .read_string(&meta, "native_json")
                .map(|raw| serde_json::from_str(&raw))
                .transpose()?;
            out.push(Node {
                native,
                id: node_id,
                kind,
            });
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
                native: None,
                id: NodeId::new("c-1"),
                kind: NodeKind::Callout {
                    variant: CalloutVariant::Note,
                    children: vec![Node::paragraph("p-in", "Inside callout")],
                },
            },
            Node {
                native: None,
                id: NodeId::new("eq-1"),
                kind: NodeKind::Equation {
                    source: "E=mc^2".into(),
                    display: true,
                },
            },
            Node {
                native: None,
                id: NodeId::new("check-list"),
                kind: NodeKind::Checklist {
                    items: vec![Node {
                        native: None,
                        id: NodeId::new("check-item"),
                        kind: NodeKind::ListItem {
                            checked: Some(true),
                            children: vec![Node {
                                native: None,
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
        let packet: serde_json::Value = serde_json::from_slice(&change.payload).unwrap();
        assert_eq!(packet["format"], 12);
        let (packet_id, delta) =
            crate::unpack(Domain::Notes, &crate::key(&change.payload), &change.payload).unwrap();
        assert_eq!(packet_id, "note-1");
        let packet_peer = crate::Document::restore(None).expect("packet peer");
        assert!(packet_peer.import(&delta).unwrap());
        assert_eq!(
            packet_peer.project(Domain::Notes, "note-1", 1).unwrap()["richVersion"],
            3
        );
        assert!(rep.is_v3());
        assert!(!rep.is_rich(), "V3 must not masquerade as V2");

        assert_eq!(
            rep.project(Domain::Notes, "note-1", 1).unwrap()["richVersion"],
            3
        );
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

        let v3_row = restored.project(Domain::Notes, "note-1", 2).unwrap();
        assert_eq!(v3_row["richVersion"], 3);
        assert_eq!(v3_row["richDocumentV3"]["version"], 3);
        assert!(
            v3_row.get("richBlocks").is_none(),
            "unsupported V3 nodes retain typed reads without a lossy V2 projection"
        );
        let edited = restored
            .edit(
                Domain::Notes,
                &serde_json::json!({
                    "id": "note-1",
                    "body": v3_row["body"],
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
    fn concurrent_first_v3_migrations_share_one_deterministic_tree_bootstrap() {
        use haru_model::Domain;

        let base_change = crate::Document::restore(None)
            .unwrap()
            .edit_historical_fixture(
                Domain::Notes,
                &serde_json::json!({"id":"shared","body":"Old body"}),
                7,
            )
            .unwrap();
        let left = crate::Document::restore(Some(&base_change.snapshot)).unwrap();
        let right = crate::Document::restore(Some(&base_change.snapshot)).unwrap();
        let mut legacy = left.project(Domain::Notes, "shared", 2).unwrap();
        if !legacy["richBlocks"].is_array() {
            haru_model::rich::set_runs(&mut legacy, Vec::new());
        }
        let baseline = haru_model::editor_v3::migrate_from_v2(&legacy["richBlocks"]).unwrap();
        let mut left_semantic = baseline.clone();
        let mut right_semantic = baseline;
        left_semantic.nodes[0].text_content_mut().unwrap().text = "Migrated left".into();
        right_semantic.nodes[0].text_content_mut().unwrap().text = "Migrated right".into();
        let left_row = serde_json::json!({
            "id":"shared", "revision":2,
            "body":haru_model::editor_v3::v2::projected_body(&left_semantic).unwrap(),
            "richVersion":3, "richDocumentV3":left_semantic.clone(),
        });
        let right_row = serde_json::json!({
            "id":"shared", "revision":2,
            "body":haru_model::editor_v3::v2::projected_body(&right_semantic).unwrap(),
            "richVersion":3, "richDocumentV3":right_semantic.clone(),
        });

        let left_change = left.edit(Domain::Notes, &left_row, 101).unwrap();
        let right_change = right.edit(Domain::Notes, &right_row, 202).unwrap();
        let (_, left_delta) = crate::unpack(
            Domain::Notes,
            &crate::key(&left_change.payload),
            &left_change.payload,
        )
        .unwrap();
        let (_, right_delta) = crate::unpack(
            Domain::Notes,
            &crate::key(&right_change.payload),
            &right_change.payload,
        )
        .unwrap();
        assert!(left.import(&right_delta).unwrap());
        assert!(right.import(&left_delta).unwrap());
        assert_eq!(left.read_v3().unwrap(), right.read_v3().unwrap());
        assert_eq!(
            left.project(Domain::Notes, "shared", 3).unwrap(),
            right.project(Domain::Notes, "shared", 3).unwrap()
        );
        let tree = EditorTreeReplica::from_loro_doc(left.0.clone());
        assert_eq!(tree.tree.children(TreeParentId::Root).unwrap().len(), 1);
    }

    #[test]
    fn identical_first_v3_migrations_on_two_peers_do_not_duplicate_nodes() {
        use haru_model::Domain;

        let base_change = crate::Document::restore(None)
            .unwrap()
            .edit_historical_fixture(
                Domain::Notes,
                &serde_json::json!({"id":"same","body":"Old body"}),
                17,
            )
            .unwrap();
        let left = crate::Document::restore(Some(&base_change.snapshot)).unwrap();
        let right = crate::Document::restore(Some(&base_change.snapshot)).unwrap();
        let mut target = left.project(Domain::Notes, "same", 2).unwrap();
        if !target["richBlocks"].is_array() {
            haru_model::rich::set_runs(&mut target, Vec::new());
        }
        let semantic = haru_model::editor_v3::migrate_from_v2(&target["richBlocks"]).unwrap();
        let row = serde_json::json!({
            "id":"same", "revision":2,
            "body":haru_model::editor_v3::v2::projected_body(&semantic).unwrap(),
            "richVersion":3, "richDocumentV3":semantic,
        });
        let left_change = left.edit(Domain::Notes, &row, 101).unwrap();
        let right_change = right.edit(Domain::Notes, &row, 202).unwrap();
        let (_, left_delta) = crate::unpack(
            Domain::Notes,
            &crate::key(&left_change.payload),
            &left_change.payload,
        )
        .unwrap();
        let (_, right_delta) = crate::unpack(
            Domain::Notes,
            &crate::key(&right_change.payload),
            &right_change.payload,
        )
        .unwrap();
        assert!(left.import(&right_delta).unwrap());
        assert!(right.import(&left_delta).unwrap());
        assert_eq!(left.read_v3().unwrap(), right.read_v3().unwrap());
        let tree = EditorTreeReplica::from_loro_doc(left.0.clone());
        assert_eq!(tree.tree.children(TreeParentId::Root).unwrap().len(), 1);
    }

    #[test]
    fn v3_native_layout_is_a_separate_replicated_node_attribute() {
        use haru_model::editor_v3::{DocumentV3, NativeLayout, NativeLine, Node};

        let mut paragraph = Node::paragraph("p1", "Checklist item");
        paragraph.native = Some(NativeLayout {
            lines: vec![NativeLine {
                id: "line-1".into(),
                prefix: "☐ ".into(),
                terminator: vec![],
                marks: vec![],
            }],
        });
        let doc = DocumentV3::new(vec![paragraph]);
        let replica = EditorTreeReplica::new(17);
        replica.load_v3(&doc).unwrap();

        let tid = replica.tree.children(TreeParentId::Root).unwrap()[0];
        let meta = replica.meta_of(tid);
        let native = replica.read_string(&meta, "native_json").unwrap();
        assert!(native.contains("line-1") && native.contains("☐ "));
        let kind = replica.read_string(&meta, "kind_json").unwrap();
        assert!(!kind.contains("line-1") && !kind.contains("native_json"));
        assert_eq!(replica.project_v3().unwrap(), doc);
    }

    #[test]
    fn nested_sections_roundtrip_through_loro_tree_with_independent_children() {
        use haru_model::editor_v3::{DocumentV3, Node, NodeId};

        let doc = DocumentV3::new(vec![Node::section(
            "s1",
            "t1",
            "Outer",
            vec![
                Node::paragraph("b1", "Body"),
                Node::section(
                    "s2",
                    "t2",
                    "Inner",
                    vec![Node::paragraph("b2", "Deep")],
                ),
            ],
        )]);
        let replica = EditorTreeReplica::new(21);
        replica.load_v3(&doc).unwrap();
        assert_eq!(replica.project_v3().unwrap(), doc);

        let root_tid = replica.tree.children(TreeParentId::Root).unwrap()[0];
        let kids = replica
            .tree
            .children(TreeParentId::Node(root_tid))
            .unwrap();
        assert_eq!(kids.len(), 3);
        let nested_tid = kids[2];
        let nested_kids = replica
            .tree
            .children(TreeParentId::Node(nested_tid))
            .unwrap();
        assert_eq!(nested_kids.len(), 2);
        assert_eq!(replica.text_of(nested_kids[0]).to_string(), "Inner");

        let peer = replica.fork(2);
        peer.text_of(nested_kids[1]).insert(0, "Very ").unwrap();
        peer.doc
            .commit_with(loro::CommitOptions::new().origin(EDITOR_ORIGIN));
        replica.sync_with(&peer);
        let projected = replica.project_v3().unwrap();
        let nested = projected.find_node(&NodeId::new("s2")).unwrap();
        assert_eq!(
            nested.children().unwrap()[1].text_content().unwrap().text,
            "Very Deep"
        );
        assert_eq!(projected, peer.project_v3().unwrap());
    }

    #[test]
    fn concurrent_table_cell_text_edits_converge_independently() {
        use haru_model::editor_v3::{
            DocumentV3, Node, NodeId, NodeKind, TableAlignment, TableCell, TableColumn, TableRow,
            TextContent,
        };

        let table = Node {
            native: None,
            id: NodeId::new("table-1"),
            kind: NodeKind::Table {
                columns: vec![
                    TableColumn {
                        id: NodeId::new("col-1"),
                        alignment: TableAlignment::Left,
                        width: None,
                    },
                    TableColumn {
                        id: NodeId::new("col-2"),
                        alignment: TableAlignment::Left,
                        width: None,
                    },
                ],
                header: TableRow {
                    id: NodeId::new("head-1"),
                    cells: vec![
                        TableCell {
                            id: NodeId::new("cell-1"),
                            content: TextContent::plain("left"),
                        },
                        TableCell {
                            id: NodeId::new("cell-2"),
                            content: TextContent::plain("right"),
                        },
                    ],
                },
                rows: vec![],
            },
        };
        let base = DocumentV3::new(vec![table]);
        let a = EditorTreeReplica::new(71);
        a.load_v3(&base).unwrap();
        let b = a.fork(72);
        let mut left_edit = base.clone();
        let mut right_edit = base;
        if let NodeKind::Table { header, .. } = &mut left_edit.nodes[0].kind {
            header.cells[0].content.text = "left edited".into();
        }
        if let NodeKind::Table { header, .. } = &mut right_edit.nodes[0].kind {
            header.cells[1].content.text = "right edited".into();
        }
        a.load_v3(&left_edit).unwrap();
        b.load_v3(&right_edit).unwrap();
        a.sync_with(&b);
        let projected_a = a.project_v3().unwrap();
        let projected_b = b.project_v3().unwrap();
        assert_eq!(projected_a, projected_b);
        let NodeKind::Table { header, .. } = &projected_a.nodes[0].kind else {
            panic!("table expected")
        };
        assert_eq!(header.cells[0].content.text, "left edited");
        assert_eq!(header.cells[1].content.text, "right edited");
        let meta = a.meta_of(a.tree.children(TreeParentId::Root).unwrap()[0]);
        let table_payload = a.read_string(&meta, "table_json").unwrap();
        assert!(!table_payload.contains("left edited"));
        assert!(!table_payload.contains("right edited"));
    }

    #[test]
    fn concurrent_text_and_v3_format_marks_remain_aligned() {
        use haru_model::editor_v3::{DocumentV3, InlineMark, MarkKind, Node};

        let base = DocumentV3::new(vec![Node::paragraph("p1", "hello")]);
        let a = EditorTreeReplica::new(81);
        a.load_v3(&base).unwrap();
        let b = a.fork(82);
        let mut text_edit = base.clone();
        let mut format_edit = base;
        let content = text_edit.nodes[0].text_content_mut().unwrap();
        content.text.insert(2, '!');
        content.marks.push(InlineMark {
            start: 0,
            length: 6,
            kind: MarkKind::Bold,
        });
        format_edit.nodes[0]
            .text_content_mut()
            .unwrap()
            .marks
            .push(InlineMark {
                start: 0,
                length: 5,
                kind: MarkKind::Italic,
            });
        a.load_v3(&text_edit).unwrap();
        b.load_v3(&format_edit).unwrap();
        a.sync_with(&b);
        let projected = a.project_v3().unwrap();
        let content = projected.nodes[0].text_content().unwrap();
        assert_eq!(content.text, "he!llo");
        assert_eq!(content.marks.len(), 2);
        assert!(content
            .marks
            .iter()
            .any(|mark| mark.kind == MarkKind::Bold && mark.start == 0 && mark.length == 6));
        assert!(content
            .marks
            .iter()
            .any(|mark| mark.kind == MarkKind::Italic && mark.start == 0 && mark.length == 6));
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
