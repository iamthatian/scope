//! Lossless V2 (`richBlocks`) → V3 (`DocumentV3`) migration (V3 Section 50).
//!
//! Preserves all V2 block IDs, object IDs, attachment IDs, table structures,
//! code/equation/diagram sources, and inline formatting marks, while upgrading
//! flat V2 quote/callout, code-fence, and indented-list runs into genuine
//! hierarchical V3 containers.
use super::node::*;
use super::schema::{normalize, validate};
use crate::rich::Run;
use crate::Result;
use serde::Deserialize;
use serde_json::Value;
use std::collections::BTreeMap;

#[derive(Deserialize)]
struct V2Block {
    id: String,
    kind: String,
    text: String,
    #[serde(default)]
    marks: Vec<Run>,
    #[serde(default)]
    objects: Vec<V2Object>,
}

#[derive(Deserialize)]
struct V2Object {
    id: String,
    #[serde(rename = "offset")]
    _offset: usize,
    kind: String,
    #[serde(default)]
    attachment: Option<String>,
    #[serde(default)]
    source: Option<String>,
    #[serde(default)]
    table: Option<V2Table>,
}

#[derive(Deserialize)]
struct V2Table {
    alignments: Vec<String>,
    header: V2TableRow,
    rows: Vec<V2TableRow>,
    #[serde(default)]
    widths: Option<BTreeMap<String, f64>>,
}

#[derive(Deserialize)]
struct V2TableRow {
    cells: Vec<V2TableCell>,
}

#[derive(Deserialize)]
struct V2TableCell {
    text: String,
    #[serde(default)]
    runs: Vec<Run>,
}

/// Migrates a V2 `richBlocks` JSON value (from a Haru entity row) into a validated,
/// normalized `DocumentV3`, preserving V2 block, object, and attachment identities.
pub fn migrate_from_v2(rich_blocks: &Value) -> Result<DocumentV3> {
    let blocks: Vec<V2Block> = serde_json::from_value(rich_blocks.clone())
        .map_err(|e| format!("Invalid V2 richBlocks: {e}"))?;
    let mut nodes: Vec<Node> = Vec::new();
    let mut i = 0;

    while i < blocks.len() {
        let b = &blocks[i];
        match b.kind.as_str() {
            // Contiguous fenced code lines merge into one CodeBlock preserving the first line's ID.
            "code" => {
                let first_id = b.id.clone();
                let lang = b
                    .marks
                    .iter()
                    .find(|m| m.kind == "fence")
                    .map(|m| m.value.clone())
                    .unwrap_or_default();
                let mut lines = Vec::new();
                while i < blocks.len() && blocks[i].kind == "code" {
                    let cur_lang = blocks[i]
                        .marks
                        .iter()
                        .find(|m| m.kind == "fence")
                        .map(|m| m.value.as_str())
                        .unwrap_or("");
                    if !lines.is_empty() && cur_lang != lang.as_str() {
                        break;
                    }
                    lines.push(strip_trailing_nl(&blocks[i].text));
                    i += 1;
                }
                nodes.push(Node {
                    id: NodeId::new(first_id),
                    kind: NodeKind::CodeBlock {
                        language: lang,
                        source: lines.join("\n"),
                    },
                });
            }
            // Contiguous quote/callout lines merge into one Callout or Blockquote container.
            "quote" => {
                let first_id = b.id.clone();
                let quote_val = b
                    .marks
                    .iter()
                    .find(|m| m.kind == "quote")
                    .map(|m| m.value.clone())
                    .unwrap_or_else(|| "1".into());
                let mut children = Vec::new();
                while i < blocks.len() && blocks[i].kind == "quote" {
                    let cur_val = blocks[i]
                        .marks
                        .iter()
                        .find(|m| m.kind == "quote")
                        .map(|m| m.value.as_str())
                        .unwrap_or("1");
                    if !children.is_empty() && cur_val != quote_val.as_str() {
                        break;
                    }
                    let child_id = if children.is_empty() {
                        format!("{}:p0", blocks[i].id)
                    } else {
                        blocks[i].id.clone()
                    };
                    children.push(Node {
                        id: NodeId::new(child_id),
                        kind: NodeKind::Paragraph {
                            content: convert_text(&blocks[i].text, &blocks[i].marks),
                        },
                    });
                    i += 1;
                }
                let kind = if let Some(variant) = CalloutVariant::from_quote_value(&quote_val) {
                    NodeKind::Callout { variant, children }
                } else {
                    NodeKind::Blockquote {
                        attribution: None,
                        children,
                    }
                };
                nodes.push(Node {
                    id: NodeId::new(first_id),
                    kind,
                });
            }
            // Contiguous list lines become a true nested BulletList / OrderedList / Checklist tree.
            "list" => {
                let start_i = i;
                while i < blocks.len() && blocks[i].kind == "list" {
                    i += 1;
                }
                nodes.extend(build_nested_lists(&blocks[start_i..i]));
            }
            "heading" => {
                let level = b
                    .marks
                    .iter()
                    .find(|m| m.kind == "heading")
                    .and_then(|m| m.value.parse::<u8>().ok())
                    .unwrap_or(1)
                    .clamp(1, 6);
                let attrs = b
                    .marks
                    .iter()
                    .find(|m| m.kind == "headingAttrs")
                    .map(|m| m.value.clone());
                nodes.push(Node {
                    id: NodeId::new(&b.id),
                    kind: NodeKind::Heading {
                        level,
                        content: convert_text(&b.text, &b.marks),
                        attrs,
                    },
                });
                i += 1;
            }
            "divider" => {
                nodes.push(Node {
                    id: NodeId::new(&b.id),
                    kind: NodeKind::Divider,
                });
                i += 1;
            }
            "table" => {
                if let Some(obj) = b.objects.first() {
                    if let Some(tbl) = &obj.table {
                        nodes.push(convert_table(&obj.id, tbl));
                        i += 1;
                        continue;
                    }
                }
                nodes.push(Node {
                    id: NodeId::new(&b.id),
                    kind: NodeKind::Paragraph {
                        content: convert_text(&b.text, &b.marks),
                    },
                });
                i += 1;
            }
            "equation" => {
                if let Some(obj) = b.objects.first() {
                    nodes.push(Node {
                        id: NodeId::new(&obj.id),
                        kind: NodeKind::Equation {
                            source: obj.source.clone().unwrap_or_default(),
                            display: true,
                        },
                    });
                }
                i += 1;
            }
            "diagram" => {
                if let Some(obj) = b.objects.first() {
                    let lang = b
                        .marks
                        .iter()
                        .find(|m| m.kind == "fence")
                        .map(|m| m.value.clone())
                        .unwrap_or_else(|| "mermaid".into());
                    nodes.push(Node {
                        id: NodeId::new(&obj.id),
                        kind: NodeKind::Diagram {
                            language: lang,
                            source: obj.source.clone().unwrap_or_default(),
                        },
                    });
                }
                i += 1;
            }
            "media" | "image" => {
                if let Some(obj) = b.objects.first() {
                    let kind = if obj.kind == "image" {
                        NodeKind::Image {
                            attachment: obj.attachment.clone(),
                            source: obj.source.clone(),
                            caption: None,
                            alt: None,
                        }
                    } else {
                        NodeKind::Image {
                            attachment: obj.attachment.clone(),
                            source: obj.source.clone(),
                            caption: None,
                            alt: None,
                        }
                    };
                    nodes.push(Node {
                        id: NodeId::new(&obj.id),
                        kind,
                    });
                }
                i += 1;
            }
            _ => {
                nodes.push(Node {
                    id: NodeId::new(&b.id),
                    kind: NodeKind::Paragraph {
                        content: convert_text(&b.text, &b.marks),
                    },
                });
                i += 1;
            }
        }
    }

    let mut doc = DocumentV3::new(nodes);
    normalize(&mut doc);
    validate(&doc)?;
    Ok(doc)
}

fn strip_trailing_nl(s: &str) -> &str {
    s.strip_suffix('\n').unwrap_or(s)
}

fn convert_text(raw: &str, runs: &[Run]) -> TextContent {
    let text = strip_trailing_nl(raw);
    let max_u16 = text.encode_utf16().count();
    let mut marks = Vec::new();
    for r in runs {
        let start = r.start.min(max_u16);
        let end = (r.start + r.length).min(max_u16);
        if end <= start {
            continue;
        }
        let kind = match r.kind.as_str() {
            "bold" => MarkKind::Bold,
            "italic" => MarkKind::Italic,
            "underline" => MarkKind::Underline,
            "strike" => MarkKind::Strike,
            "code" => MarkKind::Code,
            "highlight" => MarkKind::Highlight {
                color: r.value.clone(),
            },
            "url" => MarkKind::Link {
                url: r.value.clone(),
                title: None,
            },
            "math" => MarkKind::InlineMath {
                value: r.value.clone(),
            },
            "footnote" => MarkKind::Footnote {
                value: r.value.clone(),
            },
            "wiki" => MarkKind::Wiki {
                target: r.value.clone(),
            },
            "term" => MarkKind::Term {
                value: r.value.clone(),
            },
            "definition" => MarkKind::Definition {
                value: r.value.clone(),
            },
            "html" => match r.value.as_str() {
                "sup" => MarkKind::Superscript,
                "sub" => MarkKind::Subscript,
                _ => MarkKind::Html {
                    value: r.value.clone(),
                },
            },
            "image" => MarkKind::Image {
                source: r.value.clone(),
            },
            // Structural block-level marks are promoted into NodeKind, not inline marks.
            _ => continue,
        };
        marks.push(InlineMark {
            start,
            length: end - start,
            kind,
        });
    }
    TextContent {
        text: text.to_string(),
        marks,
    }
}

fn convert_table(obj_id: &str, tbl: &V2Table) -> Node {
    let columns: Vec<TableColumn> = tbl
        .alignments
        .iter()
        .enumerate()
        .map(|(c, code)| TableColumn {
            id: NodeId::new(format!("{obj_id}:col{c}")),
            alignment: TableAlignment::from_code(code).unwrap_or(TableAlignment::None),
            width: tbl
                .widths
                .as_ref()
                .and_then(|w| w.get(&c.to_string()).copied()),
        })
        .collect();
    let convert_row = |row_idx: usize, row: &V2TableRow| TableRow {
        id: NodeId::new(format!("{obj_id}:r{row_idx}")),
        cells: row
            .cells
            .iter()
            .enumerate()
            .map(|(c, cell)| TableCell {
                id: NodeId::new(format!("{obj_id}:r{row_idx}:c{c}")),
                content: convert_text(&cell.text, &cell.runs),
            })
            .collect(),
    };
    Node {
        id: NodeId::new(obj_id),
        kind: NodeKind::Table {
            columns,
            header: convert_row(0, &tbl.header),
            rows: tbl
                .rows
                .iter()
                .enumerate()
                .map(|(idx, r)| convert_row(idx + 1, r))
                .collect(),
        },
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ParsedListStyle {
    Bullet,
    Ordered(u32),
    Checklist(bool),
}

struct ParsedListLine<'a> {
    id: &'a str,
    indent: usize,
    style: ParsedListStyle,
    content: TextContent,
}

fn parse_list_line<'a>(b: &'a V2Block) -> ParsedListLine<'a> {
    let stripped = strip_trailing_nl(&b.text);
    let mut spaces = 0usize;
    let mut byte_pos = 0usize;
    for (i, ch) in stripped.char_indices() {
        match ch {
            ' ' => {
                spaces += 1;
                byte_pos = i + 1;
            }
            '\t' => {
                spaces += 2;
                byte_pos = i + 1;
            }
            _ => break,
        }
    }
    let rest = &stripped[byte_pos..];
    let (style, prefix_bytes) = if let Some(after) = rest.strip_prefix("☐ ") {
        (ParsedListStyle::Checklist(false), rest.len() - after.len())
    } else if let Some(after) = rest.strip_prefix("☑ ") {
        (ParsedListStyle::Checklist(true), rest.len() - after.len())
    } else if let Some(after) = rest.strip_prefix("• ") {
        (ParsedListStyle::Bullet, rest.len() - after.len())
    } else if let Some(after) = rest.strip_prefix("- ").or_else(|| rest.strip_prefix("* ")) {
        (ParsedListStyle::Bullet, rest.len() - after.len())
    } else if let Some((num, after)) = rest.split_once(". ") {
        if let Ok(n) = num.parse::<u32>() {
            (ParsedListStyle::Ordered(n), rest.len() - after.len())
        } else {
            (ParsedListStyle::Bullet, 0)
        }
    } else {
        (ParsedListStyle::Bullet, 0)
    };
    let strip_u16 = stripped[..byte_pos + prefix_bytes].encode_utf16().count();
    let shifted_runs: Vec<Run> = b
        .marks
        .iter()
        .filter_map(|r| {
            let end = r.start + r.length;
            if end <= strip_u16 {
                return None;
            }
            let s = r.start.saturating_sub(strip_u16);
            Some(Run {
                kind: r.kind.clone(),
                start: s,
                length: end - strip_u16 - s,
                value: r.value.clone(),
            })
        })
        .collect();
    ParsedListLine {
        id: &b.id,
        indent: spaces / 2,
        style,
        content: convert_text(&stripped[byte_pos + prefix_bytes..], &shifted_runs),
    }
}

fn build_nested_lists(blocks: &[V2Block]) -> Vec<Node> {
    let parsed: Vec<ParsedListLine<'_>> = blocks.iter().map(parse_list_line).collect();
    let mut cursor = 0;
    build_list_level(&parsed, &mut cursor, parsed[0].indent)
}

fn same_list_family(a: ParsedListStyle, b: ParsedListStyle) -> bool {
    matches!(
        (a, b),
        (ParsedListStyle::Bullet, ParsedListStyle::Bullet)
            | (ParsedListStyle::Ordered(_), ParsedListStyle::Ordered(_))
            | (ParsedListStyle::Checklist(_), ParsedListStyle::Checklist(_))
    )
}

fn build_list_level(lines: &[ParsedListLine<'_>], cursor: &mut usize, base_indent: usize) -> Vec<Node> {
    let mut lists = Vec::new();
    while *cursor < lines.len() && lines[*cursor].indent >= base_indent {
        let style = lines[*cursor].style;
        let list_id = format!("{}:list", lines[*cursor].id);
        let mut items = Vec::new();
        while *cursor < lines.len()
            && lines[*cursor].indent == base_indent
            && same_list_family(lines[*cursor].style, style)
        {
            let line = &lines[*cursor];
            let checked = match line.style {
                ParsedListStyle::Checklist(c) => Some(c),
                _ => None,
            };
            let mut children = vec![Node {
                id: NodeId::new(format!("{}:p", line.id)),
                kind: NodeKind::Paragraph {
                    content: line.content.clone(),
                },
            }];
            *cursor += 1;
            if *cursor < lines.len() && lines[*cursor].indent > base_indent {
                let nested_indent = lines[*cursor].indent;
                children.extend(build_list_level(lines, cursor, nested_indent));
            }
            items.push(Node {
                id: NodeId::new(line.id),
                kind: NodeKind::ListItem { checked, children },
            });
        }
        let kind = match style {
            ParsedListStyle::Bullet => NodeKind::BulletList { items },
            ParsedListStyle::Ordered(start) => NodeKind::OrderedList { start, items },
            ParsedListStyle::Checklist(_) => NodeKind::Checklist { items },
        };
        lists.push(Node {
            id: NodeId::new(list_id),
            kind,
        });
    }
    lists
}
