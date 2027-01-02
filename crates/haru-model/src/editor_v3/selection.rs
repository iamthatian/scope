//! First-class V3 semantic selection and position mapping (V3 Sections 13–14).
use super::node::*;
use super::schema::{spec, utf16_boundaries, EditingRole};
use crate::Result;
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Affinity {
    Upstream,
    Downstream,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TextPoint {
    pub node_id: NodeId,
    /// UTF-16 code-unit offset inside `node_id`'s text content.
    pub offset: usize,
    pub affinity: Affinity,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BoundarySide {
    Before,
    After,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct DocumentPosition {
    pub node_id: NodeId,
    pub side: BoundarySide,
}

/// First-class semantic selection (V3 Section 13).
/// Deliberately omits generic multi-node block selection (`Nodes { ids }`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Selection {
    Text {
        anchor: TextPoint,
        head: TextPoint,
    },
    Object {
        id: NodeId,
    },
    Cells {
        table: NodeId,
        anchor: NodeId,
        head: NodeId,
    },
    Boundary {
        position: DocumentPosition,
    },
    All,
}

impl Selection {
    pub fn caret(node_id: impl Into<String>, offset: usize) -> Self {
        let p = TextPoint {
            node_id: NodeId::new(node_id),
            offset,
            affinity: Affinity::Downstream,
        };
        Self::Text {
            anchor: p.clone(),
            head: p,
        }
    }

    pub fn validate(&self, doc: &DocumentV3) -> Result<()> {
        match self {
            Self::Text { anchor, head } => {
                validate_text_point(anchor, doc)?;
                validate_text_point(head, doc)?;
                Ok(())
            }
            Self::Object { id } => {
                let node = doc.find_node(id).ok_or("Selection Object node not found")?;
                let role = spec(&node.kind).editing_role;
                if role != EditingRole::AtomicObject && role != EditingRole::InteractiveObject {
                    return Err(
                        "Object selection is not permitted on text-flow or container nodes".into(),
                    );
                }
                Ok(())
            }
            Self::Cells {
                table,
                anchor,
                head,
            } => {
                let node = doc
                    .find_node(table)
                    .ok_or("Selection Table node not found")?;
                let NodeKind::Table { header, rows, .. } = &node.kind else {
                    return Err("Cells selection target is not a Table".into());
                };
                let has = |cell_id: &NodeId| {
                    std::iter::once(header)
                        .chain(rows.iter())
                        .any(|r| r.cells.iter().any(|c| &c.id == cell_id))
                };
                if !has(anchor) || !has(head) {
                    return Err("Table cell selection references unknown cell".into());
                }
                Ok(())
            }
            Self::Boundary { position } => {
                doc.find_node(&position.node_id)
                    .ok_or("Boundary selection node not found")?;
                Ok(())
            }
            Self::All => Ok(()),
        }
    }
}

fn validate_text_point(point: &TextPoint, doc: &DocumentV3) -> Result<()> {
    let node = doc
        .find_node(&point.node_id)
        .ok_or("TextPoint node not found")?;
    let text = match &node.kind {
        NodeKind::Paragraph { content } | NodeKind::Heading { content, .. } => {
            content.text.as_str()
        }
        NodeKind::CodeBlock { source, .. }
        | NodeKind::Equation { source, .. }
        | NodeKind::Diagram { source, .. } => source.as_str(),
        _ => return Err("TextPoint targets non-text node".into()),
    };
    let bounds = utf16_boundaries(text);
    if point.offset >= bounds.len() || !bounds[point.offset] {
        return Err("TextPoint offset is out of bounds or inside a surrogate pair".into());
    }
    Ok(())
}

/// Maps `TextPoint` anchors through atomic semantic edits (V3 Section 14.1).
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum PositionTransform {
    ReplaceText {
        node_id: NodeId,
        start: usize,
        removed_len: usize,
        inserted_len: usize,
    },
    SplitNode {
        original_id: NodeId,
        new_id: NodeId,
        split_offset: usize,
    },
    JoinNodes {
        surviving_id: NodeId,
        removed_id: NodeId,
        join_offset: usize,
    },
}

#[derive(Clone, Debug, Default)]
pub struct PositionMap {
    pub transforms: Vec<PositionTransform>,
}

impl PositionMap {
    pub fn push(&mut self, t: PositionTransform) {
        self.transforms.push(t);
    }

    pub fn map_point(&self, mut point: TextPoint) -> TextPoint {
        for t in &self.transforms {
            match t {
                PositionTransform::ReplaceText {
                    node_id,
                    start,
                    removed_len,
                    inserted_len,
                } => {
                    if &point.node_id != node_id {
                        continue;
                    }
                    let old_end = start + removed_len;
                    if point.offset < *start {
                        // Before edit: unchanged.
                    } else if point.offset == *start {
                        if *removed_len == 0 && point.affinity == Affinity::Downstream {
                            point.offset += inserted_len;
                        }
                    } else if point.offset <= old_end {
                        point.offset = start + inserted_len;
                    } else {
                        point.offset = point.offset - removed_len + inserted_len;
                    }
                }
                PositionTransform::SplitNode {
                    original_id,
                    new_id,
                    split_offset,
                } => {
                    if &point.node_id == original_id {
                        let moves = point.offset > *split_offset
                            || (point.offset == *split_offset
                                && point.affinity == Affinity::Downstream);
                        if moves {
                            point.node_id = new_id.clone();
                            point.offset -= split_offset;
                        }
                    }
                }
                PositionTransform::JoinNodes {
                    surviving_id,
                    removed_id,
                    join_offset,
                } => {
                    if &point.node_id == removed_id {
                        point.node_id = surviving_id.clone();
                        point.offset += join_offset;
                    }
                }
            }
        }
        point
    }
}
