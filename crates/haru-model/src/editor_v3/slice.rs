//! Structured document slices (`open_start` / `open_end`) for lossless copy/paste
//! across partial paragraphs, nested lists, containers, and attachments (V3 Section 36).
use super::node::*;
use super::selection::Selection;
use super::transaction::{EditorEngine, Step, Transaction, TransactionOrigin, TransactionResult};
use crate::Result;
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct DocumentSlice {
    pub nodes: Vec<Node>,
    pub open_start: usize,
    pub open_end: usize,
    pub attachments: Vec<String>,
    pub schema_version: u32,
}

impl DocumentSlice {
    pub fn extract(doc: &DocumentV3, selection: &Selection) -> Self {
        let mut attachments = Vec::new();
        let (nodes, open_start, open_end) = match selection {
            Selection::All => (doc.nodes.clone(), 0, 0),
            Selection::Object { id } => {
                if let Some(n) = doc.find_node(id) {
                    (vec![n.clone()], 0, 0)
                } else {
                    (Vec::new(), 0, 0)
                }
            }
            Selection::Text { anchor, head } => {
                if anchor.node_id == head.node_id {
                    let lo = anchor.offset.min(head.offset);
                    let hi = anchor.offset.max(head.offset);
                    if let Some(node) = doc.find_node(&anchor.node_id) {
                        if let Some(content) = node.text_content() {
                            let sliced = slice_text_content(content, lo, hi);
                            (
                                vec![Node {
                                    native: None,
                                    id: node.id.clone(),
                                    kind: NodeKind::Paragraph { content: sliced },
                                }],
                                1,
                                1,
                            )
                        } else {
                            (Vec::new(), 0, 0)
                        }
                    } else {
                        (Vec::new(), 0, 0)
                    }
                } else {
                    // Multi-node top-level slice with open_start = 1, open_end = 1.
                    let i_a = doc.nodes.iter().position(|n| n.id == anchor.node_id);
                    let i_h = doc.nodes.iter().position(|n| n.id == head.node_id);
                    if let (Some(a), Some(h)) = (i_a, i_h) {
                        let (lo_i, lo_off, hi_i, hi_off) = if a <= h {
                            (a, anchor.offset, h, head.offset)
                        } else {
                            (h, head.offset, a, anchor.offset)
                        };
                        let mut out = Vec::new();
                        for (idx, n) in doc.nodes[lo_i..=hi_i].iter().enumerate() {
                            if idx == 0 {
                                if let Some(c) = n.text_content() {
                                    let len = c.utf16_len();
                                    out.push(Node {
                                        native: None,
                                        id: n.id.clone(),
                                        kind: NodeKind::Paragraph {
                                            content: slice_text_content(c, lo_off, len),
                                        },
                                    });
                                    continue;
                                }
                            } else if idx == hi_i - lo_i {
                                if let Some(c) = n.text_content() {
                                    out.push(Node {
                                        native: None,
                                        id: n.id.clone(),
                                        kind: NodeKind::Paragraph {
                                            content: slice_text_content(c, 0, hi_off),
                                        },
                                    });
                                    continue;
                                }
                            }
                            out.push(n.clone());
                        }
                        (out, 1, 1)
                    } else {
                        (Vec::new(), 0, 0)
                    }
                }
            }
            _ => (Vec::new(), 0, 0),
        };
        collect_attachments(&nodes, &mut attachments);
        Self {
            nodes,
            open_start,
            open_end,
            attachments,
            schema_version: DocumentV3::VERSION,
        }
    }

    /// Pastes this slice at the engine's current selection, allocating fresh unique
    /// `NodeId`s for copied nodes and merging `open_start`/`open_end` boundaries cleanly.
    pub fn paste_into(&self, engine: &mut EditorEngine) -> Result<TransactionResult> {
        if self.nodes.is_empty() {
            return Err("Cannot paste empty slice".into());
        }
        let mut steps = Vec::new();
        let sel_before = engine.selection.clone();

        // Single open inline paragraph slice into a text caret: merge directly into target text node!
        if self.nodes.len() == 1 && self.open_start > 0 && self.open_end > 0 {
            if let (Selection::Text { anchor, head }, NodeKind::Paragraph { content }) =
                (&sel_before, &self.nodes[0].kind)
            {
                if anchor.node_id == head.node_id {
                    let lo = anchor.offset.min(head.offset);
                    let hi = anchor.offset.max(head.offset);
                    steps.push(Step::ReplaceText {
                        node_id: anchor.node_id.clone(),
                        start: lo,
                        removed_len: hi - lo,
                        text: content.text.clone(),
                    });
                    for m in &content.marks {
                        steps.push(Step::AddMark {
                            node_id: anchor.node_id.clone(),
                            mark: InlineMark {
                                start: lo + m.start,
                                length: m.length,
                                kind: pasted_mark(&m.kind, engine),
                            },
                        });
                    }
                    let target_id = anchor.node_id.0.clone();
                    let tx = Transaction {
                        base_revision: engine.revision,
                        steps,
                        selection_before: sel_before,
                        selection_after: Some(Selection::caret(
                            target_id,
                            lo + content.utf16_len(),
                        )),
                        origin: TransactionOrigin::Paste,
                        history_group: None,
                    };
                    return engine.dispatch(tx);
                }
            }
        }

        // General multi-node or closed-block paste: insert fresh-ID clones after target top-level node.
        let insert_idx = match &sel_before {
            Selection::Text { head, .. } => engine
                .doc
                .nodes
                .iter()
                .position(|n| n.id == head.node_id)
                .map(|i| i + 1)
                .unwrap_or(engine.doc.nodes.len()),
            Selection::Object { id } => engine
                .doc
                .nodes
                .iter()
                .position(|n| &n.id == id)
                .map(|i| i + 1)
                .unwrap_or(engine.doc.nodes.len()),
            _ => engine.doc.nodes.len(),
        };

        for (offset, orig) in self.nodes.iter().enumerate() {
            let cloned = rekey_node(orig, engine);
            steps.push(Step::InsertNode {
                parent_id: None,
                index: insert_idx + offset,
                node: cloned,
            });
        }
        let tx = Transaction {
            base_revision: engine.revision,
            steps,
            selection_before: sel_before,
            selection_after: None,
            origin: TransactionOrigin::Paste,
            history_group: None,
        };
        engine.dispatch(tx)
    }
}

fn pasted_mark(kind: &MarkKind, engine: &mut EditorEngine) -> MarkKind {
    match kind {
        MarkKind::Object { object, .. } => MarkKind::Object {
            id: engine.allocate_id("object").0,
            object: object.clone(),
        },
        _ => kind.clone(),
    }
}

fn rekey_node(node: &Node, engine: &mut EditorEngine) -> Node {
    let mut cloned = node.clone();
    cloned.id = engine.allocate_id("paste");
    if let Some(native) = &mut cloned.native {
        for line in &mut native.lines {
            line.id = if line.id == node.id.0 {
                cloned.id.0.clone()
            } else {
                engine.allocate_id("line").0
            };
        }
    }
    match &mut cloned.kind {
        NodeKind::Paragraph { content } | NodeKind::Heading { content, .. } => {
            for mark in &mut content.marks {
                mark.kind = pasted_mark(&mark.kind, engine);
            }
        }
        NodeKind::BulletList { items }
        | NodeKind::OrderedList { items, .. }
        | NodeKind::Checklist { items } => {
            for item in items.iter_mut() {
                *item = rekey_node(item, engine);
            }
        }
        NodeKind::ListItem { children, .. }
        | NodeKind::Blockquote { children, .. }
        | NodeKind::Callout { children, .. } => {
            for child in children.iter_mut() {
                *child = rekey_node(child, engine);
            }
        }
        NodeKind::Table {
            columns,
            header,
            rows,
        } => {
            for c in columns.iter_mut() {
                c.id = engine.allocate_id("col");
            }
            for row in std::iter::once(header).chain(rows.iter_mut()) {
                row.id = engine.allocate_id("row");
                for cell in &mut row.cells {
                    cell.id = engine.allocate_id("cell");
                }
            }
        }
        _ => {}
    }
    cloned
}

fn slice_text_content(content: &TextContent, lo: usize, hi: usize) -> TextContent {
    let mut u16_pos = 0;
    let mut b_lo = 0;
    let mut b_hi = content.text.len();
    for (byte_idx, ch) in content.text.char_indices() {
        if u16_pos == lo {
            b_lo = byte_idx;
        }
        if u16_pos == hi {
            b_hi = byte_idx;
            break;
        }
        u16_pos += ch.len_utf16();
    }
    if u16_pos <= lo {
        b_lo = content.text.len();
    }
    let text = content.text[b_lo..b_hi.max(b_lo)].to_string();
    let mut marks = Vec::new();
    for m in &content.marks {
        let m_end = m.start + m.length;
        let s = m.start.max(lo);
        let e = m_end.min(hi);
        if e > s {
            marks.push(InlineMark {
                start: s - lo,
                length: e - s,
                kind: m.kind.clone(),
            });
        }
    }
    TextContent { text, marks }
}

fn collect_attachments(nodes: &[Node], out: &mut Vec<String>) {
    for n in nodes {
        if let Some(content) = n.text_content() {
            for mark in &content.marks {
                if let MarkKind::Object {
                    object: InlineObject::Media { attachment },
                    ..
                } = &mark.kind
                {
                    if !out.contains(attachment) {
                        out.push(attachment.clone());
                    }
                }
            }
        }
        match &n.kind {
            NodeKind::Image {
                attachment: Some(a),
                ..
            }
            | NodeKind::Video { attachment: a, .. }
            | NodeKind::Audio { attachment: a, .. }
            | NodeKind::File { attachment: a, .. }
            | NodeKind::Drawing { attachment: a }
            | NodeKind::EntityEmbed {
                attachment: Some(a),
                ..
            } => {
                if !out.contains(a) {
                    out.push(a.clone());
                }
            }
            _ => {}
        }
        if let Some(kids) = n.children() {
            collect_attachments(kids, out);
        }
    }
}
