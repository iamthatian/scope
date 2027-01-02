//! V3 document schema, editing roles, presentation capabilities, validation,
//! and deterministic idempotent normalization (V3 Sections 9 & 49).
use super::node::*;
use crate::Result;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum EditingRole {
    TextFlow,
    EditableContainer,
    AtomicObject,
    InteractiveObject,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MoveUnit {
    None,
    Node,
    Subtree,
    OutlineSection,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PresentationCapabilities {
    pub contextual_controls: bool,
    pub source_editor: bool,
    pub resizable: bool,
    pub move_unit: MoveUnit,
    pub repositionable: bool,
    pub collapsible: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ReturnPolicy {
    SplitParagraph,
    SplitListItemOrLiftEmpty,
    SplitContainerOrLiftEmpty,
    /// Section title focuses or creates the first body paragraph; an empty
    /// trailing body paragraph exits exactly one section level.
    Section,
    Source { exit_after_trailing_breaks: usize },
    InsertAdjacentParagraph,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct NodeSpec {
    pub editing_role: EditingRole,
    pub return_policy: ReturnPolicy,
    pub capabilities: PresentationCapabilities,
    pub allows_inline_marks: bool,
    pub isolating: bool,
}

pub fn spec(kind: &NodeKind) -> NodeSpec {
    match kind {
        NodeKind::Paragraph { .. } => NodeSpec {
            editing_role: EditingRole::TextFlow,
            return_policy: ReturnPolicy::SplitParagraph,
            capabilities: PresentationCapabilities {
                contextual_controls: false,
                source_editor: false,
                resizable: false,
                move_unit: MoveUnit::Node,
                repositionable: true,
                collapsible: false,
            },
            allows_inline_marks: true,
            isolating: false,
        },
        NodeKind::ListItem { .. } => NodeSpec {
            editing_role: EditingRole::TextFlow,
            return_policy: ReturnPolicy::SplitListItemOrLiftEmpty,
            capabilities: PresentationCapabilities {
                contextual_controls: false,
                source_editor: false,
                resizable: false,
                move_unit: MoveUnit::Subtree,
                repositionable: true,
                collapsible: false,
            },
            allows_inline_marks: true,
            isolating: false,
        },
        NodeKind::Heading { .. } => NodeSpec {
            editing_role: EditingRole::TextFlow,
            return_policy: ReturnPolicy::SplitParagraph,
            capabilities: PresentationCapabilities {
                contextual_controls: true,
                source_editor: false,
                resizable: false,
                move_unit: MoveUnit::OutlineSection,
                repositionable: true,
                collapsible: true,
            },
            allows_inline_marks: true,
            isolating: false,
        },
        NodeKind::BulletList { .. } | NodeKind::OrderedList { .. } | NodeKind::Checklist { .. } => {
            NodeSpec {
                editing_role: EditingRole::TextFlow,
                return_policy: ReturnPolicy::SplitListItemOrLiftEmpty,
                capabilities: PresentationCapabilities {
                    contextual_controls: false,
                    source_editor: false,
                    resizable: false,
                    move_unit: MoveUnit::Subtree,
                    repositionable: true,
                    collapsible: false,
                },
                allows_inline_marks: false,
                isolating: false,
            }
        }
        NodeKind::Blockquote { .. } | NodeKind::Callout { .. } => NodeSpec {
            editing_role: EditingRole::EditableContainer,
            return_policy: ReturnPolicy::SplitContainerOrLiftEmpty,
            capabilities: PresentationCapabilities {
                contextual_controls: true,
                source_editor: false,
                resizable: false,
                move_unit: MoveUnit::Subtree,
                repositionable: true,
                collapsible: true,
            },
            allows_inline_marks: false,
            isolating: true,
        },
        NodeKind::Section { .. } => NodeSpec {
            editing_role: EditingRole::EditableContainer,
            return_policy: ReturnPolicy::Section,
            capabilities: PresentationCapabilities {
                contextual_controls: true,
                source_editor: false,
                resizable: false,
                move_unit: MoveUnit::Subtree,
                repositionable: true,
                collapsible: true,
            },
            allows_inline_marks: false,
            isolating: true,
        },
        NodeKind::CodeBlock { .. } => NodeSpec {
            editing_role: EditingRole::EditableContainer,
            return_policy: ReturnPolicy::Source {
                exit_after_trailing_breaks: 2,
            },
            capabilities: PresentationCapabilities {
                contextual_controls: true,
                source_editor: true,
                resizable: false,
                move_unit: MoveUnit::Node,
                repositionable: true,
                collapsible: true,
            },
            allows_inline_marks: false,
            isolating: true,
        },
        NodeKind::Divider => NodeSpec {
            editing_role: EditingRole::AtomicObject,
            return_policy: ReturnPolicy::InsertAdjacentParagraph,
            capabilities: PresentationCapabilities {
                contextual_controls: false,
                source_editor: false,
                resizable: false,
                move_unit: MoveUnit::Node,
                repositionable: true,
                collapsible: false,
            },
            allows_inline_marks: false,
            isolating: true,
        },
        NodeKind::Table { .. } => NodeSpec {
            editing_role: EditingRole::InteractiveObject,
            return_policy: ReturnPolicy::InsertAdjacentParagraph,
            capabilities: PresentationCapabilities {
                contextual_controls: true,
                source_editor: false,
                resizable: true,
                move_unit: MoveUnit::Node,
                repositionable: true,
                collapsible: false,
            },
            allows_inline_marks: false,
            isolating: true,
        },
        NodeKind::Image { .. } => NodeSpec {
            editing_role: EditingRole::AtomicObject,
            return_policy: ReturnPolicy::InsertAdjacentParagraph,
            capabilities: PresentationCapabilities {
                contextual_controls: true,
                source_editor: false,
                resizable: true,
                move_unit: MoveUnit::Node,
                repositionable: true,
                collapsible: false,
            },
            allows_inline_marks: false,
            isolating: true,
        },
        NodeKind::Video { .. } => NodeSpec {
            editing_role: EditingRole::InteractiveObject,
            return_policy: ReturnPolicy::InsertAdjacentParagraph,
            capabilities: PresentationCapabilities {
                contextual_controls: true,
                source_editor: false,
                resizable: true,
                move_unit: MoveUnit::Node,
                repositionable: true,
                collapsible: false,
            },
            allows_inline_marks: false,
            isolating: true,
        },
        NodeKind::Audio { .. }
        | NodeKind::File { .. }
        | NodeKind::Bookmark { .. }
        | NodeKind::EntityEmbed { .. }
        | NodeKind::Drawing { .. }
        | NodeKind::Custom { .. } => NodeSpec {
            editing_role: EditingRole::InteractiveObject,
            return_policy: ReturnPolicy::InsertAdjacentParagraph,
            capabilities: PresentationCapabilities {
                contextual_controls: true,
                source_editor: false,
                resizable: false,
                move_unit: MoveUnit::Node,
                repositionable: true,
                collapsible: false,
            },
            allows_inline_marks: false,
            isolating: true,
        },
        NodeKind::Equation { .. } => NodeSpec {
            editing_role: EditingRole::AtomicObject,
            return_policy: ReturnPolicy::Source {
                exit_after_trailing_breaks: 2,
            },
            capabilities: PresentationCapabilities {
                contextual_controls: true,
                source_editor: true,
                resizable: false,
                move_unit: MoveUnit::Node,
                repositionable: true,
                collapsible: false,
            },
            allows_inline_marks: false,
            isolating: true,
        },
        NodeKind::Diagram { .. } => NodeSpec {
            editing_role: EditingRole::InteractiveObject,
            return_policy: ReturnPolicy::Source {
                exit_after_trailing_breaks: 2,
            },
            capabilities: PresentationCapabilities {
                contextual_controls: true,
                source_editor: true,
                resizable: false,
                move_unit: MoveUnit::Node,
                repositionable: true,
                collapsible: false,
            },
            allows_inline_marks: false,
            isolating: true,
        },
    }
}

/// Returns whether `node` has meaningful content eligible for a contextual hover handle.
/// Empty and whitespace-only ordinary paragraphs return `false` while retaining full
/// semantic identity, height, and caret placement. Structured containers and objects
/// (e.g. an empty code block or table) return `true`.
pub fn has_meaningful_content(node: &Node) -> bool {
    match &node.kind {
        NodeKind::Paragraph { content } => !content.text.trim().is_empty(),
        _ => true,
    }
}

/// Evaluates whether a contextual manipulation handle should be eligible for `node`.
pub fn is_handle_eligible(node: &Node, editable: bool, conflicting_interaction: bool) -> bool {
    editable
        && !conflicting_interaction
        && spec(&node.kind).capabilities.move_unit != MoveUnit::None
        && has_meaningful_content(node)
}

/// Checks whether UTF-16 code-unit offset `offset` is a valid char boundary in `text`.
pub fn utf16_boundaries(text: &str) -> Vec<bool> {
    let mut b = vec![true];
    for c in text.chars() {
        if c.len_utf16() == 2 {
            b.push(false);
        }
        b.push(true);
    }
    b
}

pub fn validate_text_content(content: &TextContent) -> Result<()> {
    // Only marks refer to UTF-16 positions. Unmarked siblings can remain
    // untouched during structural validation of a large document.
    if content.marks.is_empty() {
        return Ok(());
    }
    let bounds = utf16_boundaries(&content.text);
    let mut object_positions = HashSet::new();
    let mut units = None;
    for mark in &content.marks {
        let end = mark
            .start
            .checked_add(mark.length)
            .ok_or("InlineMark range overflow")?;
        if mark.length == 0 || end >= bounds.len() || !bounds[mark.start] || !bounds[end] {
            return Err("Invalid inline mark UTF-16 boundary".into());
        }
        match &mark.kind {
            MarkKind::Object { id, object } => {
                let text =
                    units.get_or_insert_with(|| content.text.encode_utf16().collect::<Vec<_>>());
                if id.is_empty()
                    || mark.length != 1
                    || text[mark.start] != 0xfffc
                    || !object_positions.insert(mark.start)
                    || matches!(object, InlineObject::Media { attachment } if attachment.is_empty())
                {
                    return Err("Invalid inline object position or attachment".into());
                }
            }
            MarkKind::Native { name, .. } if !crate::rich::KINDS.contains(&name.as_str()) => {
                return Err("Unsupported native mark".into())
            }
            _ => {}
        }
    }
    Ok(())
}

/// Validates schema rules, content nesting, unique `NodeId`s, table dimensions,
/// and UTF-16 mark boundaries across the entire `DocumentV3`.
pub fn validate(doc: &DocumentV3) -> Result<()> {
    if doc.version != DocumentV3::VERSION {
        return Err("Unsupported V3 document version".into());
    }
    if doc.nodes.is_empty() {
        return Err("Document must contain at least one node".into());
    }
    // A structural splice checks the whole ID namespace on the editing path.
    // The document owns these strings for the duration of validation.
    let mut ids = HashSet::with_capacity(doc.nodes.len());
    for node in &doc.nodes {
        validate_node(node, ParentContext::Document, &mut ids, 0)?;
    }
    Ok(())
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ParentContext {
    Document,
    List,
    ListItem,
    Container,
}

fn validate_node<'a>(
    node: &'a Node,
    parent: ParentContext,
    ids: &mut HashSet<&'a str>,
    depth: usize,
) -> Result<()> {
    if depth >= 64 {
        return Err("Excessive editor document nesting".into());
    }
    if let Some(content) = node.text_content() {
        for mark in &content.marks {
            if let MarkKind::Object { id, .. } = &mark.kind {
                if !ids.insert(id.as_str()) {
                    return Err("Duplicate inline object id".into());
                }
            }
        }
    }
    if let Some(native) = &node.native {
        if native.lines.is_empty() {
            return Err("Empty native layout".into());
        }
        for line in &native.lines {
            if line.id.is_empty()
                || (line.id != node.id.0 && !ids.insert(line.id.as_str()))
                || line.prefix.contains('\n')
                || line
                    .terminator
                    .iter()
                    .any(|r| r.start != 0 || r.length != 1)
                || line
                    .marks
                    .iter()
                    .chain(&line.terminator)
                    .any(|r| !crate::rich::KINDS.contains(&r.kind.as_str()))
            {
                return Err("Invalid native line metadata".into());
            }
        }
    }
    if node.id.is_empty() || !ids.insert(node.id.as_str()) {
        return Err("Duplicate or empty NodeId".into());
    }
    match &node.kind {
        NodeKind::ListItem { children, .. } => {
            if parent != ParentContext::List {
                return Err("ListItem is only valid inside a list container".into());
            }
            if children.is_empty() {
                return Err("ListItem must contain at least one child node".into());
            }
            for child in children {
                validate_node(child, ParentContext::ListItem, ids, depth + 1)?;
            }
        }
        NodeKind::BulletList { items }
        | NodeKind::OrderedList { items, .. }
        | NodeKind::Checklist { items } => {
            if parent == ParentContext::List {
                return Err("List cannot directly contain another list without a ListItem".into());
            }
            if items.is_empty() {
                return Err("List container must contain at least one ListItem".into());
            }
            for item in items {
                if !matches!(item.kind, NodeKind::ListItem { .. }) {
                    return Err("List container children must be ListItem nodes".into());
                }
                if let NodeKind::ListItem { checked, .. } = &item.kind {
                    if checked.is_some() != matches!(node.kind, NodeKind::Checklist { .. }) {
                        return Err("Only checklist items must carry checked state".into());
                    }
                }
                validate_node(item, ParentContext::List, ids, depth + 1)?;
            }
        }
        NodeKind::Paragraph { content } => {
            if parent == ParentContext::List {
                return Err("Paragraph cannot sit directly under a List".into());
            }
            validate_text_content(content)?;
        }
        NodeKind::Heading { level, content, .. } => {
            if parent == ParentContext::List {
                return Err("Heading cannot sit directly under a List".into());
            }
            if !(1..=6).contains(level) {
                return Err("Heading level must be in 1..=6".into());
            }
            validate_text_content(content)?;
        }
        NodeKind::Blockquote { children, .. } | NodeKind::Callout { children, .. } => {
            if parent == ParentContext::List {
                return Err("Container cannot sit directly under a List".into());
            }
            if children.is_empty() {
                return Err("Container must contain at least one child node".into());
            }
            for child in children {
                validate_node(child, ParentContext::Container, ids, depth + 1)?;
            }
        }
        NodeKind::Section { children } => {
            if matches!(parent, ParentContext::List | ParentContext::ListItem) {
                return Err("Section cannot sit inside a list".into());
            }
            let Some((title, body)) = children.split_first() else {
                return Err("Section must contain a title paragraph".into());
            };
            if !matches!(title.kind, NodeKind::Paragraph { .. }) {
                return Err("Section title must be its first child paragraph".into());
            }
            validate_node(title, ParentContext::Container, ids, depth + 1)?;
            for child in body {
                validate_node(child, ParentContext::Container, ids, depth + 1)?;
            }
        }
        NodeKind::Table {
            columns,
            header,
            rows,
        } => {
            if parent == ParentContext::List {
                return Err("Table cannot sit directly under a List".into());
            }
            if columns.is_empty() {
                return Err("Table must have at least one column".into());
            }
            for col in columns {
                if col.id.is_empty() || !ids.insert(col.id.as_str()) {
                    return Err("Duplicate or empty TableColumn id".into());
                }
                if let Some(w) = col.width {
                    if !w.is_finite() || w <= 0.0 {
                        return Err("Invalid TableColumn width".into());
                    }
                }
            }
            for row in std::iter::once(header).chain(rows.iter()) {
                if row.id.is_empty() || !ids.insert(row.id.as_str()) {
                    return Err("Duplicate or empty TableRow id".into());
                }
                if row.cells.len() != columns.len() {
                    return Err("TableRow cell count mismatch".into());
                }
                for cell in &row.cells {
                    if cell.id.is_empty() || !ids.insert(cell.id.as_str()) {
                        return Err("Duplicate or empty TableCell id".into());
                    }
                    validate_text_content(&cell.content)?;
                }
            }
        }
        NodeKind::File { attachment, .. }
        | NodeKind::Video { attachment, .. }
        | NodeKind::Audio { attachment, .. }
        | NodeKind::Drawing { attachment }
            if attachment.is_empty() =>
        {
            return Err("Missing attachment identity".into())
        }
        NodeKind::CodeBlock { .. }
        | NodeKind::Divider
        | NodeKind::Image { .. }
        | NodeKind::Video { .. }
        | NodeKind::Audio { .. }
        | NodeKind::File { .. }
        | NodeKind::Equation { .. }
        | NodeKind::Diagram { .. }
        | NodeKind::Bookmark { .. }
        | NodeKind::EntityEmbed { .. }
        | NodeKind::Drawing { .. }
        | NodeKind::Custom { .. } => {
            if parent == ParentContext::List {
                return Err("Non-ListItem node cannot sit directly under a List".into());
            }
        }
    }
    Ok(())
}

/// Deterministic, idempotent normalization (V3 Sections 9.3 & 49).
///
/// Repairs empty list containers, empty callout/quote/list-item containers,
/// invalid mark ordering/coalescing, and empty documents using deterministic
/// derived IDs so replicas normalizing identical state produce identical trees.
pub fn normalize(doc: &mut DocumentV3) {
    doc.version = DocumentV3::VERSION;
    normalize_list(&mut doc.nodes);
    if doc.nodes.is_empty() {
        doc.nodes.push(Node::paragraph("doc:root:p0", ""));
    }
}

fn normalize_list(nodes: &mut Vec<Node>) {
    let mut out = Vec::with_capacity(nodes.len());
    for mut node in nodes.drain(..) {
        match &mut node.kind {
            NodeKind::Paragraph { content } => {
                normalize_text_content(content);
                out.push(node);
            }
            NodeKind::Heading { level, content, .. } => {
                *level = (*level).clamp(1, 6);
                normalize_text_content(content);
                out.push(node);
            }
            NodeKind::BulletList { items }
            | NodeKind::OrderedList { items, .. }
            | NodeKind::Checklist { items } => {
                items.retain(|i| matches!(i.kind, NodeKind::ListItem { .. }));
                for item in items.iter_mut() {
                    if let NodeKind::ListItem { children, .. } = &mut item.kind {
                        normalize_list(children);
                        if children.is_empty() {
                            children
                                .push(Node::paragraph(format!("{}:empty", item.id.as_str()), ""));
                        }
                    }
                }
                if !items.is_empty() {
                    out.push(node);
                }
            }
            NodeKind::Blockquote { children, .. } | NodeKind::Callout { children, .. } => {
                normalize_list(children);
                if children.is_empty() {
                    children.push(Node::paragraph(format!("{}:empty", node.id.as_str()), ""));
                }
                out.push(node);
            }
            NodeKind::Section { .. } => {
                if let NodeKind::Section { children } = &mut node.kind {
                    normalize_list(children);
                    ensure_section_title(children, node.id.as_str());
                }
                out.push(node);
            }
            NodeKind::Table {
                columns,
                header,
                rows,
            } => {
                if columns.is_empty() {
                    columns.push(TableColumn {
                        id: NodeId::new(format!("{}:col0", node.id.as_str())),
                        alignment: TableAlignment::None,
                        width: None,
                    });
                }
                let n = columns.len();
                for row in std::iter::once(header).chain(rows.iter_mut()) {
                    row.cells.truncate(n);
                    while row.cells.len() < n {
                        let c = row.cells.len();
                        row.cells.push(TableCell {
                            id: NodeId::new(format!("{}:c{c}", row.id.as_str())),
                            content: TextContent::plain(""),
                        });
                    }
                    for cell in &mut row.cells {
                        normalize_text_content(&mut cell.content);
                    }
                }
                out.push(node);
            }
            NodeKind::ListItem { .. } => {
                // Stray ListItem directly under a non-list parent: lift its children.
                if let NodeKind::ListItem { mut children, .. } = node.kind {
                    normalize_list(&mut children);
                    out.extend(children);
                }
            }
            _ => out.push(node),
        }
    }
    *nodes = out;
}

fn ensure_section_title(children: &mut Vec<Node>, section_id: &str) {
    if matches!(
        children.first().map(|child| &child.kind),
        Some(NodeKind::Paragraph { .. })
    ) {
        return;
    }
    let base = format!("{section_id}:title");
    let mut id = base.clone();
    let mut suffix = 2;
    while subtree_contains_id(children, &id) {
        id = format!("{base}{suffix}");
        suffix += 1;
    }
    children.insert(0, Node::paragraph(id, ""));
}

fn subtree_contains_id(nodes: &[Node], id: &str) -> bool {
    nodes.iter().any(|node| {
        node.id.as_str() == id
            || node
                .children()
                .is_some_and(|children| subtree_contains_id(children, id))
    })
}

fn normalize_text_content(content: &mut TextContent) {
    if content.marks.is_empty() {
        return;
    }
    let bounds = utf16_boundaries(&content.text);
    content.marks.retain(|m| {
        m.length > 0
            && m.start
                .checked_add(m.length)
                .is_some_and(|end| end < bounds.len() && bounds[m.start] && bounds[end])
    });
    content.marks.sort_by(|a, b| {
        a.kind
            .cmp(&b.kind)
            .then(a.start.cmp(&b.start))
            .then(a.length.cmp(&b.length))
    });
    // Coalesce adjacent or overlapping identical marks.
    let mut merged: Vec<InlineMark> = Vec::with_capacity(content.marks.len());
    for mark in content.marks.drain(..) {
        if let Some(last) = merged.last_mut() {
            if last.kind == mark.kind && mark.start <= last.start + last.length {
                let end = (last.start + last.length).max(mark.start + mark.length);
                last.length = end - last.start;
                continue;
            }
        }
        merged.push(mark);
    }
    content.marks = merged;
}
