//! Semantic clipboard operations. The caller keeps the original, directed selection
//! alongside the ordered fragment for history and deferred paste.
use super::node::*;
use super::schema::{normalize, validate};
use super::selection::{BoundarySide, DocumentPosition, PositionTransform, Selection, TextPoint};
use super::transaction::{EditorEngine, Step, Transaction, TransactionOrigin, TransactionResult};
use crate::Result;
use serde::{Deserialize, Serialize};

mod content;
mod fit;
use content::*;
use fit::*;
#[cfg(test)]
mod tests;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct DocumentSlice {
    pub nodes: Vec<Node>,
    pub open_start: usize,
    pub open_end: usize,
    pub attachments: Vec<String>,
    pub schema_version: u32,
}

/// Defaults are for trusted, same-document edits. External imports must be
/// authorized by the host, including entity references and inline resources.
pub struct SlicePolicy<'a> {
    pub editable: bool,
    pub allow_resource: &'a dyn Fn(&str) -> bool,
    pub single_line: bool,
}

impl Default for SlicePolicy<'_> {
    fn default() -> Self {
        Self {
            editable: true,
            allow_resource: &|_| true,
            single_line: false,
        }
    }
}

/// Preserve selection direction outside the ordered slice. Invalid selections
/// return an error, while unsupported extensions can request a host fallback.
#[derive(Clone, Debug, PartialEq)]
pub enum SliceExtraction {
    Empty,
    Unsupported,
    Content {
        selection: Selection,
        slice: DocumentSlice,
    },
}

impl DocumentSlice {
    /// Compatibility API. New callers should use try_extract to distinguish
    /// a collapsed selection from a stale or unsupported range.
    pub fn extract(doc: &DocumentV3, selection: &Selection) -> Self {
        Self::try_extract(doc, selection)
            .ok()
            .flatten()
            .unwrap_or_else(|| Self::new(vec![], 0, 0))
    }

    fn new(nodes: Vec<Node>, open_start: usize, open_end: usize) -> Self {
        let mut attachments = Vec::new();
        collect_attachments(&nodes, &mut attachments);
        Self {
            nodes,
            open_start,
            open_end,
            attachments,
            schema_version: DocumentV3::VERSION,
        }
    }

    pub fn try_extract(doc: &DocumentV3, selection: &Selection) -> Result<Option<Self>> {
        match Self::extract_selection(doc, selection)? {
            SliceExtraction::Empty => Ok(None),
            SliceExtraction::Unsupported => Err("Unsupported clipboard extension".into()),
            SliceExtraction::Content { slice, .. } => Ok(Some(slice)),
        }
    }

    pub fn extract_selection(doc: &DocumentV3, selection: &Selection) -> Result<SliceExtraction> {
        validate(doc)?;
        selection.validate(doc)?;
        let slice = match selection {
            Selection::Boundary { .. } => return Ok(SliceExtraction::Empty),
            Selection::All => Self::new(doc.nodes.clone(), 0, 0),
            Selection::Object { id } => Self::new(vec![doc.find_node(id).unwrap().clone()], 0, 0),
            Selection::Cells {
                table,
                anchor,
                head,
            } => {
                let mut node = doc.find_node(table).unwrap().clone();
                let rect = rectangle(&node, anchor, head)?;
                if let NodeKind::Table {
                    columns,
                    header,
                    rows,
                } = &mut node.kind
                {
                    *columns = columns[rect.left..=rect.right].to_vec();
                    let original_header = header.clone();
                    let mut selected = std::iter::once(&original_header)
                        .chain(rows.iter())
                        .skip(rect.top)
                        .take(rect.height())
                        .cloned()
                        .map(|mut row| {
                            row.cells = row.cells[rect.left..=rect.right].to_vec();
                            row
                        });
                    *header = selected.next().unwrap();
                    *rows = selected.collect();
                }
                Self::new(vec![node], 0, 0)
            }
            Selection::Text { anchor, head } => {
                let (lo, hi) = ordered(doc, anchor, head)?;
                if lo == hi {
                    return Ok(SliceExtraction::Empty);
                }
                let mut nodes = doc.nodes[lo.path[0]..=hi.path[0]].to_vec();
                // Trim the end first so start indexes and offsets remain valid.
                trim(nodes.last_mut().unwrap(), &hi.path[1..], hi.offset, true);
                trim(&mut nodes[0], &lo.path[1..], lo.offset, false);
                Self::new(nodes, lo.path.len(), hi.path.len())
            }
        };
        if has_extension(&slice.nodes) {
            return Ok(SliceExtraction::Unsupported);
        }
        Ok(SliceExtraction::Content {
            selection: selection.clone(),
            slice,
        })
    }

    pub fn validate(&self) -> Result<()> {
        validate(&DocumentV3 {
            version: self.schema_version,
            nodes: self.nodes.clone(),
        })?;
        for (mut node, depth, first) in [
            (&self.nodes[0], self.open_start, true),
            (self.nodes.last().unwrap(), self.open_end, false),
        ] {
            if depth == 0 {
                continue;
            }
            for _ in 1..depth {
                let children = node.children().ok_or("Invalid slice edge depth")?;
                node = if first {
                    &children[0]
                } else {
                    children.last().unwrap()
                };
            }
            if node.text_content().is_none() && !matches!(node.kind, NodeKind::CodeBlock { .. }) {
                return Err("Slice edge must resolve to text".into());
            }
        }
        if has_extension(&self.nodes) {
            return Err("Unsupported clipboard extension".into());
        }
        validate_urls(&self.nodes)?;
        let mut resources = Vec::new();
        collect_attachments(&self.nodes, &mut resources);
        if resources != self.attachments {
            return Err("Invalid slice resource manifest".into());
        }
        Ok(())
    }

    pub fn plain_text(&self) -> Result<String> {
        self.validate()?;
        let mut lines = vec![];
        for node in &self.nodes {
            if let NodeKind::Table { header, rows, .. } = &node.kind {
                lines.extend(std::iter::once(header).chain(rows).map(|row| {
                    row.cells
                        .iter()
                        .map(|c| c.content.text.as_str())
                        .collect::<Vec<_>>()
                        .join("\t")
                }));
            } else {
                lines.push(super::v2::projected_body(&DocumentV3::new(vec![
                    node.clone()
                ]))?);
            }
        }
        Ok(lines.join("\n"))
    }

    pub fn paste_into(&self, engine: &mut EditorEngine) -> Result<TransactionResult> {
        engine.replace_selection_with_slice(&engine.selection.clone(), self, SlicePolicy::default())
    }
}

impl EditorEngine {
    pub fn replace_selection_with_slice(
        &mut self,
        selection: &Selection,
        slice: &DocumentSlice,
        policy: SlicePolicy<'_>,
    ) -> Result<TransactionResult> {
        if !policy.editable {
            return Err("Read-only paste destination".into());
        }
        selection.validate(&self.doc)?;
        slice.validate()?;
        if slice
            .attachments
            .iter()
            .any(|id| !(policy.allow_resource)(id))
            || !references_allowed(&slice.nodes, policy.allow_resource)
        {
            return Err("Inaccessible slice reference".into());
        }

        let literal = policy.single_line
            || matches!(selection,Selection::Text { anchor,head }
            if anchor.node_id == head.node_id && matches!(self.doc.find_node(&anchor.node_id).unwrap().kind,NodeKind::CodeBlock {..}));
        let mut fragment = if literal {
            let mut text = slice.plain_text()?;
            if policy.single_line {
                text = text
                    .replace("\r\n", " ")
                    .replace(['\n', '\r', '\u{2028}', '\u{2029}'], " ");
            }
            DocumentSlice::new(
                vec![Node::paragraph(self.allocate_id("paste").0, text)],
                1,
                1,
            )
        } else {
            let mut fragment = slice.clone();
            for node in &mut fragment.nodes {
                rekey_node(node, self);
            }
            fragment
        };
        let mut candidate = self.doc.clone();
        let mut transforms = vec![];
        let after = match selection {
            Selection::All => {
                candidate.nodes = fragment.nodes;
                end_of(candidate.nodes.last().unwrap())
            }
            Selection::Boundary { position } => insert_at(
                &mut candidate.nodes,
                &position.node_id,
                Some(position.side),
                fragment.nodes,
            )?,
            Selection::Object { id } => insert_at(&mut candidate.nodes, id, None, fragment.nodes)?,
            Selection::Cells {
                table,
                anchor,
                head,
            } => {
                let path = path_to(&candidate.nodes, table)?;
                fill_cells(
                    node_at_mut(&mut candidate.nodes, &path),
                    anchor,
                    head,
                    fragment.nodes,
                )?
            }
            Selection::Text { anchor, head } => {
                let (lo, hi) = ordered(&candidate, anchor, head)?;
                fit_range(
                    &mut candidate.nodes,
                    &lo,
                    &hi,
                    &mut fragment,
                    self,
                    &mut transforms,
                )?
            }
        };
        validate(&candidate)?;
        normalize(&mut candidate);
        after.validate(&candidate)?;
        // Replace only the affected root span. Nested changes remain a single
        // history entry and dispatch still enforces revision and schema checks.
        let old = &self.doc.nodes;
        let new = &candidate.nodes;
        let start = old.iter().zip(new).take_while(|(a, b)| a == b).count();
        let tail = old[start..]
            .iter()
            .rev()
            .zip(new[start..].iter().rev())
            .take_while(|(a, b)| a == b)
            .count();
        let before = &old[start..old.len() - tail];
        let replacement = &new[start..new.len() - tail];
        let mut steps: Vec<_> = before
            .iter()
            .map(|n| Step::DeleteNode {
                node_id: n.id.clone(),
            })
            .collect();
        steps.extend(
            replacement
                .iter()
                .enumerate()
                .map(|(i, n)| Step::InsertNode {
                    parent_id: None,
                    index: start + i,
                    node: n.clone(),
                }),
        );
        let (changed, removed) = changed_ids(before, replacement);
        let mut result = self.dispatch(Transaction {
            base_revision: self.revision,
            steps,
            selection_before: selection.clone(),
            selection_after: Some(after),
            origin: TransactionOrigin::Paste,
            history_group: None,
        })?;
        result.position_map.transforms = transforms;
        result.changed_nodes = changed;
        result.removed_nodes = removed;
        Ok(result)
    }
}
