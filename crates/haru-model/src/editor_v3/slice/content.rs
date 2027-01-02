use super::*;

fn pasted_mark(kind: &MarkKind, engine: &mut EditorEngine) -> MarkKind {
    match kind {
        MarkKind::Object { object, .. } => MarkKind::Object {
            id: engine.allocate_id("object").0,
            object: object.clone(),
        },
        _ => kind.clone(),
    }
}

pub(super) fn rekey_node(cloned: &mut Node, engine: &mut EditorEngine) {
    let previous = cloned.id.clone();
    cloned.id = engine.allocate_id("paste");
    if let Some(native) = &mut cloned.native {
        for line in &mut native.lines {
            line.id = if line.id == previous.0 {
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
                rekey_node(item, engine);
            }
        }
        NodeKind::ListItem { children, .. }
        | NodeKind::Blockquote { children, .. }
        | NodeKind::Callout { children, .. }
        | NodeKind::Section { children } => {
            for child in children.iter_mut() {
                rekey_node(child, engine);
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
                    for mark in &mut cell.content.marks {
                        mark.kind = pasted_mark(&mark.kind, engine);
                    }
                }
            }
        }
        _ => {}
    }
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

pub(super) fn collect_attachments(nodes: &[Node], out: &mut Vec<String>) {
    for n in nodes {
        for content in contents(n) {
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
            } if !out.contains(a) => out.push(a.clone()),
            _ => {}
        }
        if let Some(kids) = n.children() {
            collect_attachments(kids, out);
        }
    }
}

fn contents(n: &Node) -> impl Iterator<Item = &TextContent> {
    let table = match &n.kind {
        NodeKind::Table { header, rows, .. } => Some((header, rows)),
        _ => None,
    };
    n.text_content()
        .into_iter()
        .chain(table.into_iter().flat_map(|(header, rows)| {
            std::iter::once(header)
                .chain(rows)
                .flat_map(|row| row.cells.iter().map(|cell| &cell.content))
        }))
}

pub(super) fn references_allowed(nodes: &[Node], allow: &dyn Fn(&str) -> bool) -> bool {
    nodes.iter().all(|n| {
        !matches!(&n.kind,NodeKind::EntityEmbed{entity_id,..} if !allow(entity_id))
            && contents(n).all(|c| {
                c.marks
                    .iter()
                    .all(|m| !matches!(&m.kind,MarkKind::EntityRef{target} if !allow(target)))
            })
            && n.children()
                .is_none_or(|kids| references_allowed(kids, allow))
    })
}

pub(super) fn path_to(nodes: &[Node], id: &NodeId) -> Result<Vec<usize>> {
    fn find(nodes: &[Node], id: &NodeId, path: &mut Vec<usize>) -> bool {
        for (i, n) in nodes.iter().enumerate() {
            path.push(i);
            if &n.id == id || n.children().is_some_and(|kids| find(kids, id, path)) {
                return true;
            }
            path.pop();
        }
        false
    }
    let mut path = vec![];
    if !find(nodes, id, &mut path) {
        return Err("Missing slice endpoint".into());
    }
    Ok(path)
}

pub(super) fn node_at_mut<'a>(nodes: &'a mut [Node], path: &[usize]) -> &'a mut Node {
    let mut node = &mut nodes[path[0]];
    for &i in &path[1..] {
        node = &mut node.children_mut().unwrap()[i];
    }
    node
}

#[derive(PartialEq, Eq, PartialOrd, Ord)]
pub(super) struct Edge {
    pub path: Vec<usize>,
    pub offset: usize,
}
pub(super) fn ordered(doc: &DocumentV3, a: &TextPoint, b: &TextPoint) -> Result<(Edge, Edge)> {
    let a = Edge {
        path: path_to(&doc.nodes, &a.node_id)?,
        offset: a.offset,
    };
    let b = Edge {
        path: path_to(&doc.nodes, &b.node_id)?,
        offset: b.offset,
    };
    Ok(if a <= b { (a, b) } else { (b, a) })
}

/// Keep the prefix (or suffix) along one edge of a validated range.
pub(super) fn trim(node: &mut Node, path: &[usize], offset: usize, prefix: bool) {
    if let Some((&i, rest)) = path.split_first() {
        if !prefix {
            if let NodeKind::OrderedList { start, .. } = &mut node.kind {
                *start = start.saturating_add(i as u32);
            }
        }
        let kids = node.children_mut().unwrap();
        trim(&mut kids[i], rest, offset, prefix);
        if prefix {
            kids.truncate(i + 1);
        } else {
            kids.drain(..i);
        }
    } else {
        // Keeping the suffix also keeps its line break. Code layout spans
        // multiple lines and cannot be carried across a partial extraction.
        if prefix || node.text_content().is_none() {
            node.native = None;
        }
        let part = |content: &TextContent| {
            if prefix {
                slice_text_content(content, 0, offset)
            } else {
                slice_text_content(content, offset, content.utf16_len())
            }
        };
        if let Some(content) = node.text_content_mut() {
            *content = part(content);
        } else if let NodeKind::CodeBlock { source, .. } = &mut node.kind {
            *source = part(&TextContent::plain(&*source)).text;
        }
    }
}

pub(super) struct Rect {
    pub top: usize,
    pub bottom: usize,
    pub left: usize,
    pub right: usize,
}
impl Rect {
    pub fn height(&self) -> usize {
        self.bottom - self.top + 1
    }
}

pub(super) fn rectangle(node: &Node, anchor: &NodeId, head: &NodeId) -> Result<Rect> {
    let NodeKind::Table { header, rows, .. } = &node.kind else {
        return Err("Expected table".into());
    };
    let locate = |id: &NodeId| {
        std::iter::once(header)
            .chain(rows)
            .enumerate()
            .find_map(|(r, row)| row.cells.iter().position(|c| &c.id == id).map(|c| (r, c)))
    };
    let (r, c) = locate(anchor).ok_or("Missing anchor cell")?;
    let (s, d) = locate(head).ok_or("Missing head cell")?;
    Ok(Rect {
        top: r.min(s),
        bottom: r.max(s),
        left: c.min(d),
        right: c.max(d),
    })
}

pub(super) fn changed_ids(before: &[Node], after: &[Node]) -> (Vec<NodeId>, Vec<NodeId>) {
    use std::collections::BTreeMap;
    fn gather<'a>(nodes: &'a [Node], out: &mut BTreeMap<&'a NodeId, &'a Node>) {
        for n in nodes {
            out.insert(&n.id, n);
            if let Some(kids) = n.children() {
                gather(kids, out);
            }
        }
    }
    let mut a = BTreeMap::new();
    let mut b = BTreeMap::new();
    gather(before, &mut a);
    gather(after, &mut b);
    let changes = b
        .iter()
        .filter_map(|(&id, n)| (a.get(id) != Some(n)).then_some(id.clone()))
        .collect();
    let removed = a
        .keys()
        .filter(|&&id| !b.contains_key(id))
        .map(|&id| id.clone())
        .collect();
    (changes, removed)
}

pub(super) fn has_extension(nodes: &[Node]) -> bool {
    nodes.iter().any(|n| {
        matches!(n.kind, NodeKind::Custom { .. }) || n.children().is_some_and(has_extension)
    })
}

pub(super) fn validate_urls(nodes: &[Node]) -> Result<()> {
    use crate::clipboard::is_safe_url;
    // Occurrences and resource payloads travel only as typed objects. Raw
    // compatibility marks would bypass the manifest and identity allocation.
    let reserved = |name: &str| matches!(name, "payload" | "blockId" | "objectId");
    for node in nodes {
        // Native layout marks are projected independently from semantic marks.
        if let Some(layout) = &node.native {
            for line in &layout.lines {
                for run in line.marks.iter().chain(&line.terminator) {
                    if run.length == 0
                        || run.start.checked_add(run.length).is_none()
                        || reserved(&run.kind)
                    {
                        return Err("Invalid clipboard layout mark".into());
                    }
                    if matches!(run.kind.as_str(), "url" | "image") && !is_safe_url(&run.value) {
                        return Err("Unsafe clipboard layout URL".into());
                    }
                }
            }
        }
        let valid = match &node.kind {
            NodeKind::Bookmark { url, .. } => is_safe_url(url),
            NodeKind::Image {
                source: Some(url), ..
            } => is_safe_url(url),
            _ => true,
        };
        if !valid {
            return Err("Unsafe clipboard source URL".into());
        }
        for c in contents(node) {
            for mark in &c.marks {
                let url = match &mark.kind {
                    MarkKind::Link { url, .. }
                    | MarkKind::Image { source: url }
                    | MarkKind::Object {
                        object: InlineObject::Image { source: url },
                        ..
                    } => url,
                    MarkKind::Native { name, .. } if reserved(name) => {
                        return Err("Reserved clipboard mark".into())
                    }
                    MarkKind::Native { name, value } if name == "url" || name == "image" => value,
                    _ => continue,
                };
                if !is_safe_url(url) {
                    return Err("Unsafe clipboard mark URL".into());
                }
            }
        }
        if let Some(kids) = node.children() {
            validate_urls(kids)?;
        }
    }
    Ok(())
}
