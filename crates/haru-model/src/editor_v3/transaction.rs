//! Phase 2 Rust semantic transaction engine, ProseMirror-style `StepMap`,
//! atomic validate-before-commit execution, and unified scoped history (V3 Parts IV & XI).
use super::node::*;
use super::outline::{apply_outline_command, OutlineCommand, SectionDestination};
use super::schema::{normalize, validate};
use super::selection::{Affinity, PositionMap, PositionTransform, Selection};
use crate::Result;
use serde::{Deserialize, Serialize};

/// ProseMirror-style position map storing `[start, old_size, new_size]` triples
/// with O(1) inversion and deletion-side classification.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct StepMap {
    pub ranges: Vec<[usize; 3]>,
    pub inverted: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MapResult {
    pub pos: usize,
    pub deleted: bool,
    pub deleted_before: bool,
    pub deleted_after: bool,
    pub deleted_across: bool,
}

impl StepMap {
    pub fn empty() -> Self {
        Self::default()
    }

    pub fn single(start: usize, old_size: usize, new_size: usize) -> Self {
        if old_size == 0 && new_size == 0 {
            return Self::empty();
        }
        Self {
            ranges: vec![[start, old_size, new_size]],
            inverted: false,
        }
    }

    pub fn invert(&self) -> Self {
        Self {
            ranges: self.ranges.clone(),
            inverted: !self.inverted,
        }
    }

    pub fn map(&self, pos: usize, assoc: i8) -> usize {
        self.map_result(pos, assoc).pos
    }

    pub fn map_result(&self, pos: usize, assoc: i8) -> MapResult {
        let mut diff: isize = 0;
        let old_idx = if self.inverted { 2 } else { 1 };
        let new_idx = if self.inverted { 1 } else { 2 };
        for r in &self.ranges {
            let start = if self.inverted {
                (r[0] as isize - diff) as usize
            } else {
                r[0]
            };
            if start > pos {
                break;
            }
            let old_size = r[old_idx];
            let new_size = r[new_idx];
            let end = start + old_size;
            if pos <= end {
                let side = if old_size == 0 {
                    assoc
                } else if pos == start {
                    -1
                } else if pos == end {
                    1
                } else {
                    assoc
                };
                let mapped = (start as isize + diff + if side < 0 { 0 } else { new_size as isize })
                    .max(0) as usize;
                let deleted_before = pos == end && old_size > 0;
                let deleted_after = pos == start && old_size > 0;
                let deleted_across = pos > start && pos < end;
                let deleted = if assoc < 0 {
                    pos != start && old_size > 0
                } else {
                    pos != end && old_size > 0
                };
                return MapResult {
                    pos: mapped,
                    deleted,
                    deleted_before: deleted_before || deleted_across,
                    deleted_after: deleted_after || deleted_across,
                    deleted_across,
                };
            }
            diff += new_size as isize - old_size as isize;
        }
        MapResult {
            pos: (pos as isize + diff).max(0) as usize,
            deleted: false,
            deleted_before: false,
            deleted_after: false,
            deleted_across: false,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TransactionOrigin {
    NativeTyping,
    Command,
    Paste,
    Outline,
    EmbeddedObject,
    Undo,
    Redo,
    Remote,
    Programmatic,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "camelCase")]
pub enum TableStep {
    SetCellText {
        row: usize,
        col: usize,
        start: usize,
        removed_len: usize,
        text: String,
    },
    InsertRow {
        index: usize,
        row: TableRow,
    },
    DeleteRow {
        index: usize,
    },
    InsertColumn {
        index: usize,
        column: TableColumn,
        cells: Vec<TableCell>,
    },
    DeleteColumn {
        index: usize,
    },
    SetColumnWidth {
        index: usize,
        width: Option<f64>,
    },
    SetAlignment {
        index: usize,
        alignment: TableAlignment,
    },
}

/// Stable semantic anchor for structural node moves, avoiding brittle raw offsets.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "anchor", rename_all = "camelCase")]
pub enum MoveAnchor {
    Before { target_id: NodeId },
    After { target_id: NodeId },
    StartOf { parent_id: Option<NodeId> },
    EndOf { parent_id: Option<NodeId> },
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "step", rename_all = "camelCase")]
pub enum Step {
    ReplaceText {
        node_id: NodeId,
        /// UTF-16 offset within the node's text/source.
        start: usize,
        removed_len: usize,
        text: String,
    },
    AddMark {
        node_id: NodeId,
        mark: InlineMark,
    },
    RemoveMark {
        node_id: NodeId,
        start: usize,
        length: usize,
        kind: MarkKind,
    },
    InsertNode {
        parent_id: Option<NodeId>,
        index: usize,
        node: Node,
    },
    DeleteNode {
        node_id: NodeId,
    },
    MoveNode {
        node_id: NodeId,
        target_parent: Option<NodeId>,
        target_index: usize,
    },
    MoveNodeAnchored {
        node_id: NodeId,
        anchor: MoveAnchor,
    },
    SetNodeKind {
        node_id: NodeId,
        kind: NodeKind,
    },
    SplitNode {
        node_id: NodeId,
        offset: usize,
        new_node_id: NodeId,
    },
    JoinNodes {
        surviving_id: NodeId,
        removed_id: NodeId,
    },
    TableEdit {
        table_id: NodeId,
        op: TableStep,
    },
    Outline(OutlineStep),
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "outlineOp", rename_all = "camelCase")]
pub enum OutlineStep {
    MoveUp {
        heading_id: NodeId,
    },
    MoveDown {
        heading_id: NodeId,
    },
    Promote {
        heading_id: NodeId,
    },
    Demote {
        heading_id: NodeId,
    },
    Relocate {
        heading_id: NodeId,
        destination: SectionDestination,
    },
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Transaction {
    pub base_revision: u64,
    pub steps: Vec<Step>,
    pub selection_before: Selection,
    pub selection_after: Option<Selection>,
    pub origin: TransactionOrigin,
    pub history_group: Option<String>,
}

#[derive(Clone, Debug)]
pub struct TransactionResult {
    pub revision: u64,
    pub selection: Selection,
    pub position_map: PositionMap,
    pub changed_nodes: Vec<NodeId>,
    pub removed_nodes: Vec<NodeId>,
}

/// Minimal incremental slice diff over top-level document nodes so history stores
/// only the changed span `[start..start+old_nodes.len()] <-> new_nodes` instead of
/// cloning the entire document on every transaction.
#[derive(Clone, Debug)]
struct DocumentDelta {
    start: usize,
    old_nodes: Vec<Node>,
    new_nodes: Vec<Node>,
}

impl DocumentDelta {
    fn compute(before: &DocumentV3, after: &DocumentV3) -> Self {
        let b = &before.nodes;
        let a = &after.nodes;
        let mut prefix = 0;
        let min_len = b.len().min(a.len());
        while prefix < min_len && b[prefix] == a[prefix] {
            prefix += 1;
        }
        let mut suffix = 0;
        while suffix < (min_len - prefix) && b[b.len() - 1 - suffix] == a[a.len() - 1 - suffix] {
            suffix += 1;
        }
        Self {
            start: prefix,
            old_nodes: b[prefix..b.len() - suffix].to_vec(),
            new_nodes: a[prefix..a.len() - suffix].to_vec(),
        }
    }

    fn apply_forward(&self, doc: &mut DocumentV3) -> Vec<NodeId> {
        let end = (self.start + self.old_nodes.len()).min(doc.nodes.len());
        doc.nodes.splice(self.start..end, self.new_nodes.clone());
        self.new_nodes.iter().map(|n| n.id.clone()).collect()
    }

    fn apply_inverse(&self, doc: &mut DocumentV3) -> Vec<NodeId> {
        let end = (self.start + self.new_nodes.len()).min(doc.nodes.len());
        doc.nodes.splice(self.start..end, self.old_nodes.clone());
        self.old_nodes.iter().map(|n| n.id.clone()).collect()
    }
}

#[derive(Clone, Debug)]
struct HistoryEntry {
    delta: DocumentDelta,
    selection_before: Selection,
    selection_after: Selection,
    group: Option<String>,
}

/// Authoritative in-memory V3 semantic editor session (V3 Sections 11 & 51).
#[derive(Clone, Debug)]
pub struct EditorEngine {
    pub doc: DocumentV3,
    pub revision: u64,
    pub selection: Selection,
    next_id_seq: u64,
    undo_stack: Vec<HistoryEntry>,
    redo_stack: Vec<HistoryEntry>,
}

impl EditorEngine {
    pub fn new(mut doc: DocumentV3) -> Result<Self> {
        normalize(&mut doc);
        validate(&doc)?;
        let first_id = doc.nodes[0].id.clone();
        Ok(Self {
            doc,
            revision: 0,
            selection: Selection::caret(first_id.0, 0),
            next_id_seq: 1,
            undo_stack: Vec::new(),
            redo_stack: Vec::new(),
        })
    }

    pub fn allocate_id(&mut self, prefix: &str) -> NodeId {
        let id = format!("{prefix}-{}", self.next_id_seq);
        self.next_id_seq += 1;
        NodeId::new(id)
    }

    pub fn can_undo(&self) -> bool {
        !self.undo_stack.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo_stack.is_empty()
    }

    /// Validates and commits `tx` atomically. If any step or post-normalization
    /// schema check fails, `self.doc`, `self.revision`, and `self.selection`
    /// remain completely untouched!
    pub fn dispatch(&mut self, tx: Transaction) -> Result<TransactionResult> {
        if tx.base_revision != self.revision {
            return Err("Stale transaction base_revision".into());
        }
        let mut candidate = self.doc.clone();
        let mut pos_map = PositionMap::default();
        let mut changed = Vec::new();
        let mut removed = Vec::new();

        for step in &tx.steps {
            apply_step(
                &mut candidate,
                step,
                &mut pos_map,
                &mut changed,
                &mut removed,
            )?;
        }

        normalize(&mut candidate);
        validate(&candidate)?;

        let next_sel = match tx.selection_after {
            Some(sel) => sel,
            None => map_selection(&tx.selection_before, &pos_map, &candidate),
        };
        let resolved_sel = if next_sel.validate(&candidate).is_ok() {
            next_sel
        } else {
            Selection::caret(candidate.nodes[0].id.0.clone(), 0)
        };

        let record_history = !matches!(
            tx.origin,
            TransactionOrigin::Undo | TransactionOrigin::Redo | TransactionOrigin::Remote
        );
        if record_history {
            let delta = DocumentDelta::compute(&self.doc, &candidate);
            let entry = HistoryEntry {
                delta,
                selection_before: tx.selection_before.clone(),
                selection_after: resolved_sel.clone(),
                group: tx.history_group.clone(),
            };
            // Coalesce consecutive NativeTyping entries sharing the same history_group
            // when editing the same node slice.
            if let (Some(g), Some(last)) = (&entry.group, self.undo_stack.last_mut()) {
                let same_node = last.delta.new_nodes.len() == 1
                    && entry.delta.old_nodes.len() == 1
                    && entry.delta.new_nodes.len() == 1
                    && last.delta.new_nodes[0].id == entry.delta.old_nodes[0].id;
                if last.group.as_ref() == Some(g)
                    && tx.origin == TransactionOrigin::NativeTyping
                    && last.delta.start == entry.delta.start
                    && same_node
                {
                    last.delta.new_nodes = entry.delta.new_nodes;
                    last.selection_after = entry.selection_after;
                } else {
                    self.undo_stack.push(entry);
                }
            } else {
                self.undo_stack.push(entry);
            }
            self.redo_stack.clear();
        }

        self.doc = candidate;
        self.revision += 1;
        self.selection = resolved_sel.clone();

        Ok(TransactionResult {
            revision: self.revision,
            selection: resolved_sel,
            position_map: pos_map,
            changed_nodes: changed,
            removed_nodes: removed,
        })
    }

    pub fn undo(&mut self) -> Option<TransactionResult> {
        let entry = self.undo_stack.pop()?;
        let changed = entry.delta.apply_inverse(&mut self.doc);
        self.revision += 1;
        self.selection = entry.selection_before.clone();
        self.redo_stack.push(entry);
        Some(TransactionResult {
            revision: self.revision,
            selection: self.selection.clone(),
            position_map: PositionMap::default(),
            changed_nodes: changed,
            removed_nodes: Vec::new(),
        })
    }

    pub fn redo(&mut self) -> Option<TransactionResult> {
        let entry = self.redo_stack.pop()?;
        let changed = entry.delta.apply_forward(&mut self.doc);
        self.revision += 1;
        self.selection = entry.selection_after.clone();
        self.undo_stack.push(entry);
        Some(TransactionResult {
            revision: self.revision,
            selection: self.selection.clone(),
            position_map: PositionMap::default(),
            changed_nodes: changed,
            removed_nodes: Vec::new(),
        })
    }
}

fn map_selection(sel: &Selection, map: &PositionMap, doc: &DocumentV3) -> Selection {
    match sel {
        Selection::Text { anchor, head } => {
            let a = map.map_point(anchor.clone());
            let h = map.map_point(head.clone());
            let s = Selection::Text { anchor: a, head: h };
            if s.validate(doc).is_ok() {
                s
            } else {
                Selection::caret(doc.nodes[0].id.0.clone(), 0)
            }
        }
        other => other.clone(),
    }
}

fn utf16_to_byte(s: &str, u16_offset: usize) -> Result<usize> {
    let mut u16_pos = 0;
    for (byte_idx, ch) in s.char_indices() {
        if u16_pos == u16_offset {
            return Ok(byte_idx);
        }
        u16_pos += ch.len_utf16();
        if u16_pos > u16_offset {
            return Err("UTF-16 offset falls inside a surrogate pair".into());
        }
    }
    if u16_pos == u16_offset {
        Ok(s.len())
    } else {
        Err("UTF-16 offset out of bounds".into())
    }
}

fn replace_text_content(
    content: &mut TextContent,
    start: usize,
    removed_len: usize,
    replacement: &str,
) -> Result<usize> {
    let byte_start = utf16_to_byte(&content.text, start)?;
    let byte_end = utf16_to_byte(&content.text, start + removed_len)?;
    let inserted_len = replacement.encode_utf16().count();
    content
        .text
        .replace_range(byte_start..byte_end, replacement);

    // Adjust inline marks through the UTF-16 replacement via StepMap.
    let sm = StepMap::single(start, removed_len, inserted_len);
    let mut next_marks = Vec::with_capacity(content.marks.len());
    for mut m in content.marks.drain(..) {
        let new_start = sm.map(m.start, 1);
        let new_end = sm.map(m.start + m.length, -1);
        if new_end > new_start {
            m.start = new_start;
            m.length = new_end - new_start;
            next_marks.push(m);
        }
    }
    content.marks = next_marks;
    Ok(inserted_len)
}

fn find_node_mut<'a>(nodes: &'a mut [Node], id: &NodeId) -> Option<&'a mut Node> {
    for n in nodes.iter_mut() {
        if &n.id == id {
            return Some(n);
        }
        if let Some(kids) = n.children_mut() {
            if let Some(found) = find_node_mut(kids, id) {
                return Some(found);
            }
        }
    }
    None
}

fn remove_node_recursive(nodes: &mut Vec<Node>, id: &NodeId) -> Option<Node> {
    if let Some(pos) = nodes.iter().position(|n| &n.id == id) {
        return Some(nodes.remove(pos));
    }
    for n in nodes.iter_mut() {
        if let Some(kids) = n.children_mut() {
            if let Some(found) = remove_node_recursive(kids, id) {
                return Some(found);
            }
        }
    }
    None
}

fn apply_step(
    doc: &mut DocumentV3,
    step: &Step,
    pos_map: &mut PositionMap,
    changed: &mut Vec<NodeId>,
    removed: &mut Vec<NodeId>,
) -> Result<()> {
    match step {
        Step::ReplaceText {
            node_id,
            start,
            removed_len,
            text,
        } => {
            let node = find_node_mut(&mut doc.nodes, node_id)
                .ok_or("ReplaceText target node not found")?;
            let inserted_len = match &mut node.kind {
                NodeKind::Paragraph { content } | NodeKind::Heading { content, .. } => {
                    replace_text_content(content, *start, *removed_len, text)?
                }
                NodeKind::CodeBlock { source, .. }
                | NodeKind::Equation { source, .. }
                | NodeKind::Diagram { source, .. } => {
                    let bs = utf16_to_byte(source, *start)?;
                    let be = utf16_to_byte(source, *start + *removed_len)?;
                    source.replace_range(bs..be, text);
                    text.encode_utf16().count()
                }
                _ => return Err("ReplaceText target is not an editable text/source node".into()),
            };
            pos_map.push(PositionTransform::ReplaceText {
                node_id: node_id.clone(),
                start: *start,
                removed_len: *removed_len,
                inserted_len,
            });
            changed.push(node_id.clone());
        }
        Step::AddMark { node_id, mark } => {
            let node =
                find_node_mut(&mut doc.nodes, node_id).ok_or("AddMark target node not found")?;
            let content = node
                .text_content_mut()
                .ok_or("AddMark target does not allow inline marks")?;
            content.marks.push(mark.clone());
            changed.push(node_id.clone());
        }
        Step::RemoveMark {
            node_id,
            start,
            length,
            kind,
        } => {
            let node =
                find_node_mut(&mut doc.nodes, node_id).ok_or("RemoveMark target node not found")?;
            let content = node
                .text_content_mut()
                .ok_or("RemoveMark target does not allow inline marks")?;
            let rm_end = start + length;
            let mut updated = Vec::with_capacity(content.marks.len());
            for m in content.marks.drain(..) {
                if &m.kind != kind {
                    updated.push(m);
                    continue;
                }
                let m_end = m.start + m.length;
                if m_end <= *start || m.start >= rm_end {
                    updated.push(m);
                } else {
                    if m.start < *start {
                        updated.push(InlineMark {
                            start: m.start,
                            length: start - m.start,
                            kind: m.kind.clone(),
                        });
                    }
                    if m_end > rm_end {
                        updated.push(InlineMark {
                            start: rm_end,
                            length: m_end - rm_end,
                            kind: m.kind.clone(),
                        });
                    }
                }
            }
            content.marks = updated;
            changed.push(node_id.clone());
        }
        Step::InsertNode {
            parent_id,
            index,
            node,
        } => {
            let target_vec = match parent_id {
                None => &mut doc.nodes,
                Some(pid) => find_node_mut(&mut doc.nodes, pid)
                    .and_then(|n| n.children_mut())
                    .ok_or("InsertNode parent container not found")?,
            };
            if *index > target_vec.len() {
                return Err("InsertNode index out of bounds".into());
            }
            target_vec.insert(*index, node.clone());
            changed.push(node.id.clone());
        }
        Step::DeleteNode { node_id } => {
            remove_node_recursive(&mut doc.nodes, node_id).ok_or("DeleteNode target not found")?;
            removed.push(node_id.clone());
        }
        Step::MoveNode {
            node_id,
            target_parent,
            target_index,
        } => {
            // Reject moving a container into itself or its own descendant.
            if let Some(tp) = target_parent {
                if tp == node_id {
                    return Err("Cannot move node into itself".into());
                }
                if let Some(src) = doc.find_node(node_id) {
                    if DocumentV3::new(vec![src.clone()]).find_node(tp).is_some() {
                        return Err("Cannot move container into its own descendant".into());
                    }
                }
            }
            let moved = remove_node_recursive(&mut doc.nodes, node_id)
                .ok_or("MoveNode source not found")?;
            let dest_vec = match target_parent {
                None => &mut doc.nodes,
                Some(pid) => find_node_mut(&mut doc.nodes, pid)
                    .and_then(|n| n.children_mut())
                    .ok_or("MoveNode target container not found")?,
            };
            let idx = (*target_index).min(dest_vec.len());
            dest_vec.insert(idx, moved);
            changed.push(node_id.clone());
        }
        Step::MoveNodeAnchored { node_id, anchor } => {
            // Resolve stable semantic anchor to (target_parent, target_index) BEFORE mutating,
            // rejecting self/descendant cycles.
            let (target_parent, anchor_target) = match anchor {
                MoveAnchor::Before { target_id } => {
                    if target_id == node_id {
                        return Err("Cannot move node relative to itself".into());
                    }
                    if let Some(src) = doc.find_node(node_id) {
                        if DocumentV3::new(vec![src.clone()])
                            .find_node(target_id)
                            .is_some()
                        {
                            return Err(
                                "Cannot move container relative to its own descendant".into()
                            );
                        }
                    }
                    let (parent, _) = find_parent_and_index(&doc.nodes, target_id)
                        .ok_or("MoveNodeAnchored target not found")?;
                    (parent, Some((target_id.clone(), false)))
                }
                MoveAnchor::After { target_id } => {
                    if target_id == node_id {
                        return Err("Cannot move node relative to itself".into());
                    }
                    if let Some(src) = doc.find_node(node_id) {
                        if DocumentV3::new(vec![src.clone()])
                            .find_node(target_id)
                            .is_some()
                        {
                            return Err(
                                "Cannot move container relative to its own descendant".into()
                            );
                        }
                    }
                    let (parent, _) = find_parent_and_index(&doc.nodes, target_id)
                        .ok_or("MoveNodeAnchored target not found")?;
                    (parent, Some((target_id.clone(), true)))
                }
                MoveAnchor::StartOf { parent_id } => {
                    if let Some(pid) = parent_id {
                        if pid == node_id {
                            return Err("Cannot move node into itself".into());
                        }
                        if let Some(src) = doc.find_node(node_id) {
                            if DocumentV3::new(vec![src.clone()]).find_node(pid).is_some() {
                                return Err("Cannot move container into its own descendant".into());
                            }
                        }
                    }
                    (parent_id.clone(), None)
                }
                MoveAnchor::EndOf { parent_id } => {
                    if let Some(pid) = parent_id {
                        if pid == node_id {
                            return Err("Cannot move node into itself".into());
                        }
                        if let Some(src) = doc.find_node(node_id) {
                            if DocumentV3::new(vec![src.clone()]).find_node(pid).is_some() {
                                return Err("Cannot move container into its own descendant".into());
                            }
                        }
                    }
                    (parent_id.clone(), None)
                }
            };
            let moved = remove_node_recursive(&mut doc.nodes, node_id)
                .ok_or("MoveNodeAnchored source not found")?;
            let dest_vec = match &target_parent {
                None => &mut doc.nodes,
                Some(pid) => find_node_mut(&mut doc.nodes, pid)
                    .and_then(|n| n.children_mut())
                    .ok_or("MoveNodeAnchored target container not found")?,
            };
            let insert_idx = match (&anchor, anchor_target) {
                (_, Some((tid, after))) => {
                    let pos = dest_vec
                        .iter()
                        .position(|n| n.id == tid)
                        .ok_or("MoveNodeAnchored target vanished")?;
                    if after {
                        pos + 1
                    } else {
                        pos
                    }
                }
                (MoveAnchor::StartOf { .. }, None) => 0,
                (MoveAnchor::EndOf { .. }, None) => dest_vec.len(),
                _ => dest_vec.len(),
            };
            dest_vec.insert(insert_idx.min(dest_vec.len()), moved);
            changed.push(node_id.clone());
        }
        Step::SetNodeKind { node_id, kind } => {
            let node =
                find_node_mut(&mut doc.nodes, node_id).ok_or("SetNodeKind target not found")?;
            node.kind = kind.clone();
            changed.push(node_id.clone());
        }
        Step::SplitNode {
            node_id,
            offset,
            new_node_id,
        } => {
            // Locate parent vec & index of `node_id`.
            fn split_in(
                nodes: &mut Vec<Node>,
                node_id: &NodeId,
                offset: usize,
                new_node_id: &NodeId,
            ) -> Result<bool> {
                if let Some(idx) = nodes.iter().position(|n| &n.id == node_id) {
                    let content = nodes[idx]
                        .text_content_mut()
                        .ok_or("SplitNode target is not a text node")?;
                    let byte_off = utf16_to_byte(&content.text, offset)?;
                    let right_text = content.text.split_off(byte_off);
                    let mut left_marks = Vec::new();
                    let mut right_marks = Vec::new();
                    for m in content.marks.drain(..) {
                        let m_end = m.start + m.length;
                        if m_end <= offset {
                            left_marks.push(m);
                        } else if m.start >= offset {
                            right_marks.push(InlineMark {
                                start: m.start - offset,
                                length: m.length,
                                kind: m.kind,
                            });
                        } else {
                            left_marks.push(InlineMark {
                                start: m.start,
                                length: offset - m.start,
                                kind: m.kind.clone(),
                            });
                            right_marks.push(InlineMark {
                                start: 0,
                                length: m_end - offset,
                                kind: m.kind,
                            });
                        }
                    }
                    content.marks = left_marks;
                    let new_node = Node {
                        id: new_node_id.clone(),
                        kind: NodeKind::Paragraph {
                            content: TextContent {
                                text: right_text,
                                marks: right_marks,
                            },
                        },
                    };
                    nodes.insert(idx + 1, new_node);
                    return Ok(true);
                }
                for n in nodes.iter_mut() {
                    if let Some(kids) = n.children_mut() {
                        if split_in(kids, node_id, offset, new_node_id)? {
                            return Ok(true);
                        }
                    }
                }
                Ok(false)
            }
            if !split_in(&mut doc.nodes, node_id, *offset, new_node_id)? {
                return Err("SplitNode target not found".into());
            }
            pos_map.push(PositionTransform::SplitNode {
                original_id: node_id.clone(),
                new_id: new_node_id.clone(),
                split_offset: *offset,
            });
            changed.push(node_id.clone());
            changed.push(new_node_id.clone());
        }
        Step::JoinNodes {
            surviving_id,
            removed_id,
        } => {
            let removed_node = remove_node_recursive(&mut doc.nodes, removed_id)
                .ok_or("JoinNodes removed node not found")?;
            let right_content = removed_node
                .text_content()
                .ok_or("JoinNodes removed node is not a text node")?
                .clone();
            let surviving = find_node_mut(&mut doc.nodes, surviving_id)
                .ok_or("JoinNodes surviving node not found")?;
            let left = surviving
                .text_content_mut()
                .ok_or("JoinNodes surviving node is not a text node")?;
            let join_offset = left.utf16_len();
            left.text.push_str(&right_content.text);
            for mut m in right_content.marks {
                m.start += join_offset;
                left.marks.push(m);
            }
            pos_map.push(PositionTransform::JoinNodes {
                surviving_id: surviving_id.clone(),
                removed_id: removed_id.clone(),
                join_offset,
            });
            changed.push(surviving_id.clone());
            removed.push(removed_id.clone());
        }
        Step::TableEdit { table_id, op } => {
            let node =
                find_node_mut(&mut doc.nodes, table_id).ok_or("TableEdit target not found")?;
            let NodeKind::Table {
                columns,
                header,
                rows,
            } = &mut node.kind
            else {
                return Err("TableEdit target is not a Table".into());
            };
            match op {
                TableStep::SetCellText {
                    row,
                    col,
                    start,
                    removed_len,
                    text,
                } => {
                    let target_row = if *row == 0 {
                        header
                    } else {
                        rows.get_mut(row - 1).ok_or("Table row out of bounds")?
                    };
                    let cell = target_row
                        .cells
                        .get_mut(*col)
                        .ok_or("Table column out of bounds")?;
                    replace_text_content(&mut cell.content, *start, *removed_len, text)?;
                }
                TableStep::InsertRow { index, row } => {
                    if *index > rows.len() {
                        return Err("InsertRow index out of bounds".into());
                    }
                    rows.insert(*index, row.clone());
                }
                TableStep::DeleteRow { index } => {
                    if *index >= rows.len() {
                        return Err("DeleteRow index out of bounds".into());
                    }
                    rows.remove(*index);
                }
                TableStep::InsertColumn {
                    index,
                    column,
                    cells,
                } => {
                    if *index > columns.len() || cells.len() != rows.len() + 1 {
                        return Err("InsertColumn index or cell count mismatch".into());
                    }
                    columns.insert(*index, column.clone());
                    header.cells.insert(*index, cells[0].clone());
                    for (r_idx, row) in rows.iter_mut().enumerate() {
                        row.cells.insert(*index, cells[r_idx + 1].clone());
                    }
                }
                TableStep::DeleteColumn { index } => {
                    if columns.len() <= 1 || *index >= columns.len() {
                        return Err("Cannot delete last or out-of-bounds table column".into());
                    }
                    columns.remove(*index);
                    header.cells.remove(*index);
                    for row in rows.iter_mut() {
                        row.cells.remove(*index);
                    }
                }
                TableStep::SetColumnWidth { index, width } => {
                    let col = columns.get_mut(*index).ok_or("Column out of bounds")?;
                    col.width = *width;
                }
                TableStep::SetAlignment { index, alignment } => {
                    let col = columns.get_mut(*index).ok_or("Column out of bounds")?;
                    col.alignment = *alignment;
                }
            }
            changed.push(table_id.clone());
        }
        Step::Outline(op) => {
            let before_order: Vec<(NodeId, usize)> = doc
                .nodes
                .iter()
                .enumerate()
                .map(|(idx, n)| (n.id.clone(), idx))
                .collect();
            let cmd = match op {
                OutlineStep::MoveUp { heading_id } => OutlineCommand::MoveUp(heading_id.clone()),
                OutlineStep::MoveDown { heading_id } => {
                    OutlineCommand::MoveDown(heading_id.clone())
                }
                OutlineStep::Promote { heading_id } => OutlineCommand::Promote(heading_id.clone()),
                OutlineStep::Demote { heading_id } => OutlineCommand::Demote(heading_id.clone()),
                OutlineStep::Relocate {
                    heading_id,
                    destination,
                } => OutlineCommand::Relocate {
                    section: heading_id.clone(),
                    destination: destination.clone(),
                },
            };
            apply_outline_command(doc, cmd)?;
            // Record every node whose position changed so history/view layers can
            // invalidate semantic projection ranges without a full-document diff.
            for (id, old_idx) in before_order {
                let new_idx = doc.nodes.iter().position(|n| n.id == id);
                if new_idx != Some(old_idx) {
                    changed.push(id);
                }
            }
        }
    }
    Ok(())
}

fn find_parent_and_index(nodes: &[Node], target: &NodeId) -> Option<(Option<NodeId>, usize)> {
    for (idx, n) in nodes.iter().enumerate() {
        if &n.id == target {
            return Some((None, idx));
        }
        if let Some(kids) = n.children() {
            if let Some(found) = find_parent_and_index_in(kids, &n.id, target) {
                return Some(found);
            }
        }
    }
    None
}

fn find_parent_and_index_in(
    nodes: &[Node],
    parent_id: &NodeId,
    target: &NodeId,
) -> Option<(Option<NodeId>, usize)> {
    for (idx, n) in nodes.iter().enumerate() {
        if &n.id == target {
            return Some((Some(parent_id.clone()), idx));
        }
        if let Some(kids) = n.children() {
            if let Some(found) = find_parent_and_index_in(kids, &n.id, target) {
                return Some(found);
            }
        }
    }
    None
}

/// Ensures Affinity is used and kept in scope for callers constructing TextPoints.
pub fn default_affinity() -> Affinity {
    Affinity::Downstream
}
