//! High-level V3 editor commands with `can_execute`, `active`, and `mixed`
//! state queries (V3 Section 12).
use super::node::*;
use super::outline::OutlineIndex;
use super::schema::spec;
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
        selection_after: None,
        origin,
        history_group: None,
    };
    engine.dispatch(tx)
}
