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
    let all_same_style = !matches!(
        command,
        PrefixCommand::Bullet { force: true }
            | PrefixCommand::Checklist { force: true }
            | PrefixCommand::Ordered { force: true }
            | PrefixCommand::Indent
            | PrefixCommand::Outdent
    ) && parsed.iter().all(|line| {
        line.is_list
            && match (command, line.style) {
                (PrefixCommand::Bullet { .. }, ParsedListStyle::Bullet) => true,
                (PrefixCommand::Checklist { .. }, ParsedListStyle::Checklist(_)) => true,
                (PrefixCommand::Ordered { .. }, ParsedListStyle::Ordered(_)) => true,
                _ => false,
            }
    });
    let mut patches = Vec::with_capacity(parsed.len());
    let mut next_ordered_by_indent: BTreeMap<String, u32> = BTreeMap::new();
    for line in &parsed {
        let remove_marker = all_same_style;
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
                    let entry = next_ordered_by_indent.entry(indent.clone()).or_insert_with(|| {
                        match line.style {
                            ParsedListStyle::Ordered(n) if line.is_list => n,
                            _ => 1,
                        }
                    });
                    let number = *entry;
                    *entry = number.saturating_add(1);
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

/// Flatten every semantic leaf, including when a native editor cannot represent
/// its attributes. An unsupported attachment must not disable body validation
/// for the rest of the document.
pub fn projected_body(doc: &DocumentV3) -> Result<String> {
    validate(doc)?;
    fn append(nodes: &[Node], depth: usize, lines: &mut Vec<String>) {
        for node in nodes {
            let mut blocks = Vec::new();
            if project_nodes(std::slice::from_ref(node), depth, &mut blocks).is_ok() {
                lines.extend(
                    blocks
                        .into_iter()
                        .map(|block| block["text"].as_str().unwrap_or_default().to_owned()),
                );
                continue;
            }
            match &node.kind {
                NodeKind::Paragraph { content } | NodeKind::Heading { content, .. } => {
                    lines.push(content.text.clone())
                }
                NodeKind::CodeBlock { source, .. } => lines.push(source.clone()),
                NodeKind::Blockquote { children, .. }
                | NodeKind::Callout { children, .. }
                | NodeKind::ListItem { children, .. }
                | NodeKind::Section { children } => append(children, depth, lines),
                NodeKind::OrderedList { items, .. }
                | NodeKind::Checklist { items }
                | NodeKind::BulletList { items } => {
                    for (index, item) in items.iter().enumerate() {
                        let NodeKind::ListItem { children, checked } = &item.kind else {
                            continue;
                        };
                        let marker = match &node.kind {
                            NodeKind::Checklist { .. } => if checked == &Some(true) {
                                "☑ "
                            } else {
                                "☐ "
                            }
                            .to_owned(),
                            NodeKind::OrderedList { start, .. } => {
                                format!("{}. ", start.saturating_add(index as u32))
                            }
                            _ => "• ".to_owned(),
                        };
                        let first = lines.len();
                        append(children, depth + 1, lines);
                        if let Some(text) = lines.get_mut(first) {
                            text.insert_str(0, &format!("{}{marker}", "  ".repeat(depth)));
                        }
                    }
                }
                NodeKind::Divider => lines.push("────────────".into()),
                NodeKind::Custom { fallback, .. } => lines.push(fallback.clone()),
                _ => lines.push("\u{fffc}".into()),
            }
        }
    }
    let mut lines = Vec::new();
    append(&doc.nodes, 0, &mut lines);
    Ok(lines.join("\n"))
}

/// Resolve media against the same UTF-16 projection used for the body. Count
/// non-media placeholders too, including equations and inline images.
pub fn projected_embeds(doc: &DocumentV3) -> Result<Vec<Value>> {
    embeds_for_body(doc, &projected_body(doc)?)
}

pub(crate) fn embeds_for_body(doc: &DocumentV3, body: &str) -> Result<Vec<Value>> {
    fn visit<'a>(nodes: &'a [Node], order: &mut Vec<Option<&'a str>>) {
        for node in nodes {
            if let Some(children) = node.children() {
                visit(children, order);
            } else if let Some(content) = node.text_content() {
                let media: BTreeMap<_, _> = content
                    .marks
                    .iter()
                    .filter_map(|mark| {
                        if let MarkKind::Object {
                            object: InlineObject::Media { attachment },
                            ..
                        } = &mark.kind
                        {
                            Some((mark.start, attachment.as_str()))
                        } else {
                            None
                        }
                    })
                    .collect();
                for (offset, unit) in content.text.encode_utf16().enumerate() {
                    if unit == 0xfffc {
                        order.push(media.get(&offset).copied());
                    }
                }
            } else {
                match &node.kind {
                    NodeKind::Image { attachment, .. }
                    | NodeKind::EntityEmbed { attachment, .. } => order.push(attachment.as_deref()),
                    NodeKind::File { attachment, .. }
                    | NodeKind::Video { attachment, .. }
                    | NodeKind::Audio { attachment, .. }
                    | NodeKind::Drawing { attachment } => order.push(Some(attachment.as_str())),
                    NodeKind::CodeBlock { source, .. }
                    | NodeKind::Custom {
                        fallback: source, ..
                    } => order.extend(source.matches('\u{fffc}').map(|_| None)),
                    NodeKind::Divider => (),
                    _ => order.push(None),
                }
            }
        }
    }
    let mut order = vec![];
    visit(&doc.nodes, &mut order);
    let offsets: Vec<_> = body
        .encode_utf16()
        .enumerate()
        .filter_map(|(i, u)| (u == 0xfffc).then_some(i))
        .collect();
    if offsets.len() != order.len() {
        return Err("Object projection mismatch".into());
    }
    Ok(offsets
        .into_iter()
        .zip(order)
        .filter_map(|(offset, id)| id.map(|id| json!({"offset":offset,"id":id})))
        .collect())
}

/// Derives a loss-minimizing V2 block view for native compatibility consumers.
/// V3 remains authoritative and this value is regenerated on every projection.
pub fn project_to_v2(doc: &DocumentV3, expected_body: &str) -> Result<Option<Value>> {
    let Some((blocks, body)) = project_to_v2_derived(doc)? else {
        if projected_body(doc)? != expected_body {
            return Err("V3 semantic document does not match body".into());
        }
        return Ok(None);
    };
    if body != expected_body {
        return Err("V3 native projection does not match body".into());
    }
    Ok(Some(blocks))
}

/// Returns the compatible blocks and their canonical concatenated body when
/// every V3 node and mark has a lossless V2 representation.
pub fn project_to_v2_derived(doc: &DocumentV3) -> Result<Option<(Value, String)>> {
    validate(doc)?;
    let mut blocks = Vec::new();
    if project_nodes(&doc.nodes, 0, &mut blocks).is_err() {
        return Ok(None);
    }
    let mut boundaries = std::collections::HashMap::new();
    fn collect<'a>(
        nodes: &'a [Node],
        map: &mut std::collections::HashMap<&'a str, &'a NativeLine>,
    ) {
        for node in nodes {
            if let Some(meta) = &node.native {
                for line in &meta.lines {
                    if !line.terminator.is_empty() {
                        map.insert(&line.id, line);
                    }
                }
            }
            if let Some(children) = node.children() {
                collect(children, map);
            }
        }
    }
    collect(&doc.nodes, &mut boundaries);
    let last = blocks.len().saturating_sub(1);
    for (index, block) in blocks.iter_mut().enumerate() {
        let has_terminator = block
            .get("id")
            .and_then(Value::as_str)
            .and_then(|id| boundaries.get(id))
            .is_some_and(|line| !line.terminator.is_empty());
        if index != last || has_terminator {
            if let Some(text) = block.get("text").and_then(Value::as_str).map(str::to_owned) {
                if let Some(meta) = block["id"].as_str().and_then(|id| boundaries.get(id)) {
                    let end = text.encode_utf16().count();
                    let marks = block["marks"]
                        .as_array_mut()
                        .ok_or("Missing projected marks")?;
                    for mark in &meta.terminator {
                        if let Some(existing) = marks.iter_mut().find(|m| {
                            m["kind"] == mark.kind
                                && m["value"] == mark.value
                                && m["start"].as_u64().unwrap_or(0)
                                    + m["length"].as_u64().unwrap_or(0)
                                    == end as u64
                        }) {
                            existing["length"] =
                                json!(existing["length"].as_u64().unwrap_or(0) + 1);
                        } else if !marks
                            .iter()
                            .any(|m| m["kind"] == mark.kind && m["start"] == end)
                        {
                            marks.push(
                                json!({"kind":mark.kind,"value":mark.value,"start":end,"length":1}),
                            );
                        }
                    }
                }
                block["text"] = json!(format!("{text}\n"));
            }
        }
    }
    let body: String = blocks.iter().filter_map(|b| b["text"].as_str()).collect();
    Ok(Some((Value::Array(blocks), body)))
}

/// Content-free static reasons a validated V3 document cannot be represented
/// in V2. Categories name semantic structure only and never include values.
pub fn projection_blockers(doc: &DocumentV3) -> Vec<&'static str> {
    fn text(content: &TextContent, out: &mut std::collections::BTreeSet<&'static str>) {
        if content.text.contains('\n') {
            out.insert("textNodeContainsNewline");
        }
        for mark in &content.marks {
            match &mark.kind {
                MarkKind::TextColor { .. } => {
                    out.insert("inlineMark:textColor");
                }
                MarkKind::EntityRef { .. } => {
                    out.insert("inlineMark:entityRef");
                }
                MarkKind::Html { value } if value == "sup" || value == "sub" => {
                    out.insert("inlineMark:htmlSupSub");
                }
                MarkKind::Link { title: Some(_), .. } => {
                    out.insert("inlineMark:linkTitle");
                }
                _ => {}
            }
        }
    }
    fn walk(nodes: &[Node], out: &mut std::collections::BTreeSet<&'static str>) {
        for node in nodes {
            match &node.kind {
                NodeKind::Paragraph { content } => text(content, out),
                NodeKind::Heading {
                    level,
                    content,
                    attrs,
                } => {
                    text(content, out);
                    let edge_marks = node
                        .native
                        .as_ref()
                        .and_then(|layout| layout.lines.first())
                        .map(|line| line.terminator.as_slice())
                        .unwrap_or_default();
                    let has_heading_edge = edge_marks
                        .iter()
                        .any(|mark| mark.kind == "heading" && mark.value == level.to_string());
                    let has_attrs_edge = attrs.as_ref().is_none_or(|attrs| {
                        edge_marks
                            .iter()
                            .any(|mark| mark.kind == "headingAttrs" && &mark.value == attrs)
                    });
                    if content.utf16_len() == 0 && !(has_heading_edge && has_attrs_edge) {
                        out.insert("heading:empty");
                    }
                }
                NodeKind::BulletList { items }
                | NodeKind::OrderedList { items, .. }
                | NodeKind::Checklist { items } => {
                    for item in items {
                        if let NodeKind::ListItem { children, .. } = &item.kind {
                            if children
                                .iter()
                                .filter(|child| child.text_content().is_some())
                                .count()
                                != 1
                                || children.first().and_then(Node::text_content).is_none()
                            {
                                out.insert("listItem:requiresOneLeadingParagraph");
                            }
                            walk(children, out);
                        } else {
                            out.insert("listItem:invalidChild");
                        }
                    }
                }
                NodeKind::ListItem { .. } => {
                    out.insert("node:detachedListItem");
                }
                NodeKind::Blockquote {
                    attribution,
                    children,
                } => {
                    if attribution.is_some() {
                        out.insert("blockquote:attribution");
                    }
                    if children.iter().any(|child| child.text_content().is_none()) {
                        out.insert("blockquote:nestedStructuralContent");
                    }
                    walk(children, out);
                }
                NodeKind::Callout { variant, children } => {
                    if matches!(variant, CalloutVariant::Custom(_)) {
                        out.insert("callout:customVariant");
                    }
                    if children.iter().any(|child| child.text_content().is_none()) {
                        out.insert("callout:nestedStructuralContent");
                    }
                    walk(children, out);
                }
                NodeKind::Section { children } => {
                    if !children
                        .first()
                        .is_some_and(|title| matches!(title.kind, NodeKind::Paragraph { .. }))
                    {
                        out.insert("section:missingTitleParagraph");
                    }
                    walk(children, out);
                }
                NodeKind::CodeBlock { source, .. } => {
                    let lines: Vec<_> = source.split('\n').collect();
                    let missing_final_line = lines.last().is_some_and(|line| line.is_empty())
                        && node.native.as_ref().is_none_or(|layout| {
                            let index = lines.len() - 1;
                            index + 1 >= layout.lines.len()
                                && layout.lines.get(index).is_none_or(|meta| {
                                    !meta.terminator.iter().any(|mark| mark.kind == "fence")
                                })
                        });
                    if missing_final_line {
                        out.insert("codeBlock:emptyFinalFencedLine");
                    }
                }
                NodeKind::Divider => {
                    if node
                        .native
                        .as_ref()
                        .is_none_or(|layout| layout.lines.is_empty())
                    {
                        out.insert("divider:missingNativeIdentity");
                    }
                }
                NodeKind::Table {
                    columns,
                    header,
                    rows,
                } => {
                    if node
                        .native
                        .as_ref()
                        .is_none_or(|layout| layout.lines.is_empty())
                    {
                        out.insert("table:missingNativeIdentity");
                    }
                    if columns.is_empty()
                        || header.cells.len() != columns.len()
                        || rows.iter().any(|row| row.cells.len() != columns.len())
                    {
                        out.insert("table:invalidCellStructure");
                    }
                    for cell in header
                        .cells
                        .iter()
                        .chain(rows.iter().flat_map(|row| &row.cells))
                    {
                        text(&cell.content, out);
                    }
                }
                NodeKind::Image {
                    source: Some(_),
                    attachment: None,
                    alt: None,
                    caption: None,
                }
                | NodeKind::File { title: None, .. }
                | NodeKind::Equation { display: true, .. }
                | NodeKind::Diagram { .. } => {
                    if node
                        .native
                        .as_ref()
                        .is_none_or(|layout| layout.lines.is_empty())
                    {
                        out.insert("object:missingNativeIdentity");
                    }
                }
                NodeKind::Image { .. } => {
                    out.insert("node:imageAttributesOrAttachment");
                }
                NodeKind::File { .. } => {
                    out.insert("node:fileTitle");
                }
                NodeKind::Equation { .. } => {
                    out.insert("node:inlineEquation");
                }
                NodeKind::Video { .. } => {
                    out.insert("node:video");
                }
                NodeKind::Audio { .. } => {
                    out.insert("node:audio");
                }
                NodeKind::Bookmark { .. } => {
                    out.insert("node:bookmark");
                }
                NodeKind::EntityEmbed { .. } => {
                    out.insert("node:entityEmbed");
                }
                NodeKind::Drawing { .. } => {
                    out.insert("node:drawing");
                }
                NodeKind::Custom { .. } => {
                    out.insert("node:customExtension");
                }
            }
        }
    }
    let mut out = std::collections::BTreeSet::new();
    walk(&doc.nodes, &mut out);
    out.into_iter().collect()
}

fn project_nodes(nodes: &[Node], indent: usize, out: &mut Vec<Value>) -> Result<()> {
    project_nodes_at(nodes, indent, 0, out)
}

fn project_nodes_at(
    nodes: &[Node],
    indent: usize,
    section_depth: usize,
    out: &mut Vec<Value>,
) -> Result<()> {
    for node in nodes {
        let out_start = out.len();
        match &node.kind {
            NodeKind::Paragraph { content } => {
                push_text_block(&node.id, "paragraph", content, "", None, out)?;
            }
            NodeKind::Heading {
                level,
                content,
                attrs,
            } => {
                let extra = if content.utf16_len() == 0 {
                    let edge_marks = node
                        .native
                        .as_ref()
                        .and_then(|layout| layout.lines.first())
                        .map(|line| line.terminator.as_slice())
                        .unwrap_or_default();
                    let has_heading_edge = edge_marks
                        .iter()
                        .any(|mark| mark.kind == "heading" && mark.value == level.to_string());
                    let has_attrs_edge = attrs.as_ref().is_none_or(|attrs| {
                        edge_marks
                            .iter()
                            .any(|mark| mark.kind == "headingAttrs" && &mark.value == attrs)
                    });
                    if !has_heading_edge || !has_attrs_edge {
                        return Err("Empty heading marks have no V2 native representation".into());
                    }
                    None
                } else {
                    let mut extra = vec![("heading", level.to_string())];
                    if let Some(attrs) = attrs {
                        extra.push(("headingAttrs", attrs.clone()));
                    }
                    Some(extra)
                };
                if let Some(extra) = extra {
                    push_text_block(&node.id, "heading", content, "", Some(extra), out)?;
                } else {
                    push_text_block(&node.id, "heading", content, "", None, out)?;
                }
            }
            NodeKind::BulletList { items } => {
                project_list(items, indent, '•', 1, section_depth, out)?
            }
            NodeKind::OrderedList { start, items } => {
                project_list(items, indent, '.', *start, section_depth, out)?
            }
            NodeKind::Checklist { items } => {
                project_list(items, indent, '☐', 0, section_depth, out)?
            }
            NodeKind::Section { children } => {
                let Some((title, body)) = children.split_first() else {
                    return Err("Section requires a title paragraph".into());
                };
                let NodeKind::Paragraph { content } = &title.kind else {
                    return Err("Section title must be a paragraph".into());
                };
                let before = out.len();
                push_text_block(&title.id, "section", content, "", None, out)?;
                if out.len() != before + 1 {
                    return Err("Section title must project to one block".into());
                }
                out[before]["section"] = json!({"id": node.id, "depth": section_depth});
                out[before]["section_depth"] = json!(section_depth);
                project_nodes_at(body, indent, section_depth + 1, out)?;
            }
            NodeKind::ListItem { .. } => {
                return Err("Detached list item cannot be represented in V2".into())
            }
            NodeKind::Blockquote {
                attribution,
                children,
            } => {
                if attribution.is_some() {
                    return Err(
                        "V2 native projection cannot preserve blockquote attribution".into(),
                    );
                }
                if children.iter().any(|child| child.text_content().is_none()) {
                    return Err("Nested blockquote content has no lossless V2 projection".into());
                }
                for (index, child) in children.iter().enumerate() {
                    let id = if index == 0 { &node.id } else { &child.id };
                    if let Some(content) = child.text_content() {
                        push_text_block(
                            id,
                            "quote",
                            content,
                            "",
                            Some(vec![("quote", "1".into())]),
                            out,
                        )?;
                    } else {
                        project_nodes_at(std::slice::from_ref(child), indent, section_depth, out)?;
                    }
                }
            }
            NodeKind::Callout { variant, children } => {
                if matches!(variant, CalloutVariant::Custom(_)) {
                    return Err("Custom callout has no lossless V2 projection".into());
                }
                if children.iter().any(|child| child.text_content().is_none()) {
                    return Err("Nested callout content has no lossless V2 projection".into());
                }
                for (index, child) in children.iter().enumerate() {
                    let id = if index == 0 { &node.id } else { &child.id };
                    if let Some(content) = child.text_content() {
                        push_text_block(
                            id,
                            "quote",
                            content,
                            "",
                            Some(vec![("quote", variant.as_quote_value().into())]),
                            out,
                        )?;
                    } else {
                        project_nodes_at(std::slice::from_ref(child), indent, section_depth, out)?;
                    }
                }
            }
            NodeKind::CodeBlock { language, source } => {
                for (index, text) in source.split('\n').enumerate() {
                    let meta = node.native.as_ref().and_then(|m| m.lines.get(index));
                    let id = meta.map(|line| line.id.clone()).unwrap_or_else(|| {
                        if index == 0 {
                            node.id.0.clone()
                        } else {
                            format!("{}:line{index}", node.id.0)
                        }
                    });
                    let mut marks = meta.map(|m| m.marks.clone()).unwrap_or_default();
                    let has_native_fence = marks.iter().any(|mark| mark.kind == "fence");
                    let length = text.encode_utf16().count();
                    if length > 0 {
                        if !has_native_fence {
                            marks.push(Run {
                                kind: "fence".into(),
                                start: 0,
                                length,
                                value: language.clone(),
                            });
                        }
                    } else if !has_native_fence
                        && !meta
                            .is_some_and(|m| m.terminator.iter().any(|mark| mark.kind == "fence"))
                        && node
                            .native
                            .as_ref()
                            .is_some_and(|n| index + 1 < n.lines.len())
                    {
                        marks.push(Run {
                            kind: "fence".into(),
                            start: 0,
                            length: 1,
                            value: language.clone(),
                        });
                    } else {
                        let has_terminator_fence = meta
                            .is_some_and(|m| m.terminator.iter().any(|mark| mark.kind == "fence"));
                        if length == 0 && !has_native_fence && !has_terminator_fence {
                            return Err(
                                "Empty final fenced line has no native representation".into()
                            );
                        }
                    }
                    out.push(json!({"id":id,"kind":"code","text":text,"marks":marks,"objects":[]}));
                }
            }
            NodeKind::Divider => {
                let line = native_line(node)?;
                out.push(json!({"id":node.id,"kind":"divider","text":line.prefix,"marks":line.marks,"objects":[]}));
            }
            NodeKind::Table {
                columns,
                header,
                rows,
            } => {
                let line = native_line(node)?;
                let mut widths = BTreeMap::new();
                for (i, col) in columns.iter().enumerate() {
                    if let Some(width) = col.width {
                        widths.insert(i.to_string(), width);
                    }
                }
                let row = |row: &TableRow| -> Result<Value> {
                    let mut cells = vec![];
                    for cell in &row.cells {
                        let mut blocks = vec![];
                        push_text_block(
                            &cell.id,
                            "paragraph",
                            &cell.content,
                            "",
                            None,
                            &mut blocks,
                        )?;
                        cells.push(json!({"text":cell.content.text,"runs":blocks[0]["marks"]}));
                    }
                    Ok(json!({"cells":cells}))
                };
                let mut table = json!({
                    "alignments": columns.iter().map(|c| c.alignment.as_code()).collect::<Vec<_>>(),
                    "header": row(header)?, "rows":rows.iter().map(row).collect::<Result<Vec<_>>>()?
                });
                if !widths.is_empty() {
                    table["widths"] = json!(widths);
                }
                push_object(
                    node,
                    line,
                    "table",
                    json!({"kind":"table","table":table}),
                    out,
                );
            }
            NodeKind::Image {
                source: Some(source),
                attachment: None,
                alt: None,
                caption: None,
            } => push_object(
                node,
                native_line(node)?,
                "media",
                json!({"kind":"image","source":source}),
                out,
            ),
            NodeKind::File {
                attachment,
                title: None,
            } => push_object(
                node,
                native_line(node)?,
                "media",
                json!({"kind":"media","attachment":attachment}),
                out,
            ),
            NodeKind::Equation {
                source,
                display: true,
            } => push_object(
                node,
                native_line(node)?,
                "equation",
                json!({"kind":"equation","source":source}),
                out,
            ),
            NodeKind::Diagram { source, .. } => push_object(
                node,
                native_line(node)?,
                "diagram",
                json!({"kind":"diagram","source":source}),
                out,
            ),
            _ => return Err("This V3 node has no lossless V2 native projection".into()),
        }
        if section_depth > 0 && !matches!(node.kind, NodeKind::Section { .. }) {
            for block in &mut out[out_start..] {
                block["section_depth"] = json!(section_depth);
            }
        }
    }
    Ok(())
}

fn native_line(node: &Node) -> Result<&NativeLine> {
    node.native
        .as_ref()
        .and_then(|m| m.lines.first())
        .ok_or_else(|| "Missing native object identity".into())
}

fn push_object(node: &Node, line: &NativeLine, kind: &str, mut obj: Value, out: &mut Vec<Value>) {
    obj["id"] = json!(node.id);
    obj["offset"] = json!(0);
    out.push(
        json!({"id":line.id,"kind":kind,"text":"\u{fffc}","marks":line.marks,"objects":[obj]}),
    );
}

fn project_list(
    items: &[Node],
    indent: usize,
    marker: char,
    start: u32,
    section_depth: usize,
    out: &mut Vec<Value>,
) -> Result<()> {
    for (index, item) in items.iter().enumerate() {
        if let NodeKind::ListItem { checked, children } = &item.kind {
            if children
                .iter()
                .filter(|child| child.text_content().is_some())
                .count()
                != 1
                || children.first().and_then(Node::text_content).is_none()
            {
                return Err(
                    "V2 native projection needs one leading paragraph per list item".into(),
                );
            }
            for child in children {
                match &child.kind {
                    NodeKind::Paragraph { content } => {
                        let source = native_line(item).ok().map(|l| parse_prefix(&l.prefix));
                        let indentation = source
                            .as_ref()
                            .map(|s| s.indent.clone())
                            .unwrap_or_else(|| "  ".repeat(indent));
                        let prefix = match marker {
                            '☐' => {
                                if checked.unwrap_or(false) {
                                    format!("{indentation}☑ ")
                                } else {
                                    format!("{indentation}☐ ")
                                }
                            }
                            '.' => {
                                let n = start.saturating_add(index as u32);
                                let width = source
                                    .as_ref()
                                    .map(|p| p.marker.len().saturating_sub(2))
                                    .unwrap_or(0);
                                format!("{indentation}{n:0width$}. ")
                            }
                            _ => match source.as_ref().map(|s| s.marker.as_str()) {
                                Some("- " | "* ") => {
                                    format!("{indentation}{}", source.as_ref().unwrap().marker)
                                }
                                _ => format!("{indentation}• "),
                            },
                        };
                        push_text_block(&item.id, "list", content, &prefix, None, out)?;
                        if let Some(line) = item.native.as_ref().and_then(|m| m.lines.first()) {
                            let marks = out.last_mut().unwrap()["marks"].as_array_mut().unwrap();
                            for run in &line.marks {
                                let mut prefix_mark = run.clone();
                                prefix_mark.length = run
                                    .length
                                    .min(prefix.encode_utf16().count().saturating_sub(run.start));
                                if prefix_mark.length > 0 {
                                    if let Some(next) = marks.iter_mut().find(|m| {
                                        m["kind"] == run.kind
                                            && m["value"] == run.value
                                            && m["start"] == run.start + prefix_mark.length
                                    }) {
                                        next["start"] = json!(run.start);
                                        next["length"] = json!(
                                            next["length"].as_u64().unwrap()
                                                + prefix_mark.length as u64
                                        );
                                    } else {
                                        marks.push(serde_json::to_value(prefix_mark)?);
                                    }
                                }
                            }
                        }
                    }
                    _ => project_nodes_at(
                        std::slice::from_ref(child),
                        indent + 1,
                        section_depth,
                        out,
                    )?,
                }
            }
        } else {
            return Err("Invalid V3 list item".into());
        }
    }
    Ok(())
}

fn push_text_block(
    id: &NodeId,
    kind: &str,
    content: &TextContent,
    prefix: &str,
    extra: Option<Vec<(&str, String)>>,
    out: &mut Vec<Value>,
) -> Result<()> {
    if content.text.contains('\n') {
        return Err("V2 native projection requires one line per semantic text node".into());
    }
    let offset = prefix.encode_utf16().count();
    let mut objects = Vec::new();
    let mut marks: Vec<Value> = content
        .marks
        .iter()
        .filter_map(|mark| {
            let (kind, value) = match &mark.kind {
                MarkKind::Bold => ("bold", "1".into()),
                MarkKind::Italic => ("italic", "1".into()),
                MarkKind::Underline => ("underline", "1".into()),
                MarkKind::Strike => ("strike", "1".into()),
                MarkKind::Code => ("code", "1".into()),
                MarkKind::Highlight { color } => ("highlight", color.clone()),
                MarkKind::TextColor { color } => ("html", format!("color:{color}")),
                MarkKind::Link { url, title } if title.is_none() => ("url", url.clone()),
                MarkKind::EntityRef { target } => ("url", target.clone()),
                MarkKind::Superscript => ("html", "sup".into()),
                MarkKind::Subscript => ("html", "sub".into()),
                MarkKind::InlineMath { value } => ("math", value.clone()),
                MarkKind::Footnote { value } => ("footnote", value.clone()),
                MarkKind::Wiki { target } => ("wiki", target.clone()),
                MarkKind::Term { value } => ("term", value.clone()),
                MarkKind::Definition { value } => ("definition", value.clone()),
                MarkKind::Html { value } => ("html", value.clone()),
                MarkKind::Image { source } => ("image", source.clone()),
                MarkKind::Native { name, value } => (name.as_str(), value.clone()),
                MarkKind::Object { id, object } => {
                    let mut obj = json!(object);
                    obj["id"] = json!(id);
                    obj["offset"] = json!(mark.start + offset);
                    objects.push(obj);
                    return None;
                }
                MarkKind::Link { .. } => return None,
            };
            Some(
                json!({"kind":kind,"start":mark.start + offset,"length":mark.length,"value":value}),
            )
        })
        .collect();
    if let Some(extra) = extra {
        for (mark_kind, value) in extra {
            if matches!(mark_kind, "heading" | "headingAttrs" | "quote") {
                marks.push(json!({"kind":mark_kind,"start":0,"length":content.utf16_len() + offset,"value":value}));
            }
        }
    }
    if content.marks.iter().any(|mark| match &mark.kind {
        MarkKind::TextColor { .. } | MarkKind::EntityRef { .. } => true,
        MarkKind::Html { value } => value == "sup" || value == "sub",
        _ => false,
    }) {
        return Err("V2 native projection cannot preserve this inline mark".into());
    }
    let text = format!("{prefix}{}", content.text);
    if content
        .marks
        .iter()
        .any(|mark| matches!(mark.kind, MarkKind::Link { title: Some(_), .. }))
    {
        return Err("V2 native projection cannot preserve link titles".into());
    }
    objects.sort_by_key(|obj| obj["offset"].as_u64());
    out.push(json!({"id":id.0,"kind":kind,"text":text,"marks":marks,"objects":objects}));
    Ok(())
}

fn outdented(indent: &str) -> String {
    if let Some(prefix) = indent.strip_suffix('\t') {
        prefix.to_owned()
    } else {
        let spaces = indent.chars().rev().take_while(|ch| *ch == ' ').count();
        indent
            .chars()
            .take(indent.chars().count().saturating_sub(spaces.min(2)))
            .collect()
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
        (
            ParsedListStyle::Checklist(false),
            &rest[..rest.len() - after.len()],
        )
    } else if let Some(after) = rest.strip_prefix("☑ ") {
        (
            ParsedListStyle::Checklist(true),
            &rest[..rest.len() - after.len()],
        )
    } else if let Some(after) = rest.strip_prefix("• ") {
        (ParsedListStyle::Bullet, &rest[..rest.len() - after.len()])
    } else if let Some(after) = rest.strip_prefix("- ").or_else(|| rest.strip_prefix("* ")) {
        (ParsedListStyle::Bullet, &rest[..rest.len() - after.len()])
    } else if let Some((num, after)) = rest.split_once(". ") {
        match num.parse::<u32>() {
            Ok(n) => (
                ParsedListStyle::Ordered(n),
                &rest[..rest.len() - after.len()],
            ),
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
struct V2Section {
    id: String,
    depth: usize,
}

#[derive(Deserialize)]
struct V2Object {
    id: String,
    #[serde(rename = "offset")]
    offset: usize,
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
///
/// Section title blocks carry `"kind":"section"` and `"section":{"id","depth"}`.
/// They form a lossless projection of V3 `Section` containers; blocks without
/// that metadata keep the historical flat migration path unchanged.
pub fn migrate_from_v2(rich_blocks: &Value) -> Result<DocumentV3> {
    let values = rich_blocks
        .as_array()
        .ok_or("Invalid V2 richBlocks: expected an array")?;
    let mut has_sections = false;
    for block in values {
        let kind = block.get("kind").and_then(Value::as_str).unwrap_or("");
        let section = block.get("section");
        if (kind == "section") != section.is_some() {
            return Err("Malformed section block metadata".into());
        }
        if kind == "section" {
            has_sections = true;
        }
    }
    if has_sections {
        migrate_section_blocks(values)
    } else {
        migrate_from_v2_flat(rich_blocks)
    }
}

fn migrate_section_blocks(blocks: &[Value]) -> Result<DocumentV3> {
    fn push(
        stack: &mut Vec<(String, usize, Vec<Node>)>,
        roots: &mut Vec<Node>,
        node: Node,
    ) {
        match stack.last_mut() {
            Some(frame) => frame.2.push(node),
            None => roots.push(node),
        }
    }
    fn flush(
        blocks: &[Value],
        range: std::ops::Range<usize>,
        stack: &mut Vec<(String, usize, Vec<Node>)>,
        roots: &mut Vec<Node>,
    ) -> Result<()> {
        if range.is_empty() {
            return Ok(());
        }
        let migrated = migrate_from_v2_flat(&Value::Array(blocks[range].to_vec()))?;
        for node in migrated.nodes {
            push(stack, roots, node);
        }
        Ok(())
    }
    let mut stack: Vec<(String, usize, Vec<Node>)> = Vec::new();
    let mut roots: Vec<Node> = Vec::new();
    let mut run_start = 0usize;
    let mut index = 0usize;
    let depth_of = |block: &Value| -> Result<usize> {
        block.get("section_depth").map_or(Ok(0), |value| {
            value
                .as_u64()
                .map(|depth| depth as usize)
                .ok_or_else(|| "Invalid section depth".into())
        })
    };
    while index < blocks.len() {
        let block = &blocks[index];
        let is_title = block.get("kind").and_then(Value::as_str) == Some("section");
        let depth = depth_of(block)?;
        if is_title || depth != stack.len() {
            flush(blocks, run_start..index, &mut stack, &mut roots)?;
            while stack.len() > depth {
                let (id, _depth, children) = stack.pop().expect("stack is non-empty");
                let section = Node {
                    native: None,
                    id: NodeId::new(id),
                    kind: NodeKind::Section { children },
                };
                push(&mut stack, &mut roots, section);
            }
            if stack.len() != depth {
                return Err("Section nesting depth skips a parent section".into());
            }
            if is_title {
                let meta: V2Section = serde_json::from_value(
                    block
                        .get("section")
                        .cloned()
                        .ok_or("Missing section metadata")?,
                )
                .map_err(|e| format!("Invalid section metadata: {e}"))?;
                if meta.id.is_empty() {
                    return Err("Invalid section identity".into());
                }
                if meta.depth != depth {
                    return Err("Section depth mismatch".into());
                }
                let mut title = block.clone();
                title["kind"] = json!("paragraph");
                if let Some(object) = title.as_object_mut() {
                    object.remove("section");
                }
                let migrated = migrate_from_v2_flat(&Value::Array(vec![title]))?;
                if migrated.nodes.len() != 1 {
                    return Err("Section title must project to one paragraph".into());
                }
                stack.push((meta.id, meta.depth, migrated.nodes));
                run_start = index + 1;
            } else {
                run_start = index;
            }
        }
        index += 1;
    }
    flush(blocks, run_start..blocks.len(), &mut stack, &mut roots)?;
    while let Some((id, _depth, children)) = stack.pop() {
        let section = Node {
            native: None,
            id: NodeId::new(id),
            kind: NodeKind::Section { children },
        };
        push(&mut stack, &mut roots, section);
    }
    let mut doc = DocumentV3::new(roots);
    validate(&doc)?;
    normalize(&mut doc);
    validate(&doc)?;
    Ok(doc)
}

fn migrate_from_v2_flat(rich_blocks: &Value) -> Result<DocumentV3> {
    let blocks: Vec<V2Block> = serde_json::from_value(rich_blocks.clone())
        .map_err(|e| format!("Invalid V2 richBlocks: {e}"))?;
    let mut ids = std::collections::HashSet::new();
    for block in &blocks {
        if !ids.insert(&block.id) || block.id.is_empty() {
            return Err("Duplicate or empty block identity".into());
        }
        check_runs(&block.text, &block.marks)?;
        if block.kind == "list" {
            let parsed = parse_prefix(&block.text);
            if !parsed.is_list || parsed.indent.len() > 120 {
                return Err("Invalid list prefix or excessive indentation".into());
            }
        }
        if !matches!(
            block.kind.as_str(),
            "paragraph"
                | "heading"
                | "quote"
                | "code"
                | "list"
                | "divider"
                | "table"
                | "media"
                | "image"
                | "diagram"
                | "equation"
        ) {
            return Err("Unknown native block".into());
        }
        let mut positions = std::collections::HashSet::new();
        for obj in &block.objects {
            if obj.id.is_empty()
                || !ids.insert(&obj.id)
                || !positions.insert(obj.offset)
                || block.text.encode_utf16().nth(obj.offset) != Some(0xfffc)
            {
                return Err("Invalid object identity or position".into());
            }
            match obj.kind.as_str() {
                "table" if block.kind == "table" && obj.table.is_some() => (),
                "media" if obj.attachment.as_ref().is_some_and(|id| !id.is_empty()) => (),
                "image" | "equation" | "diagram" if obj.source.is_some() => (),
                _ => return Err("Invalid or unsupported embedded object".into()),
            }
        }
        if matches!(
            block.kind.as_str(),
            "media" | "image" | "equation" | "diagram" | "table"
        ) {
            if block.objects.len() != 1 {
                return Err("Standalone block must contain exactly one object".into());
            }
            if strip_trailing_nl(&block.text) != "\u{fffc}" {
                return Err("Standalone object text mismatch".into());
            }
        }
        if !block.objects.is_empty() && matches!(block.kind.as_str(), "code" | "divider") {
            return Err("Cannot discard objects in code or divider".into());
        }
    }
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
                let begin = i;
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
                    native: Some(NativeLayout {
                        lines: blocks[begin..i]
                            .iter()
                            .map(|b| NativeLine {
                                terminator: vec![],
                                id: b.id.clone(),
                                prefix: String::new(),
                                marks: b.marks.clone(),
                            })
                            .collect(),
                    }),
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
                        native: None,
                        id: NodeId::new(child_id),
                        kind: NodeKind::Paragraph {
                            content: block_text(&blocks[i], 0),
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
                    native: None,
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
                    native: None,
                    id: NodeId::new(&b.id),
                    kind: NodeKind::Heading {
                        level,
                        content: block_text(b, 0),
                        attrs,
                    },
                });
                i += 1;
            }
            "divider" => {
                nodes.push(Node {
                    native: Some(layout(b, strip_trailing_nl(&b.text))),
                    id: NodeId::new(&b.id),
                    kind: NodeKind::Divider,
                });
                i += 1;
            }
            "table" | "equation" | "diagram" | "media" | "image" => {
                let obj = &b.objects[0];
                let kind = match obj.kind.as_str() {
                    "table" => {
                        let table = obj.table.as_ref().ok_or("Missing table")?;
                        if table
                            .alignments
                            .iter()
                            .any(|a| TableAlignment::from_code(a).is_none())
                        {
                            return Err("Invalid table alignment".into());
                        }
                        for row in std::iter::once(&table.header).chain(&table.rows) {
                            for cell in &row.cells {
                                check_runs(&cell.text, &cell.runs)?;
                            }
                        }
                        convert_table(&obj.id, table).kind
                    }
                    "equation" => NodeKind::Equation {
                        source: obj.source.clone().ok_or("Missing equation")?,
                        display: true,
                    },
                    "diagram" => NodeKind::Diagram {
                        language: b
                            .marks
                            .iter()
                            .find(|r| r.kind == "fence")
                            .map(|r| r.value.clone())
                            .unwrap_or_else(|| "mermaid".into()),
                        source: obj.source.clone().ok_or("Missing diagram")?,
                    },
                    "media" => NodeKind::File {
                        attachment: obj.attachment.clone().ok_or("Missing media")?,
                        title: None,
                    },
                    "image" => NodeKind::Image {
                        source: obj.source.clone(),
                        attachment: None,
                        caption: None,
                        alt: None,
                    },
                    _ => return Err("Unsupported object".into()),
                };
                nodes.push(Node {
                    native: Some(layout(b, "")),
                    id: NodeId::new(&obj.id),
                    kind,
                });
                i += 1;
            }
            _ => {
                nodes.push(Node {
                    native: None,
                    id: NodeId::new(&b.id),
                    kind: NodeKind::Paragraph {
                        content: block_text(b, 0),
                    },
                });
                i += 1;
            }
        }
    }

    // Prefix glyphs and line breaks have no semantic text offsets. Keep only
    // their attribute fragments in layout metadata, anchored to those edges.
    let source: std::collections::HashMap<_, _> =
        blocks.iter().map(|b| (b.id.as_str(), b)).collect();
    fn preserve_edges(nodes: &mut [Node], source: &std::collections::HashMap<&str, &V2Block>) {
        for node in nodes {
            if matches!(
                node.kind,
                NodeKind::Paragraph { .. }
                    | NodeKind::Heading { .. }
                    | NodeKind::Blockquote { .. }
                    | NodeKind::Callout { .. }
                    | NodeKind::CodeBlock { .. }
                    | NodeKind::ListItem { .. }
            ) {
                if node.native.is_none()
                    && source.get(node.id.0.as_str()).is_some_and(|b| {
                        b.text.ends_with('\n')
                            && b.marks
                                .iter()
                                .any(|r| r.start + r.length == b.text.encode_utf16().count())
                    })
                {
                    node.native = Some(NativeLayout {
                        lines: vec![NativeLine {
                            id: node.id.0.clone(),
                            prefix: String::new(),
                            marks: vec![],
                            terminator: vec![],
                        }],
                    });
                }
                if let Some(layout) = &mut node.native {
                    for line in &mut layout.lines {
                        let Some(b) = source.get(line.id.as_str()) else {
                            continue;
                        };
                        let end = b.text.encode_utf16().count();
                        let prefix = line.prefix.encode_utf16().count();
                        for mark in &b.marks {
                            if mark.start < prefix {
                                let mut part = mark.clone();
                                part.length = part.length.min(prefix - part.start);
                                line.marks.push(part);
                            }
                            if b.text.ends_with('\n') && mark.start + mark.length == end {
                                let mut part = mark.clone();
                                part.start = 0;
                                part.length = 1;
                                line.terminator.push(part);
                            }
                        }
                        if b.kind == "code" && b.text.ends_with('\n') {
                            line.marks.retain_mut(|r| {
                                r.length = r.length.min((end - 1).saturating_sub(r.start));
                                r.length > 0
                            });
                        }
                    }
                }
            }
            if let Some(children) = node.children_mut() {
                preserve_edges(children, source);
            }
        }
    }
    preserve_edges(&mut nodes, &source);
    let mut doc = DocumentV3::new(nodes);
    validate(&doc)?;
    normalize(&mut doc);
    validate(&doc)?;
    Ok(doc)
}

fn check_runs(text: &str, runs: &[Run]) -> Result<()> {
    let bounds = super::schema::utf16_boundaries(text);
    for run in runs {
        let end = run.start.checked_add(run.length).ok_or("Mark overflow")?;
        if !crate::rich::KINDS.contains(&run.kind.as_str())
            || run.length == 0
            || end >= bounds.len()
            || !bounds[run.start]
            || !bounds[end]
        {
            return Err("Unknown mark or invalid UTF-16 range".into());
        }
    }
    Ok(())
}

fn layout(b: &V2Block, prefix: &str) -> NativeLayout {
    NativeLayout {
        lines: vec![NativeLine {
            terminator: vec![],
            id: b.id.clone(),
            prefix: prefix.into(),
            marks: b.marks.clone(),
        }],
    }
}

fn block_text(b: &V2Block, skipped: usize) -> TextContent {
    let mut content = convert_text(&b.text, &b.marks, &b.kind);
    if skipped > 0 {
        content.text = content.text.chars().skip(skipped).collect();
        content.marks.retain_mut(|m| {
            let end = m.start + m.length;
            m.start = m.start.saturating_sub(skipped);
            m.length = end.saturating_sub(skipped + m.start);
            m.length > 0
        });
    }
    for obj in &b.objects {
        let object = match obj.kind.as_str() {
            "media" => InlineObject::Media {
                attachment: obj.attachment.clone().unwrap(),
            },
            "equation" => InlineObject::Equation {
                source: obj.source.clone().unwrap(),
            },
            "diagram" => InlineObject::Diagram {
                source: obj.source.clone().unwrap(),
            },
            "image" => InlineObject::Image {
                source: obj.source.clone().unwrap(),
            },
            _ => unreachable!("object schema checked before conversion"),
        };
        content.marks.push(InlineMark {
            start: obj.offset.saturating_sub(skipped),
            length: 1,
            kind: MarkKind::Object {
                id: obj.id.clone(),
                object,
            },
        });
    }
    content
}

fn strip_trailing_nl(s: &str) -> &str {
    s.strip_suffix('\n').unwrap_or(s)
}

fn convert_text(raw: &str, runs: &[Run], block_kind: &str) -> TextContent {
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
            // A nested or indented structural span can coexist with a different
            // enclosing block. Only suppress attributes promoted into this node.
            "heading" | "headingAttrs" if block_kind == "heading" => continue,
            "quote" if block_kind == "quote" => continue,
            _ => MarkKind::Native {
                name: r.kind.clone(),
                value: r.value.clone(),
            },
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
                content: convert_text(&cell.text, &cell.runs, "cell"),
            })
            .collect(),
    };
    Node {
        native: None,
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
    prefix: String,
    content: TextContent,
}

fn parse_list_line<'a>(b: &'a V2Block) -> ParsedListLine<'a> {
    let stripped = strip_trailing_nl(&b.text);
    let prefix = parse_prefix(stripped);
    let strip_bytes = prefix.remove.len();
    let strip_u16 = stripped[..strip_bytes].encode_utf16().count();
    ParsedListLine {
        id: &b.id,
        indent: prefix
            .indent
            .chars()
            .map(|ch| if ch == '\t' { 2 } else { 1 })
            .sum::<usize>()
            / 2,
        style: prefix.style,
        prefix: prefix.remove,
        content: block_text(b, strip_u16),
    }
}

fn build_nested_lists(blocks: &[V2Block]) -> Vec<Node> {
    let parsed: Vec<ParsedListLine<'_>> = blocks.iter().map(parse_list_line).collect();
    let mut cursor = 0;
    let mut nodes = vec![];
    while cursor < parsed.len() {
        let indent = parsed[cursor].indent;
        nodes.extend(build_list_level(&parsed, &mut cursor, indent));
    }
    nodes
}

fn same_list_family(a: ParsedListStyle, b: ParsedListStyle) -> bool {
    matches!(
        (a, b),
        (ParsedListStyle::Bullet, ParsedListStyle::Bullet)
            | (ParsedListStyle::Ordered(_), ParsedListStyle::Ordered(_))
            | (ParsedListStyle::Checklist(_), ParsedListStyle::Checklist(_))
    )
}

fn build_list_level(
    lines: &[ParsedListLine<'_>],
    cursor: &mut usize,
    base_indent: usize,
) -> Vec<Node> {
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
            if let (ParsedListStyle::Ordered(start), ParsedListStyle::Ordered(n)) =
                (style, line.style)
            {
                if start.checked_add(items.len() as u32) != Some(n) {
                    break;
                }
            }
            let checked = match line.style {
                ParsedListStyle::Checklist(c) => Some(c),
                _ => None,
            };
            let mut children = vec![Node {
                native: None,
                id: NodeId::new(format!("{}:p", line.id)),
                kind: NodeKind::Paragraph {
                    content: line.content.clone(),
                },
            }];
            *cursor += 1;
            while *cursor < lines.len() && lines[*cursor].indent > base_indent {
                let nested_indent = lines[*cursor].indent;
                children.extend(build_list_level(lines, cursor, nested_indent));
            }
            items.push(Node {
                native: Some(NativeLayout {
                    lines: vec![NativeLine {
                        terminator: vec![],
                        id: line.id.into(),
                        prefix: line.prefix.clone(),
                        marks: vec![],
                    }],
                }),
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
            native: None,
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
    fn projection_blockers_report_static_custom_callout_category() {
        let doc = DocumentV3::new(vec![Node {
            native: None,
            id: NodeId::new("callout"),
            kind: NodeKind::Callout {
                variant: CalloutVariant::Custom("private-value-not-reported".into()),
                children: vec![Node::paragraph("paragraph", "text")],
            },
        }]);
        assert_eq!(projection_blockers(&doc), vec!["callout:customVariant"]);
    }

    #[test]
    fn prefixes_toggle_force_and_preserve_checkbox_state() {
        // Mixed selection makes one range-wide decision: applies checklist to all rows while preserving checked state.
        let lines = vec!["  ☑ done\n".to_owned(), "plain".to_owned()];
        let patches = plan_list_prefixes(&lines, "checklist").unwrap();
        assert_eq!(
            patches[0],
            ListPrefixPatch {
                remove: 4,
                text: "  ☑ ".into()
            }
        );
        assert_eq!(
            patches[1],
            ListPrefixPatch {
                remove: 0,
                text: "☐ ".into()
            }
        );

        // Uniform selection lifts all matching markers together.
        let uniform = vec!["  ☑ done\n".to_owned(), "☐ todo".to_owned()];
        let lifted = plan_list_prefixes(&uniform, "checklist").unwrap();
        assert_eq!(lifted[0].text, "  ");
        assert_eq!(lifted[1].text, "");

        let patches = plan_list_prefixes(&lines, "setChecklist").unwrap();
        assert_eq!(patches[0].text, "  ☑ ");
        assert_eq!(patches[1].text, "☐ ");

        let ordered = plan_list_prefixes(&["item".into(), "item2".into()], "ordered").unwrap();
        assert_eq!(ordered[0].text, "1. ");
        assert_eq!(ordered[1].text, "2. ");

        // Nested ordered conversion tracks independent sibling counts per indent depth.
        let nested = plan_list_prefixes(
            &[
                "• Apples".into(),
                "  • Fuji".into(),
                "  • Gala".into(),
                "• Oranges".into(),
            ],
            "ordered",
        )
        .unwrap();
        assert_eq!(nested[0].text, "1. ");
        assert_eq!(nested[1].text, "  1. ");
        assert_eq!(nested[2].text, "  2. ");
        assert_eq!(nested[3].text, "2. ");
    }

    #[test]
    fn indent_outdent_reject_non_lists_and_keep_full_prefix_semantics() {
        let lines = vec!["  - one".to_owned(), "\t2. two\n".to_owned()];
        let patches = plan_list_prefixes(&lines, "indent").unwrap();
        assert_eq!(
            patches[0],
            ListPrefixPatch {
                remove: 4,
                text: "    - ".into()
            }
        );
        assert_eq!(
            patches[1],
            ListPrefixPatch {
                remove: 4,
                text: "\t  2. ".into()
            }
        );
        let patches = plan_list_prefixes(&lines, "outdent").unwrap();
        assert_eq!(patches[0].text, "- ");
        assert_eq!(patches[1].text, "2. ");
        assert!(plan_list_prefixes(&["- one".into(), "plain".into()], "indent").is_err());
    }
}

#[cfg(test)]
mod cutover_tests {
    use super::*;

    #[test]
    fn empty_headings_keep_heading_level_and_line_terminator() -> Result<()> {
        let fixtures = [json!([
            {"id":"level-two","kind":"heading","text":"\n","marks":[{"kind":"heading","value":"2","start":0,"length":1}],"objects":[]},
            {"id":"after","kind":"paragraph","text":"next","marks":[],"objects":[]}
        ])];
        for blocks in fixtures {
            let body: String = blocks
                .as_array()
                .unwrap()
                .iter()
                .filter_map(|block| block["text"].as_str())
                .collect();
            let mut row = json!({"richVersion":2,"richBlocks":blocks,"body":body});
            crate::rich::upgrade_document(&mut row)?;
            assert_eq!(row["richBlocks"], blocks);
            let doc = migrate_from_v2(&blocks)?;
            assert_eq!(project_to_v2(&doc, &body)?, Some(blocks));
            assert!(!projection_blockers(&doc).contains(&"heading:empty"));
        }
        Ok(())
    }

    #[test]
    fn code_fence_marks_keep_original_ranges_and_line_boundaries() -> Result<()> {
        for length in [3, 7] {
            let blocks = json!([
                {"id":"code","kind":"code","text":"abcdef\n","marks":[{"kind":"fence","value":"swift","start":0,"length":length}],"objects":[]},
                {"id":"after","kind":"paragraph","text":"next","marks":[],"objects":[]}
            ]);
            let mut row = json!({"richVersion":2,"richBlocks":blocks,"body":"abcdef\nnext"});
            crate::rich::upgrade_document(&mut row)?;
            assert_eq!(row["richBlocks"], blocks);
            let doc = migrate_from_v2(&blocks)?;
            assert_eq!(project_to_v2(&doc, "abcdef\nnext")?, Some(blocks));
        }
        Ok(())
    }

    #[test]
    fn list_marks_span_marker_surrogate_pair_and_line_break() -> Result<()> {
        let blocks = json!([
            {"id":"a","kind":"list","text":"☐ 🌱\n","objects":[],
             "marks":[{"kind":"bold","value":"1","start":0,"length":5},
                      {"kind":"italic","value":"1","start":1,"length":1}]},
            {"id":"b","kind":"paragraph","text":"next","objects":[],"marks":[]}
        ]);
        let mut row = json!({"richVersion":2,"richBlocks":blocks,"body":"☐ 🌱\nnext"});
        crate::rich::upgrade_document(&mut row)?;
        assert_eq!(row["richBlocks"], blocks);
        let doc = migrate_from_v2(&blocks)?;
        assert_eq!(project_to_v2_derived(&doc)?.unwrap().0, blocks);
        Ok(())
    }

    #[test]
    fn repeated_conversion_keeps_all_inline_objects_and_original_offsets() -> Result<()> {
        let blocks = json!([
            {"id":"one","kind":"paragraph","text":"🌱\u{fffc} x\u{fffc}\n",
             "marks":[{"kind":"math","value":"tex","start":2,"length":1}],
             "objects":[{"kind":"equation","id":"z","offset":2,"source":"x²"},
                        {"kind":"media","id":"a","offset":5,"attachment":"voice"}]},
            {"id":"two","kind":"list","text":"- \u{fffc}","marks":[],
             "objects":[{"kind":"media","id":"b","offset":2,"attachment":"picture"}]}
        ]);
        let doc = migrate_from_v2(&blocks)?;
        let (projected, body) = project_to_v2_derived(&doc)?.unwrap();
        assert_eq!(projected, blocks);
        assert_eq!(migrate_from_v2(&projected)?, doc);
        assert_eq!(projected_body(&doc)?, body);
        assert_eq!(
            projected_embeds(&doc)?,
            vec![
                json!({"offset":5,"id":"voice"}),
                json!({"offset":9,"id":"picture"})
            ]
        );
        Ok(())
    }

    #[test]
    fn mixed_indent_outdent_and_numbering_are_not_truncated() -> Result<()> {
        let mut blocks = vec![];
        let lines = [
            "  • first\n",
            "• parent\n",
            "    * nested\n",
            "  - next\n",
            "01. item\n",
            "17. final",
        ];
        for (i, text) in lines.iter().enumerate() {
            blocks.push(
                json!({"id":i.to_string(),"kind":"list","text":text,"marks":[],"objects":[]}),
            );
        }
        let doc = migrate_from_v2(&json!(blocks))?;
        assert_eq!(projected_body(&doc)?, lines.concat());
        assert_eq!(project_to_v2_derived(&doc)?.unwrap().0, json!(blocks));
        Ok(())
    }

    #[test]
    fn object_only_leaf_cannot_hide_mismatched_text() {
        let doc = DocumentV3::new(vec![
            Node::paragraph("p", "before"),
            Node {
                native: None,
                id: NodeId::new("eq"),
                kind: NodeKind::Equation {
                    source: "x".into(),
                    display: true,
                },
            },
        ]);
        assert!(project_to_v2(&doc, "wrong\n\u{fffc}").is_err());
        assert!(project_to_v2(&doc, "before\n\u{fffc}").unwrap().is_none());
    }

    #[test]
    fn migration_rejects_unsupported_data_before_changing_the_row() {
        for block in [
            json!({"id":"p","kind":"paragraph","text":"x","marks":[{"kind":"future","value":"y","start":0,"length":1}],"objects":[]}),
            json!({"id":"p","kind":"media","text":"\u{fffc}","marks":[],"objects":[{"kind":"future","id":"o","offset":0}]}),
            json!({"id":"p","kind":"paragraph","text":"🌱","marks":[{"kind":"bold","value":"1","start":1,"length":1}],"objects":[]}),
        ] {
            assert!(migrate_from_v2(&json!([block])).is_err());
            let mut row = json!({"body":block["text"],"richVersion":2,"richBlocks":[block]});
            let before = row.clone();
            assert!(crate::rich::upgrade_document(&mut row).is_err());
            assert_eq!(row, before);
        }
    }
}
