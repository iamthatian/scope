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
use serde_json::{json, Value};
use std::collections::BTreeMap;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ListPrefixPatch {
    pub remove: usize,
    pub text: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum PrefixCommand {
    Bullet { force: bool },
    Checklist { force: bool },
    Ordered { force: bool },
    Indent,
    Outdent,
}

/// Plans list-prefix edits without mutating text or a document. `remove` counts
/// UTF-16 code units so callers can apply patches to native text storage.
pub fn plan_list_prefixes(lines: &[String], command: &str) -> Result<Vec<ListPrefixPatch>> {
    let command = match command {
        "bullet" => PrefixCommand::Bullet { force: false },
        "checklist" => PrefixCommand::Checklist { force: false },
        "ordered" => PrefixCommand::Ordered { force: false },
        "setBullet" => PrefixCommand::Bullet { force: true },
        "setChecklist" => PrefixCommand::Checklist { force: true },
        "setOrdered" => PrefixCommand::Ordered { force: true },
        "indent" => PrefixCommand::Indent,
        "outdent" => PrefixCommand::Outdent,
        _ => return Err("Unknown list prefix command".into()),
    };
    let parsed: Vec<_> = lines.iter().map(|line| parse_prefix(line)).collect();
    if parsed.is_empty() {
        return Ok(Vec::new());
    }
    if matches!(command, PrefixCommand::Indent | PrefixCommand::Outdent)
        && parsed.iter().any(|line| !line.is_list)
    {
        return Err("Indent and outdent require list items".into());
    }
    let mut patches = Vec::with_capacity(parsed.len());
    for (index, line) in parsed.iter().enumerate() {
        let same_style = match (command, line.style) {
            (PrefixCommand::Bullet { .. }, ParsedListStyle::Bullet) => line.is_list,
            (PrefixCommand::Checklist { .. }, ParsedListStyle::Checklist(_)) => line.is_list,
            (PrefixCommand::Ordered { .. }, ParsedListStyle::Ordered(_)) => line.is_list,
            _ => false,
        };
        let remove_marker = matches!(command, PrefixCommand::Bullet { force: false }
            | PrefixCommand::Checklist { force: false }
            | PrefixCommand::Ordered { force: false }) && same_style;
        let indent = match command {
            PrefixCommand::Indent => format!("{}  ", line.indent),
            PrefixCommand::Outdent => outdented(&line.indent),
            _ => line.indent.clone(),
        };
        let marker = if remove_marker {
            String::new()
        } else {
            match command {
                PrefixCommand::Bullet { .. } => "• ".into(),
                PrefixCommand::Checklist { .. } => {
                    if matches!(line.style, ParsedListStyle::Checklist(true)) && line.is_list {
                        "☑ ".into()
                    } else {
                        "☐ ".into()
                    }
                }
                PrefixCommand::Ordered { .. } => {
                    let number = match line.style {
                        ParsedListStyle::Ordered(n) if line.is_list => n,
                        _ => index as u32 + 1,
                    };
                    format!("{number}. ")
                }
                PrefixCommand::Indent | PrefixCommand::Outdent => line.marker.clone(),
            }
        };
        patches.push(ListPrefixPatch {
            remove: line.remove.encode_utf16().count(),
            text: format!("{indent}{marker}"),
        });
    }
    Ok(patches)
}

/// Derives a loss-minimizing V2 block view for native compatibility consumers.
/// V3 remains authoritative and this value is regenerated on every projection.
pub fn project_to_v2(doc: &DocumentV3, expected_body: &str) -> Result<Option<Value>> {
    let Some((blocks, body)) = project_to_v2_derived(doc)? else {
        return Ok(None);
    };
    if body != expected_body {
        return Err(format!("V3 native projection {:?} does not match body {:?}", body, expected_body).into());
    }
    Ok(Some(blocks))
}

/// Returns the compatible blocks and their canonical concatenated body when
/// every V3 node and mark has a lossless V2 representation.
pub fn project_to_v2_derived(doc: &DocumentV3) -> Result<Option<(Value, String)>> {
    let mut blocks = Vec::new();
    if project_nodes(&doc.nodes, 0, &mut blocks).is_err() {
        return Ok(None);
    }
    let last = blocks.len().saturating_sub(1);
    for (index, block) in blocks.iter_mut().enumerate() {
        if index != last {
            if let Some(text) = block.get("text").and_then(Value::as_str).map(str::to_owned) {
                block["text"] = json!(format!("{text}\n"));
            }
        }
    }
    let body: String = blocks.iter().filter_map(|b| b["text"].as_str()).collect();
    Ok(Some((Value::Array(blocks), body)))
}

fn project_nodes(nodes: &[Node], indent: usize, out: &mut Vec<Value>) -> Result<()> {
    for node in nodes {
        match &node.kind {
            NodeKind::Paragraph { content } => {
                push_text_block(&node.id, "paragraph", content, "", None, out)?;
            }
            NodeKind::Heading { level, content, attrs } => {
                if content.utf16_len() == 0 { return Err("Empty heading cannot be represented in V2".into()); }
                let mut extra = vec![("heading", level.to_string())];
                if let Some(attrs) = attrs { extra.push(("headingAttrs", attrs.clone())); }
                push_text_block(&node.id, "heading", content, "", Some(extra), out)?;
            }
            NodeKind::BulletList { items } => project_list(items, indent, '•', 1, out)?,
            NodeKind::OrderedList { start, items } => project_list(items, indent, '.', *start, out)?,
            NodeKind::Checklist { items } => project_list(items, indent, '☐', 0, out)?,
            NodeKind::ListItem { .. } => return Err("Detached list item cannot be represented in V2".into()),
            NodeKind::Blockquote { attribution, children } => {
                if attribution.is_some() {
                    return Err("V2 native projection cannot preserve blockquote attribution".into());
                }
                if children.iter().any(|child| child.text_content().is_none()) {
                    return Err("Nested blockquote content has no lossless V2 projection".into());
                }
                for child in children {
                    if let Some(content) = child.text_content() {
                        push_text_block(&child.id, "quote", content, "", Some(vec![("quote", "1".into())]), out)?;
                    } else { project_nodes(std::slice::from_ref(child), indent, out)?; }
                }
            }
            NodeKind::Callout { variant, children } => {
                if matches!(variant, CalloutVariant::Custom(_)) {
                    return Err("Custom callout has no lossless V2 projection".into());
                }
                if children.iter().any(|child| child.text_content().is_none()) {
                    return Err("Nested callout content has no lossless V2 projection".into());
                }
                for child in children {
                    if let Some(content) = child.text_content() {
                        push_text_block(&child.id, "quote", content, "", Some(vec![("quote", variant.as_quote_value().into())]), out)?;
                    } else { project_nodes(std::slice::from_ref(child), indent, out)?; }
                }
            }
            NodeKind::CodeBlock { language, source } => {
                if source.contains('\n') || source.is_empty() {
                    return Err("V2 native projection cannot preserve this code block".into());
                }
                out.push(json!({"id":node.id.0,"kind":"code","text":source,"marks":[{"kind":"fence","start":0,"length":source.encode_utf16().count(),"value":language}],"objects":[]}));
            }
            NodeKind::Divider => return Err("V2 native projection cannot preserve divider identity".into()),
            _ => return Err("This V3 node has no lossless V2 native projection".into()),
        }
    }
    Ok(())
}

fn project_list(items: &[Node], indent: usize, marker: char, start: u32, out: &mut Vec<Value>) -> Result<()> {
    for (index, item) in items.iter().enumerate() {
        if let NodeKind::ListItem { checked, children } = &item.kind {
            if children.iter().filter(|child| child.text_content().is_some()).count() != 1
                || children.first().and_then(Node::text_content).is_none()
            {
                return Err("V2 native projection needs one leading paragraph per list item".into());
            }
            for child in children {
                match &child.kind {
                    NodeKind::Paragraph { content } => {
                        let indentation = "  ".repeat(indent);
                        let prefix = match marker {
                            '☐' => if checked.unwrap_or(false) { format!("{indentation}☑ ") } else { format!("{indentation}☐ ") },
                            '.' => format!("{indentation}{}. ", start.saturating_add(index as u32)),
                            _ => format!("{indentation}• "),
                        };
                        push_text_block(&item.id, "list", content, &prefix, None, out)?;
                    }
                    _ => project_nodes(std::slice::from_ref(child), indent + 1, out)?,
                }
            }
        } else { return Err("Invalid V3 list item".into()); }
        }
    Ok(())
}

fn push_text_block(id: &NodeId, kind: &str, content: &TextContent, prefix: &str, extra: Option<Vec<(&str, String)>>, out: &mut Vec<Value>) -> Result<()> {
    if content.text.contains('\n') {
        return Err("V2 native projection requires one line per semantic text node".into());
    }
    let offset = prefix.encode_utf16().count();
    let mut marks: Vec<Value> = content.marks.iter().filter_map(|mark| {
        let (kind, value) = match &mark.kind {
            MarkKind::Bold => ("bold", "1".into()), MarkKind::Italic => ("italic", "1".into()),
            MarkKind::Underline => ("underline", "1".into()), MarkKind::Strike => ("strike", "1".into()),
            MarkKind::Code => ("code", "1".into()), MarkKind::Highlight { color } => ("highlight", color.clone()),
            MarkKind::TextColor { color } => ("html", format!("color:{color}")),
            MarkKind::Link { url, title } if title.is_none() => ("url", url.clone()), MarkKind::EntityRef { target } => ("url", target.clone()),
            MarkKind::Superscript => ("html", "sup".into()), MarkKind::Subscript => ("html", "sub".into()),
            MarkKind::InlineMath { value } => ("math", value.clone()), MarkKind::Footnote { value } => ("footnote", value.clone()),
            MarkKind::Wiki { target } => ("wiki", target.clone()), MarkKind::Term { value } => ("term", value.clone()),
            MarkKind::Definition { value } => ("definition", value.clone()), MarkKind::Html { value } => ("html", value.clone()),
            MarkKind::Image { source } => ("image", source.clone()),
            MarkKind::Link { .. } => return None,
        };
        Some(json!({"kind":kind,"start":mark.start + offset,"length":mark.length,"value":value}))
    }).collect();
    if let Some(extra) = extra {
        for (mark_kind, value) in extra {
            if matches!(mark_kind, "heading" | "headingAttrs" | "quote") {
                marks.push(json!({"kind":mark_kind,"start":0,"length":content.utf16_len() + offset,"value":value}));
            }
        }
    }
    if content.marks.iter().any(|mark| match &mark.kind {
        MarkKind::TextColor { .. } | MarkKind::EntityRef { .. } | MarkKind::Image { .. } => true,
        MarkKind::Html { value } => value == "sup" || value == "sub",
        _ => false,
    }) {
        return Err("V2 native projection cannot preserve this inline mark".into());
    }
    let text = format!("{prefix}{}", content.text);
    if content.marks.iter().any(|mark| matches!(mark.kind, MarkKind::Link { title: Some(_), .. })) {
        return Err("V2 native projection cannot preserve link titles".into());
    }
    out.push(json!({"id":id.0,"kind":kind,"text":text,"marks":marks,"objects":[]}));
    Ok(())
}

fn outdented(indent: &str) -> String {
    if let Some(prefix) = indent.strip_suffix('\t') {
        prefix.to_owned()
    } else {
        let spaces = indent.chars().rev().take_while(|ch| *ch == ' ').count();
        indent.chars().take(indent.chars().count().saturating_sub(spaces.min(2))).collect()
    }
}

struct PrefixLine {
    is_list: bool,
    indent: String,
    marker: String,
    remove: String,
    style: ParsedListStyle,
}

fn parse_prefix(line: &str) -> PrefixLine {
    let content = strip_trailing_nl(line);
    let mut byte_pos = 0;
    for (i, ch) in content.char_indices() {
        if ch == ' ' || ch == '\t' {
            byte_pos = i + ch.len_utf8();
        } else {
            break;
        }
    }
    let indent = &content[..byte_pos];
    let rest = &content[byte_pos..];
    let (style, marker) = if let Some(after) = rest.strip_prefix("☐ ") {
        (ParsedListStyle::Checklist(false), &rest[..rest.len() - after.len()])
    } else if let Some(after) = rest.strip_prefix("☑ ") {
        (ParsedListStyle::Checklist(true), &rest[..rest.len() - after.len()])
    } else if let Some(after) = rest.strip_prefix("• ") {
        (ParsedListStyle::Bullet, &rest[..rest.len() - after.len()])
    } else if let Some(after) = rest.strip_prefix("- ").or_else(|| rest.strip_prefix("* ")) {
        (ParsedListStyle::Bullet, &rest[..rest.len() - after.len()])
    } else if let Some((num, after)) = rest.split_once(". ") {
        match num.parse::<u32>() {
            Ok(n) => (ParsedListStyle::Ordered(n), &rest[..rest.len() - after.len()]),
            Err(_) => (ParsedListStyle::Bullet, ""),
        }
    } else {
        (ParsedListStyle::Bullet, "")
    };
    let is_list = !marker.is_empty();
    PrefixLine {
        is_list,
        indent: indent.to_owned(),
        marker: marker.to_owned(),
        remove: format!("{indent}{marker}"),
        style,
    }
}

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
    let prefix = parse_prefix(stripped);
    let strip_bytes = prefix.remove.len();
    let strip_u16 = stripped[..strip_bytes].encode_utf16().count();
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
        indent: prefix.indent.chars().map(|ch| if ch == '\t' { 2 } else { 1 }).sum::<usize>() / 2,
        style: prefix.style,
        content: convert_text(&stripped[strip_bytes..], &shifted_runs),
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

#[cfg(test)]
mod prefix_tests {
    use super::*;

    #[test]
    fn prefixes_toggle_force_and_preserve_checkbox_state() {
        let lines = vec!["  ☑ done\n".to_owned(), "plain".to_owned()];
        let patches = plan_list_prefixes(&lines, "checklist").unwrap();
        assert_eq!(patches[0], ListPrefixPatch { remove: 4, text: "  ".into() });
        assert_eq!(patches[1], ListPrefixPatch { remove: 0, text: "☐ ".into() });

        let patches = plan_list_prefixes(&lines, "setChecklist").unwrap();
        assert_eq!(patches[0].text, "  ☑ ");
        assert_eq!(patches[1].text, "☐ ");

        let ordered = plan_list_prefixes(&["item".into(), "item2".into()], "ordered").unwrap();
        assert_eq!(ordered[0].text, "1. ");
        assert_eq!(ordered[1].text, "2. ");
    }

    #[test]
    fn indent_outdent_reject_non_lists_and_keep_full_prefix_semantics() {
        let lines = vec!["  - one".to_owned(), "\t2. two\n".to_owned()];
        let patches = plan_list_prefixes(&lines, "indent").unwrap();
        assert_eq!(patches[0], ListPrefixPatch { remove: 4, text: "    - ".into() });
        assert_eq!(patches[1], ListPrefixPatch { remove: 4, text: "\t  2. ".into() });
        let patches = plan_list_prefixes(&lines, "outdent").unwrap();
        assert_eq!(patches[0].text, "- ");
        assert_eq!(patches[1].text, "2. ");
        assert!(plan_list_prefixes(&["- one".into(), "plain".into()], "indent").is_err());
    }
}
