//! Unified semantic document Find & Replace across all user-authored V3 fields
//! (paragraphs, headings, nested lists, callouts, quotes, code, table cells,
//! LaTeX equations, Mermaid/TikZ diagrams, captions, alt text, and titles — V3 Section 35).
use super::node::*;
use super::transaction::{
    EditorEngine, Step, TableStep, Transaction, TransactionOrigin, TransactionResult,
};
use crate::Result;
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "field", rename_all = "camelCase")]
pub enum SearchField {
    Text,
    CodeSource,
    EquationSource,
    DiagramSource,
    TableCell {
        row: usize,
        col: usize,
        cell_id: NodeId,
    },
    Caption,
    AltText,
    Title,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct SearchMatch {
    pub node_id: NodeId,
    pub field: SearchField,
    /// UTF-16 code-unit start offset inside `field`.
    pub start: usize,
    /// UTF-16 code-unit length.
    pub length: usize,
    pub revision: u64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SearchOptions {
    pub case_sensitive: bool,
    pub whole_word: bool,
}

/// Searches all user-authored fields in `engine.doc` in document order.
/// Never indexes internal `NodeId`s or opaque extension metadata (V3 Section 35.1).
pub fn search(engine: &EditorEngine, query: &str, opts: SearchOptions) -> Vec<SearchMatch> {
    if query.is_empty() {
        return Vec::new();
    }
    let mut matches = Vec::new();
    walk_nodes(
        &engine.doc.nodes,
        query,
        opts,
        engine.revision,
        &mut matches,
    );
    matches
}

fn walk_nodes(
    nodes: &[Node],
    query: &str,
    opts: SearchOptions,
    revision: u64,
    out: &mut Vec<SearchMatch>,
) {
    for node in nodes {
        match &node.kind {
            NodeKind::Paragraph { content } | NodeKind::Heading { content, .. } => {
                find_in_str(
                    &content.text,
                    query,
                    opts,
                    &node.id,
                    SearchField::Text,
                    revision,
                    out,
                );
            }
            NodeKind::CodeBlock { source, .. } => {
                find_in_str(
                    source,
                    query,
                    opts,
                    &node.id,
                    SearchField::CodeSource,
                    revision,
                    out,
                );
            }
            NodeKind::Equation { source, .. } => {
                find_in_str(
                    source,
                    query,
                    opts,
                    &node.id,
                    SearchField::EquationSource,
                    revision,
                    out,
                );
            }
            NodeKind::Diagram { source, .. } => {
                find_in_str(
                    source,
                    query,
                    opts,
                    &node.id,
                    SearchField::DiagramSource,
                    revision,
                    out,
                );
            }
            NodeKind::Table { header, rows, .. } => {
                for (r_idx, row) in std::iter::once(header).chain(rows.iter()).enumerate() {
                    for (c_idx, cell) in row.cells.iter().enumerate() {
                        find_in_str(
                            &cell.content.text,
                            query,
                            opts,
                            &node.id,
                            SearchField::TableCell {
                                row: r_idx,
                                col: c_idx,
                                cell_id: cell.id.clone(),
                            },
                            revision,
                            out,
                        );
                    }
                }
            }
            NodeKind::Image { caption, alt, .. } => {
                if let Some(c) = caption {
                    find_in_str(
                        c,
                        query,
                        opts,
                        &node.id,
                        SearchField::Caption,
                        revision,
                        out,
                    );
                }
                if let Some(a) = alt {
                    find_in_str(
                        a,
                        query,
                        opts,
                        &node.id,
                        SearchField::AltText,
                        revision,
                        out,
                    );
                }
            }
            NodeKind::Video { caption, .. } | NodeKind::Audio { caption, .. } => {
                if let Some(c) = caption {
                    find_in_str(
                        c,
                        query,
                        opts,
                        &node.id,
                        SearchField::Caption,
                        revision,
                        out,
                    );
                }
            }
            NodeKind::File { title, .. } | NodeKind::Bookmark { title, .. } => {
                if let Some(t) = title {
                    find_in_str(t, query, opts, &node.id, SearchField::Title, revision, out);
                }
            }
            _ => {}
        }
        if let Some(kids) = node.children() {
            walk_nodes(kids, query, opts, revision, out);
        }
    }
}

fn find_in_str(
    haystack: &str,
    query: &str,
    opts: SearchOptions,
    node_id: &NodeId,
    field: SearchField,
    revision: u64,
    out: &mut Vec<SearchMatch>,
) {
    if haystack.is_empty() {
        return;
    }
    let (hay, needle) = if opts.case_sensitive {
        (haystack.to_string(), query.to_string())
    } else {
        (haystack.to_lowercase(), query.to_lowercase())
    };
    let mut byte_cursor = 0;
    while let Some(rel) = hay[byte_cursor..].find(&needle) {
        let b_start = byte_cursor + rel;
        let b_end = b_start + needle.len();
        let word_ok = if opts.whole_word {
            let before_ok = hay[..b_start]
                .chars()
                .next_back()
                .is_none_or(|c| !c.is_alphanumeric() && c != '_');
            let after_ok = hay[b_end..]
                .chars()
                .next()
                .is_none_or(|c| !c.is_alphanumeric() && c != '_');
            before_ok && after_ok
        } else {
            true
        };
        if word_ok {
            let u16_start = hay[..b_start].encode_utf16().count();
            let u16_len = hay[b_start..b_end].encode_utf16().count();
            out.push(SearchMatch {
                node_id: node_id.clone(),
                field: field.clone(),
                start: u16_start,
                length: u16_len,
                revision,
            });
        }
        byte_cursor = b_end.max(byte_cursor + 1);
        if byte_cursor >= hay.len() {
            break;
        }
    }
}

/// Replaces all matches across text, code, equation, diagram, and table-cell fields
/// in a single revision-validated atomic transaction (V3 Section 35.4).
pub fn replace_all(
    engine: &mut EditorEngine,
    query: &str,
    replacement: &str,
    opts: SearchOptions,
    expected_revision: u64,
) -> Result<TransactionResult> {
    if engine.revision != expected_revision {
        return Err("Document revision changed before Replace All".into());
    }
    let steps = replacement_steps(engine, query, replacement, opts)?;
    let tx = Transaction {
        base_revision: expected_revision,
        steps,
        selection_before: engine.selection.clone(),
        selection_after: None,
        origin: TransactionOrigin::Command,
        history_group: None,
    };
    engine.dispatch(tx)
}

/// Plan without publishing. Native sessions supply the current selection and
/// revision when they commit these steps through the ordinary command path.
pub fn replacement_steps(
    engine: &EditorEngine,
    query: &str,
    replacement: &str,
    opts: SearchOptions,
) -> Result<Vec<Step>> {
    let matches = search(engine, query, opts);
    if matches.is_empty() {
        return Err("No matches to replace".into());
    }
    // Apply back-to-front so earlier offsets within each field stay valid.
    let mut steps = Vec::new();
    for m in matches.into_iter().rev() {
        match m.field {
            SearchField::Text
            | SearchField::CodeSource
            | SearchField::EquationSource
            | SearchField::DiagramSource => {
                steps.push(Step::ReplaceText {
                    node_id: m.node_id,
                    start: m.start,
                    removed_len: m.length,
                    text: replacement.to_string(),
                });
            }
            SearchField::TableCell { row, col, .. } => {
                steps.push(Step::TableEdit {
                    table_id: m.node_id,
                    op: TableStep::SetCellText {
                        row,
                        col,
                        start: m.start,
                        removed_len: m.length,
                        text: replacement.to_string(),
                    },
                });
            }
            _ => {}
        }
    }
    Ok(steps)
}
