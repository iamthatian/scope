//! High-level V3 editor commands with `can_execute`, `active`, and `mixed`
//! state queries (V3 Section 12).
use super::node::*;
use super::outline::OutlineIndex;
use super::schema::{spec, ReturnPolicy};
use super::selection::Selection;
use super::transaction::{
    EditorEngine, OutlineStep, Step, Transaction, TransactionOrigin, TransactionResult,
};
use crate::Result;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum EditorCommand {
    ToggleMark(MarkKind),
    SetHeading(u8),
    SetParagraph,
    InsertParagraph,
    InsertLineBreak,
    DeleteBackward,
    ExitBlock,
    LiftEmptyBlock,
    ReenterPreviousBlock,
    InsertCallout(CalloutVariant),
    InsertCodeBlock(String),
    InsertDivider,
    InsertEquation(String),
    InsertDiagram { language: String, source: String },
    OutlineMoveUp(NodeId),
    OutlineMoveDown(NodeId),
    OutlinePromote(NodeId),
    OutlineDemote(NodeId),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CommandState {
    pub can_execute: bool,
    pub active: bool,
    pub mixed: bool,
}

pub fn query_command(engine: &EditorEngine, cmd: &EditorCommand) -> CommandState {
    match cmd {
        EditorCommand::ToggleMark(kind) => {
            if let Selection::Text { anchor, head } = &engine.selection {
                if anchor.node_id == head.node_id {
                    if let Some(node) = engine.doc.find_node(&anchor.node_id) {
                        if !spec(&node.kind).allows_inline_marks {
                            return CommandState {
                                can_execute: false,
                                active: false,
                                mixed: false,
                            };
                        }
                        if let Some(content) = node.text_content() {
                            let lo = anchor.offset.min(head.offset);
                            let hi = anchor.offset.max(head.offset);
                            if hi == lo {
                                let active = content.marks.iter().any(|m| {
                                    &m.kind == kind && m.start <= lo && lo <= m.start + m.length
                                });
                                return CommandState {
                                    can_execute: true,
                                    active,
                                    mixed: false,
                                };
                            }
                            let covered: usize = content
                                .marks
                                .iter()
                                .filter(|m| &m.kind == kind)
                                .map(|m| {
                                    let s = m.start.max(lo);
                                    let e = (m.start + m.length).min(hi);
                                    e.saturating_sub(s)
                                })
                                .sum();
                            let span = hi - lo;
                            return CommandState {
                                can_execute: true,
                                active: covered == span,
                                mixed: covered > 0 && covered < span,
                            };
                        }
                    }
                }
            }
            CommandState {
                can_execute: false,
                active: false,
                mixed: false,
            }
        }
        EditorCommand::SetHeading(lvl) => {
            let can = (1..=6).contains(lvl);
            if let Selection::Text { head, .. } = &engine.selection {
                if let Some(node) = engine.doc.find_node(&head.node_id) {
                    let active =
                        matches!(node.kind, NodeKind::Heading { level, .. } if level == *lvl);
                    return CommandState {
                        can_execute: can && node.text_content().is_some(),
                        active,
                        mixed: false,
                    };
                }
            }
            CommandState {
                can_execute: false,
                active: false,
                mixed: false,
            }
        }
        EditorCommand::SetParagraph => {
            if let Selection::Text { head, .. } = &engine.selection {
                if let Some(node) = engine.doc.find_node(&head.node_id) {
                    let active = matches!(node.kind, NodeKind::Paragraph { .. });
                    return CommandState {
                        can_execute: node.text_content().is_some(),
                        active,
                        mixed: false,
                    };
                }
            }
            CommandState {
                can_execute: false,
                active: false,
                mixed: false,
            }
        }
        EditorCommand::OutlineMoveUp(id) => {
            let idx = OutlineIndex::derive(&engine.doc);
            CommandState {
                can_execute: idx.prev_sibling(id).is_some(),
                active: false,
                mixed: false,
            }
        }
        EditorCommand::OutlineMoveDown(id) => {
            let idx = OutlineIndex::derive(&engine.doc);
            CommandState {
                can_execute: idx.next_sibling(id).is_some(),
                active: false,
                mixed: false,
            }
        }
        EditorCommand::OutlinePromote(id) => {
            let idx = OutlineIndex::derive(&engine.doc);
            let can = idx.section(id).is_some_and(|s| s.level > 1);
            CommandState {
                can_execute: can,
                active: false,
                mixed: false,
            }
        }
        EditorCommand::OutlineDemote(id) => {
            let idx = OutlineIndex::derive(&engine.doc);
            let can =
                idx.prev_sibling(id).is_some() && idx.section(id).is_some_and(|s| s.level < 6);
            CommandState {
                can_execute: can,
                active: false,
                mixed: false,
            }
        }
        EditorCommand::InsertParagraph | EditorCommand::InsertLineBreak => {
            let can = match &engine.selection {
                Selection::Text { head, .. } => engine.doc.find_node(&head.node_id).is_some(),
                Selection::Object { id } => engine.doc.find_node(id).is_some(),
                _ => false,
            };
            CommandState {
                can_execute: can,
                active: false,
                mixed: false,
            }
        }
        EditorCommand::DeleteBackward => {
            let can = match &engine.selection {
                Selection::Text { head, .. } => engine.doc.find_node(&head.node_id).is_some(),
                Selection::Object { id } => engine.doc.find_node(id).is_some(),
                _ => false,
            };
            CommandState {
                can_execute: can,
                active: false,
                mixed: false,
            }
        }
        EditorCommand::ExitBlock => {
            let can = match &engine.selection {
                Selection::Text { head, .. } => {
                    find_exiting_ancestor(&engine.doc, &head.node_id).is_some()
                }
                _ => false,
            };
            CommandState {
                can_execute: can,
                active: false,
                mixed: false,
            }
        }
        EditorCommand::LiftEmptyBlock => {
            let can = match &engine.selection {
                Selection::Text { anchor, head } if anchor == head && head.offset == 0 => {
                    can_lift_empty(&engine.doc, &head.node_id)
                }
                _ => false,
            };
            CommandState {
                can_execute: can,
                active: false,
                mixed: false,
            }
        }
        EditorCommand::ReenterPreviousBlock => {
            let can = match &engine.selection {
                Selection::Text { anchor, head } if anchor == head && head.offset == 0 => {
                    find_reenter_target(&engine.doc, &head.node_id).is_some()
                }
                _ => false,
            };
            CommandState {
                can_execute: can,
                active: false,
                mixed: false,
            }
        }
        _ => CommandState {
            can_execute: true,
            active: false,
            mixed: false,
        },
    }
}

pub fn execute_command(engine: &mut EditorEngine, cmd: EditorCommand) -> Result<TransactionResult> {
    let state = query_command(engine, &cmd);
    if !state.can_execute {
        return Err("Command cannot execute in current selection context".into());
    }
    let sel_before = engine.selection.clone();
    let mut steps = Vec::new();
    let mut selection_after: Option<Selection> = None;
    let mut origin = TransactionOrigin::Command;

    match cmd {
        EditorCommand::ToggleMark(kind) => {
            let Selection::Text { anchor, head } = &sel_before else {
                return Err("ToggleMark requires text selection".into());
            };
            let lo = anchor.offset.min(head.offset);
            let hi = anchor.offset.max(head.offset);
            if hi > lo {
                if state.active {
                    steps.push(Step::RemoveMark {
                        node_id: anchor.node_id.clone(),
                        start: lo,
                        length: hi - lo,
                        kind,
                    });
                } else {
                    steps.push(Step::AddMark {
                        node_id: anchor.node_id.clone(),
                        mark: InlineMark {
                            start: lo,
                            length: hi - lo,
                            kind,
                        },
                    });
                }
            }
        }
        EditorCommand::SetHeading(level) => {
            let Selection::Text { head, .. } = &sel_before else {
                return Err("SetHeading requires text selection".into());
            };
            let content = engine
                .doc
                .find_node(&head.node_id)
                .and_then(|n| n.text_content())
                .ok_or("Target node has no text content")?
                .clone();
            steps.push(Step::SetNodeKind {
                node_id: head.node_id.clone(),
                kind: NodeKind::Heading {
                    level,
                    content,
                    attrs: None,
                },
            });
        }
        EditorCommand::SetParagraph => {
            let Selection::Text { head, .. } = &sel_before else {
                return Err("SetParagraph requires text selection".into());
            };
            let content = engine
                .doc
                .find_node(&head.node_id)
                .and_then(|n| n.text_content())
                .ok_or("Target node has no text content")?
                .clone();
            steps.push(Step::SetNodeKind {
                node_id: head.node_id.clone(),
                kind: NodeKind::Paragraph { content },
            });
        }
        EditorCommand::InsertParagraph => {
            match &sel_before {
                Selection::Object { id } => {
                    let (parent_id, idx) = find_parent_and_index(&engine.doc.nodes, id)
                        .ok_or("Selected object not found")?;
                    let new_p = engine.allocate_id("p");
                    steps.push(Step::InsertNode {
                        parent_id,
                        index: idx + 1,
                        node: Node::paragraph(new_p.0.clone(), ""),
                    });
                    selection_after = Some(Selection::caret(new_p.0, 0));
                }
                Selection::Text { anchor, head } => {
                    let node = engine
                        .doc
                        .find_node(&head.node_id)
                        .ok_or("Active node not found")?
                        .clone();
                    let collapsed = anchor == head;
                    let lo = if anchor.node_id == head.node_id {
                        anchor.offset.min(head.offset)
                    } else {
                        head.offset
                    };
                    let hi = if anchor.node_id == head.node_id {
                        anchor.offset.max(head.offset)
                    } else {
                        head.offset
                    };
                    match spec(&node.kind).return_policy {
                        ReturnPolicy::Source {
                            exit_after_trailing_breaks,
                        } => {
                            let source = node_source_text(&node.kind).unwrap_or("");
                            let utf16_len = source.encode_utf16().count();
                            let trailing = trailing_newline_count(source);
                            if collapsed
                                && head.offset == utf16_len
                                && exit_after_trailing_breaks > 0
                                && trailing >= exit_after_trailing_breaks
                                && source.len() > trailing
                            {
                                let remove_len = exit_after_trailing_breaks;
                                steps.push(Step::ReplaceText {
                                    node_id: node.id.clone(),
                                    start: utf16_len - remove_len,
                                    removed_len: remove_len,
                                    text: String::new(),
                                });
                                let (parent_id, idx) =
                                    find_parent_and_index(&engine.doc.nodes, &node.id)
                                        .ok_or("Source node parent not found")?;
                                let new_p = engine.allocate_id("p");
                                steps.push(Step::InsertNode {
                                    parent_id,
                                    index: idx + 1,
                                    node: Node::paragraph(new_p.0.clone(), ""),
                                });
                                selection_after = Some(Selection::caret(new_p.0, 0));
                            } else {
                                steps.push(Step::ReplaceText {
                                    node_id: node.id.clone(),
                                    start: lo,
                                    removed_len: hi - lo,
                                    text: "\n".into(),
                                });
                                selection_after = Some(Selection::caret(node.id.0.clone(), lo + 1));
                            }
                        }
                        ReturnPolicy::SplitParagraph => {
                            let is_empty = node
                                .text_content()
                                .map(|c| c.text.is_empty())
                                .unwrap_or(false);
                            if let Some((list_id, item_id)) =
                                find_enclosing_list_item(&engine.doc, &node.id)
                            {
                                if collapsed && is_empty && head.offset == 0 {
                                    steps.push(Step::UnwrapListItem { list_id, item_id });
                                } else {
                                    if hi > lo {
                                        steps.push(Step::ReplaceText {
                                            node_id: node.id.clone(),
                                            start: lo,
                                            removed_len: hi - lo,
                                            text: String::new(),
                                        });
                                    }
                                    let new_item_id = engine.allocate_id("li");
                                    let new_content_id = engine.allocate_id("p");
                                    steps.push(Step::SplitListItem {
                                        item_id,
                                        offset: lo,
                                        new_item_id,
                                        new_content_id: new_content_id.clone(),
                                    });
                                    selection_after = Some(Selection::caret(new_content_id.0, 0));
                                }
                            } else if let Some((container_id, child_idx, child_count)) =
                                find_enclosing_container(&engine.doc, &node.id)
                            {
                                if collapsed && is_empty && head.offset == 0 {
                                    let (container_parent, container_idx) =
                                        find_parent_and_index(&engine.doc.nodes, &container_id)
                                            .ok_or("Container parent not found")?;
                                    let new_p = engine.allocate_id("p");
                                    if child_count == 1 {
                                        steps.push(Step::DeleteNode {
                                            node_id: container_id,
                                        });
                                        steps.push(Step::InsertNode {
                                            parent_id: container_parent,
                                            index: container_idx,
                                            node: Node::paragraph(new_p.0.clone(), ""),
                                        });
                                        selection_after = Some(Selection::caret(new_p.0, 0));
                                    } else if child_idx + 1 == child_count {
                                        steps.push(Step::DeleteNode {
                                            node_id: node.id.clone(),
                                        });
                                        steps.push(Step::InsertNode {
                                            parent_id: container_parent,
                                            index: container_idx + 1,
                                            node: Node::paragraph(new_p.0.clone(), ""),
                                        });
                                        selection_after = Some(Selection::caret(new_p.0, 0));
                                    } else {
                                        let split_id = engine.allocate_id("p");
                                        steps.push(Step::SplitNode {
                                            node_id: node.id.clone(),
                                            offset: lo,
                                            new_node_id: split_id.clone(),
                                        });
                                        selection_after = Some(Selection::caret(split_id.0, 0));
                                    }
                                } else {
                                    if hi > lo {
                                        steps.push(Step::ReplaceText {
                                            node_id: node.id.clone(),
                                            start: lo,
                                            removed_len: hi - lo,
                                            text: String::new(),
                                        });
                                    }
                                    let split_id = engine.allocate_id("p");
                                    steps.push(Step::SplitNode {
                                        node_id: node.id.clone(),
                                        offset: lo,
                                        new_node_id: split_id.clone(),
                                    });
                                    selection_after = Some(Selection::caret(split_id.0, 0));
                                }
                            } else {
                                if hi > lo {
                                    steps.push(Step::ReplaceText {
                                        node_id: node.id.clone(),
                                        start: lo,
                                        removed_len: hi - lo,
                                        text: String::new(),
                                    });
                                }
                                let split_id = engine.allocate_id("p");
                                steps.push(Step::SplitNode {
                                    node_id: node.id.clone(),
                                    offset: lo,
                                    new_node_id: split_id.clone(),
                                });
                                selection_after = Some(Selection::caret(split_id.0, 0));
                            }
                        }
                        _ => {
                            let (parent_id, idx) =
                                find_parent_and_index(&engine.doc.nodes, &node.id)
                                    .ok_or("Node parent not found")?;
                            let new_p = engine.allocate_id("p");
                            steps.push(Step::InsertNode {
                                parent_id,
                                index: idx + 1,
                                node: Node::paragraph(new_p.0.clone(), ""),
                            });
                            selection_after = Some(Selection::caret(new_p.0, 0));
                        }
                    }
                }
                _ => return Err("InsertParagraph requires text or object selection".into()),
            }
        }
        EditorCommand::InsertLineBreak => {
            let Selection::Text { anchor, head } = &sel_before else {
                return Err("InsertLineBreak requires text selection".into());
            };
            let node = engine
                .doc
                .find_node(&head.node_id)
                .ok_or("Active node not found")?;
            let lo = if anchor.node_id == head.node_id {
                anchor.offset.min(head.offset)
            } else {
                head.offset
            };
            let hi = if anchor.node_id == head.node_id {
                anchor.offset.max(head.offset)
            } else {
                head.offset
            };
            let brk = if matches!(
                spec(&node.kind).return_policy,
                ReturnPolicy::Source { .. }
            ) {
                "\n"
            } else {
                "\u{2028}"
            };
            steps.push(Step::ReplaceText {
                node_id: head.node_id.clone(),
                start: lo,
                removed_len: hi - lo,
                text: brk.into(),
            });
            selection_after = Some(Selection::caret(head.node_id.0.clone(), lo + 1));
        }
        EditorCommand::ExitBlock => {
            let Selection::Text { head, .. } = &sel_before else {
                return Err("ExitBlock requires text selection".into());
            };
            let target_id = find_exiting_ancestor(&engine.doc, &head.node_id)
                .ok_or("No enclosing block to exit")?;
            let (parent_id, idx) = find_parent_and_index(&engine.doc.nodes, &target_id)
                .ok_or("Target block parent not found")?;
            let new_p = engine.allocate_id("p");
            steps.push(Step::InsertNode {
                parent_id,
                index: idx + 1,
                node: Node::paragraph(new_p.0.clone(), ""),
            });
            selection_after = Some(Selection::caret(new_p.0, 0));
        }
        EditorCommand::LiftEmptyBlock => {
            let Selection::Text { head, .. } = &sel_before else {
                return Err("LiftEmptyBlock requires text selection".into());
            };
            if let Some((list_id, item_id)) = find_enclosing_list_item(&engine.doc, &head.node_id) {
                steps.push(Step::UnwrapListItem { list_id, item_id });
            } else if let Some((container_id, child_idx, child_count)) =
                find_enclosing_container(&engine.doc, &head.node_id)
            {
                let (container_parent, container_idx) =
                    find_parent_and_index(&engine.doc.nodes, &container_id)
                        .ok_or("Container parent not found")?;
                let new_p = engine.allocate_id("p");
                if child_count == 1 {
                    steps.push(Step::DeleteNode {
                        node_id: container_id,
                    });
                    steps.push(Step::InsertNode {
                        parent_id: container_parent,
                        index: container_idx,
                        node: Node::paragraph(new_p.0.clone(), ""),
                    });
                } else {
                    steps.push(Step::DeleteNode {
                        node_id: head.node_id.clone(),
                    });
                    let insert_idx = if child_idx + 1 == child_count {
                        container_idx + 1
                    } else {
                        container_idx
                    };
                    steps.push(Step::InsertNode {
                        parent_id: container_parent,
                        index: insert_idx,
                        node: Node::paragraph(new_p.0.clone(), ""),
                    });
                }
                selection_after = Some(Selection::caret(new_p.0, 0));
            } else {
                return Err("Node cannot be lifted".into());
            }
        }
        EditorCommand::ReenterPreviousBlock => {
            let Selection::Text { head, .. } = &sel_before else {
                return Err("ReenterPreviousBlock requires text selection".into());
            };
            let (target_node_id, target_offset) =
                find_reenter_target(&engine.doc, &head.node_id)
                    .ok_or("No preceding block to reenter")?;
            steps.push(Step::DeleteNode {
                node_id: head.node_id.clone(),
            });
            selection_after = Some(Selection::caret(target_node_id.0, target_offset));
        }
        EditorCommand::DeleteBackward => match &sel_before {
            Selection::Object { id } => {
                steps.push(Step::DeleteNode {
                    node_id: id.clone(),
                });
            }
            Selection::Text { anchor, head } => {
                let collapsed = anchor == head;
                if !collapsed && anchor.node_id == head.node_id {
                    let lo = anchor.offset.min(head.offset);
                    let hi = anchor.offset.max(head.offset);
                    steps.push(Step::ReplaceText {
                        node_id: head.node_id.clone(),
                        start: lo,
                        removed_len: hi - lo,
                        text: String::new(),
                    });
                    selection_after = Some(Selection::caret(head.node_id.0.clone(), lo));
                } else if collapsed && head.offset == 0 {
                    if let Some((target_node_id, target_offset)) =
                        find_reenter_target(&engine.doc, &head.node_id)
                    {
                        steps.push(Step::DeleteNode {
                            node_id: head.node_id.clone(),
                        });
                        selection_after = Some(Selection::caret(target_node_id.0, target_offset));
                    } else if can_lift_empty(&engine.doc, &head.node_id) {
                        return execute_command(engine, EditorCommand::LiftEmptyBlock);
                    } else if let Some(node) = engine.doc.find_node(&head.node_id) {
                        if let NodeKind::CodeBlock { source, .. } = &node.kind {
                            if source.is_empty() {
                                steps.push(Step::SetNodeKind {
                                    node_id: head.node_id.clone(),
                                    kind: NodeKind::Paragraph {
                                        content: TextContent::plain(""),
                                    },
                                });
                                selection_after = Some(Selection::caret(head.node_id.0.clone(), 0));
                            }
                        }
                    }
                } else if collapsed && head.offset > 0 {
                    steps.push(Step::ReplaceText {
                        node_id: head.node_id.clone(),
                        start: head.offset - 1,
                        removed_len: 1,
                        text: String::new(),
                    });
                    selection_after = Some(Selection::caret(head.node_id.0.clone(), head.offset - 1));
                }
            }
            _ => return Err("DeleteBackward requires text or object selection".into()),
        },
        EditorCommand::InsertCallout(variant) => {
            let c_id = engine.allocate_id("callout");
            let p_id = engine.allocate_id("p");
            let idx = engine.doc.nodes.len();
            steps.push(Step::InsertNode {
                parent_id: None,
                index: idx,
                node: Node {
                    native: None,
                    id: c_id,
                    kind: NodeKind::Callout {
                        variant,
                        children: vec![Node::paragraph(p_id.0, "")],
                    },
                },
            });
        }
        EditorCommand::InsertCodeBlock(language) => {
            let id = engine.allocate_id("code");
            let idx = engine.doc.nodes.len();
            steps.push(Step::InsertNode {
                parent_id: None,
                index: idx,
                node: Node {
                    native: None,
                    id,
                    kind: NodeKind::CodeBlock {
                        language,
                        source: String::new(),
                    },
                },
            });
        }
        EditorCommand::InsertDivider => {
            let id = engine.allocate_id("div");
            let idx = engine.doc.nodes.len();
            steps.push(Step::InsertNode {
                parent_id: None,
                index: idx,
                node: Node {
                    native: None,
                    id,
                    kind: NodeKind::Divider,
                },
            });
        }
        EditorCommand::InsertEquation(source) => {
            let id = engine.allocate_id("eq");
            let idx = engine.doc.nodes.len();
            steps.push(Step::InsertNode {
                parent_id: None,
                index: idx,
                node: Node {
                    native: None,
                    id,
                    kind: NodeKind::Equation {
                        source,
                        display: true,
                    },
                },
            });
        }
        EditorCommand::InsertDiagram { language, source } => {
            let id = engine.allocate_id("diag");
            let idx = engine.doc.nodes.len();
            steps.push(Step::InsertNode {
                parent_id: None,
                index: idx,
                node: Node {
                    native: None,
                    id,
                    kind: NodeKind::Diagram { language, source },
                },
            });
        }
        EditorCommand::OutlineMoveUp(heading_id) => {
            origin = TransactionOrigin::Outline;
            steps.push(Step::Outline(OutlineStep::MoveUp { heading_id }));
        }
        EditorCommand::OutlineMoveDown(heading_id) => {
            origin = TransactionOrigin::Outline;
            steps.push(Step::Outline(OutlineStep::MoveDown { heading_id }));
        }
        EditorCommand::OutlinePromote(heading_id) => {
            origin = TransactionOrigin::Outline;
            steps.push(Step::Outline(OutlineStep::Promote { heading_id }));
        }
        EditorCommand::OutlineDemote(heading_id) => {
            origin = TransactionOrigin::Outline;
            steps.push(Step::Outline(OutlineStep::Demote { heading_id }));
        }
    }

    let tx = Transaction {
        base_revision: engine.revision,
        steps,
        selection_before: sel_before,
        selection_after,
        origin,
        history_group: None,
    };
    engine.dispatch(tx)
}

fn node_source_text(kind: &NodeKind) -> Option<&str> {
    match kind {
        NodeKind::CodeBlock { source, .. }
        | NodeKind::Equation { source, .. }
        | NodeKind::Diagram { source, .. } => Some(source.as_str()),
        _ => None,
    }
}

fn trailing_newline_count(text: &str) -> usize {
    text.bytes().rev().take_while(|&b| b == b'\n').count()
}

fn children_of(kind: &NodeKind) -> Option<&[Node]> {
    match kind {
        NodeKind::BulletList { items }
        | NodeKind::OrderedList { items, .. }
        | NodeKind::Checklist { items } => Some(items),
        NodeKind::ListItem { children, .. }
        | NodeKind::Blockquote { children, .. }
        | NodeKind::Callout { children, .. } => Some(children),
        _ => None,
    }
}

fn find_parent_and_index(nodes: &[Node], target: &NodeId) -> Option<(Option<NodeId>, usize)> {
    for (idx, node) in nodes.iter().enumerate() {
        if &node.id == target {
            return Some((None, idx));
        }
        if let Some(children) = children_of(&node.kind) {
            if let Some((inner_parent, inner_idx)) = find_parent_and_index(children, target) {
                return Some((inner_parent.or_else(|| Some(node.id.clone())), inner_idx));
            }
        }
    }
    None
}

fn find_enclosing_list_item(doc: &DocumentV3, target: &NodeId) -> Option<(NodeId, NodeId)> {
    fn walk(nodes: &[Node], target: &NodeId) -> Option<(NodeId, NodeId)> {
        for node in nodes {
            match &node.kind {
                NodeKind::BulletList { items }
                | NodeKind::OrderedList { items, .. }
                | NodeKind::Checklist { items } => {
                    for item in items {
                        if let NodeKind::ListItem { children, .. } = &item.kind {
                            if children.iter().any(|c| &c.id == target) {
                                return Some((node.id.clone(), item.id.clone()));
                            }
                            if let Some(found) = walk(children, target) {
                                return Some(found);
                            }
                        }
                    }
                }
                NodeKind::Blockquote { children, .. } | NodeKind::Callout { children, .. } => {
                    if let Some(found) = walk(children, target) {
                        return Some(found);
                    }
                }
                _ => {}
            }
        }
        None
    }
    walk(&doc.nodes, target)
}

fn find_enclosing_container(doc: &DocumentV3, target: &NodeId) -> Option<(NodeId, usize, usize)> {
    fn walk(nodes: &[Node], target: &NodeId) -> Option<(NodeId, usize, usize)> {
        for node in nodes {
            match &node.kind {
                NodeKind::Blockquote { children, .. } | NodeKind::Callout { children, .. } => {
                    if let Some(idx) = children.iter().position(|c| &c.id == target) {
                        return Some((node.id.clone(), idx, children.len()));
                    }
                    if let Some(found) = walk(children, target) {
                        return Some(found);
                    }
                }
                _ => {
                    if let Some(children) = children_of(&node.kind) {
                        if let Some(found) = walk(children, target) {
                            return Some(found);
                        }
                    }
                }
            }
        }
        None
    }
    walk(&doc.nodes, target)
}

fn find_exiting_ancestor(doc: &DocumentV3, target: &NodeId) -> Option<NodeId> {
    if let Some(node) = doc.find_node(target) {
        if matches!(
            spec(&node.kind).return_policy,
            ReturnPolicy::Source { .. } | ReturnPolicy::SplitContainerOrLiftEmpty
        ) {
            return Some(node.id.clone());
        }
    }
    find_enclosing_container(doc, target).map(|(container_id, _, _)| container_id)
}

fn can_lift_empty(doc: &DocumentV3, target: &NodeId) -> bool {
    let Some(node) = doc.find_node(target) else {
        return false;
    };
    let is_empty = node
        .text_content()
        .map(|c| c.text.is_empty())
        .unwrap_or(false);
    is_empty
        && (find_enclosing_list_item(doc, target).is_some()
            || find_enclosing_container(doc, target).is_some())
}

fn find_reenter_target(doc: &DocumentV3, target: &NodeId) -> Option<(NodeId, usize)> {
    let node = doc.find_node(target)?;
    let NodeKind::Paragraph { content } = &node.kind else {
        return None;
    };
    if !content.text.is_empty() {
        return None;
    }
    let (parent_id, idx) = find_parent_and_index(&doc.nodes, target)?;
    if idx == 0 {
        return None;
    }
    let siblings: &[Node] = match &parent_id {
        None => &doc.nodes,
        Some(pid) => children_of(&doc.find_node(pid)?.kind)?,
    };
    let prev = siblings.get(idx - 1)?;
    match &prev.kind {
        NodeKind::CodeBlock { source, .. }
        | NodeKind::Equation { source, .. }
        | NodeKind::Diagram { source, .. } => {
            Some((prev.id.clone(), source.encode_utf16().count()))
        }
        NodeKind::Blockquote { children, .. } | NodeKind::Callout { children, .. } => {
            let last = children.last()?;
            let text_len = last
                .text_content()
                .map(|c| c.text.encode_utf16().count())
                .unwrap_or(0);
            Some((last.id.clone(), text_len))
        }
        _ => None,
    }
}

#[cfg(test)]
mod semantic_command_tests {
    use super::*;

    #[test]
    fn source_blocks_require_triple_return_to_exit_and_preserve_shift_return() {
        for kind in [
            NodeKind::CodeBlock {
                language: "swift".into(),
                source: "let x = 1".into(),
            },
            NodeKind::Diagram {
                language: "mermaid".into(),
                source: "graph LR".into(),
            },
            NodeKind::Equation {
                source: "E = mc^2".into(),
                display: true,
            },
        ] {
            let initial_len = node_source_text(&kind).unwrap().encode_utf16().count();
            let mut engine = EditorEngine::new(DocumentV3::new(vec![Node {
                native: None,
                id: NodeId::new("src1"),
                kind,
            }]))
            .unwrap();
            engine.selection = Selection::caret("src1", initial_len);

            // 1st Return stays inside.
            execute_command(&mut engine, EditorCommand::InsertParagraph).unwrap();
            assert_eq!(engine.doc.nodes.len(), 1);
            assert!(node_source_text(&engine.doc.nodes[0].kind)
                .unwrap()
                .ends_with('\n'));

            // 2nd Return stays inside.
            execute_command(&mut engine, EditorCommand::InsertParagraph).unwrap();
            assert_eq!(engine.doc.nodes.len(), 1);
            assert!(node_source_text(&engine.doc.nodes[0].kind)
                .unwrap()
                .ends_with("\n\n"));

            // Shift-Return (InsertLineBreak) stays inside even with 2 trailing newlines.
            execute_command(&mut engine, EditorCommand::InsertLineBreak).unwrap();
            assert_eq!(engine.doc.nodes.len(), 1);
            assert!(node_source_text(&engine.doc.nodes[0].kind)
                .unwrap()
                .ends_with("\n\n\n"));

            // Undo the Shift-Return back to 2 trailing newlines, then 3rd Return exits atomically.
            engine.undo().unwrap();
            execute_command(&mut engine, EditorCommand::InsertParagraph).unwrap();
            assert_eq!(engine.doc.nodes.len(), 2);
            assert!(!node_source_text(&engine.doc.nodes[0].kind)
                .unwrap()
                .ends_with('\n'));
            assert!(matches!(
                engine.doc.nodes[1].kind,
                NodeKind::Paragraph { .. }
            ));

            // Backspace on the empty paragraph immediately below re-enters the source block.
            execute_command(&mut engine, EditorCommand::DeleteBackward).unwrap();
            assert_eq!(engine.doc.nodes.len(), 1);
            assert_eq!(engine.selection, Selection::caret("src1", initial_len));
        }
    }

    #[test]
    fn callout_and_blockquote_exit_on_second_return_at_eof_and_mid_document() {
        for make_container in [
            |children| NodeKind::Callout {
                variant: CalloutVariant::Note,
                children,
            },
            |children| NodeKind::Blockquote {
                children,
                attribution: None,
            },
        ] {
            for with_following in [false, true] {
                let mut nodes = vec![Node {
                    native: None,
                    id: NodeId::new("c1"),
                    kind: make_container(vec![Node::paragraph("p1", "Hello")]),
                }];
                if with_following {
                    nodes.push(Node::paragraph("next", "Following"));
                }
                let mut engine = EditorEngine::new(DocumentV3::new(nodes)).unwrap();
                engine.selection = Selection::caret("p1", 5);

                // 1st Return creates a new empty paragraph inside the container.
                execute_command(&mut engine, EditorCommand::InsertParagraph).unwrap();
                assert_eq!(engine.doc.nodes.len(), if with_following { 2 } else { 1 });

                // 2nd Return lifts out into a sibling paragraph after the container.
                execute_command(&mut engine, EditorCommand::InsertParagraph).unwrap();
                assert_eq!(engine.doc.nodes.len(), if with_following { 3 } else { 2 });
                assert!(matches!(
                    engine.doc.nodes[1].kind,
                    NodeKind::Paragraph { .. }
                ));
            }
        }
    }
}
