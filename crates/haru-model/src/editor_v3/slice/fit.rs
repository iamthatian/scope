use super::*;

pub(super) fn end_of(node: &Node) -> Selection {
    if let Some(kids) = node.children() {
        return end_of(kids.last().unwrap());
    }
    if let Some(c) = node.text_content() {
        return Selection::caret(&node.id.0, c.utf16_len());
    }
    if let NodeKind::CodeBlock { source, .. } = &node.kind {
        return Selection::caret(&node.id.0, source.encode_utf16().count());
    }
    Selection::Boundary {
        position: DocumentPosition {
            node_id: node.id.clone(),
            side: BoundarySide::After,
        },
    }
}

pub(super) fn insert_at(
    nodes: &mut Vec<Node>,
    id: &NodeId,
    side: Option<BoundarySide>,
    mut fragment: Vec<Node>,
) -> Result<Selection> {
    let path = path_to(nodes, id)?;
    let (&i, parents) = path.split_last().unwrap();
    let target = if parents.is_empty() {
        nodes
    } else {
        let parent = node_at_mut(nodes, parents);
        if is_list(parent) {
            if fragment.len() != 1 || !compatible(parent, &fragment[0]) {
                return Err("Incompatible list boundary".into());
            }
            fragment = std::mem::take(fragment[0].children_mut().unwrap());
        }
        parent.children_mut().unwrap()
    };
    let pos = i + usize::from(side == Some(BoundarySide::After));
    let after = end_of(fragment.last().unwrap());
    target.splice(pos..pos + usize::from(side.is_none()), fragment);
    Ok(after)
}

pub(super) fn fill_cells(
    target: &mut Node,
    anchor: &NodeId,
    head: &NodeId,
    mut nodes: Vec<Node>,
) -> Result<Selection> {
    let rect = rectangle(target, anchor, head)?;
    let NodeKind::Table {
        header,
        rows,
        columns,
    } = &mut target.kind
    else {
        unreachable!()
    };
    let grid: Vec<Vec<TextContent>> =
        if nodes.len() == 1 && matches!(nodes[0].kind, NodeKind::Table { .. }) {
            let NodeKind::Table { header, rows, .. } = nodes.remove(0).kind else {
                unreachable!()
            };
            std::iter::once(header)
                .chain(rows)
                .map(|r| r.cells.into_iter().map(|cell| cell.content).collect())
                .collect()
        } else {
            let mut grid = vec![];
            for n in nodes {
                let c = n.text_content().ok_or("Expected cells or TSV")?;
                if c.text.contains(['\t', '\n']) {
                    if !c.marks.is_empty() {
                        return Err("Unsupported marked TSV".into());
                    }
                    for line in c.text.split('\n') {
                        grid.push(
                            line.trim_end_matches('\r')
                                .split('\t')
                                .map(TextContent::plain)
                                .collect(),
                        );
                    }
                } else {
                    grid.push(vec![c.clone()]);
                }
            }
            grid
        };
    let (height, width) = (grid.len(), grid[0].len());
    // One cell anchors a rectangle. An explicit rectangle must match exactly.
    if grid.iter().any(|r| r.len() != width)
        || rect.top + height > rows.len() + 1
        || rect.left + width > columns.len()
        || (anchor != head && (height != rect.height() || width != rect.right - rect.left + 1))
    {
        return Err("Paste rectangle does not fit table".into());
    }
    let mut last = anchor.clone();
    for (row, source) in std::iter::once(header).chain(rows).skip(rect.top).zip(grid) {
        for (cell, content) in row.cells.iter_mut().skip(rect.left).zip(source) {
            cell.content = content;
            last = cell.id.clone();
        }
    }
    Ok(Selection::Cells {
        table: target.id.clone(),
        anchor: anchor.clone(),
        head: if anchor == head { last } else { head.clone() },
    })
}

fn is_list(n: &Node) -> bool {
    matches!(
        n.kind,
        NodeKind::BulletList { .. } | NodeKind::OrderedList { .. } | NodeKind::Checklist { .. }
    )
}

fn compatible(a: &Node, b: &Node) -> bool {
    match (&a.kind, &b.kind) {
        (NodeKind::Callout { variant: a, .. }, NodeKind::Callout { variant: b, .. }) => a == b,
        (
            NodeKind::Blockquote { attribution: a, .. },
            NodeKind::Blockquote { attribution: b, .. },
        ) => a == b,
        _ => std::mem::discriminant(&a.kind) == std::mem::discriminant(&b.kind),
    }
}

fn append(to: &mut TextContent, from: &TextContent) {
    let offset = to.utf16_len();
    to.text.push_str(&from.text);
    to.marks.extend(from.marks.iter().cloned().map(|mut m| {
        m.start += offset;
        m
    }));
}

// A marked line break belongs to the unselected suffix. Its native line ID
// must follow the paragraph that receives the suffix, including on a split.
fn suffix_layout(suffix: &mut Node, id: &NodeId) -> Option<NativeLayout> {
    let mut layout = suffix.native.take()?;
    for line in &mut layout.lines {
        if line.id == suffix.id.0 {
            line.id = id.0.clone();
        }
    }
    Some(layout)
}

/// Join only the open edges. A closed block never absorbs destination text.
fn splice_prose(
    mut left: Node,
    mut right: Node,
    fragment: &mut DocumentSlice,
    engine: &mut EditorEngine,
) -> (Vec<Node>, Selection) {
    let mut nodes = std::mem::take(&mut fragment.nodes);
    let same = left.id == right.id;
    if same {
        let id = engine.allocate_id("suffix");
        right.native = suffix_layout(&mut right, &id);
        right.id = id;
    }
    if fragment.open_start == 1 && nodes[0].text_content().is_some() {
        append(
            left.text_content_mut().unwrap(),
            nodes[0].text_content().unwrap(),
        );
        nodes[0] = left;
    } else if !left.text_content().unwrap().text.is_empty() {
        nodes.insert(0, left);
    } else if same
        && right.text_content().unwrap().text.is_empty()
        && right.native.is_none()
        && (nodes.last().unwrap().children().is_some()
            || nodes.last().unwrap().text_content().is_some())
    {
        // A closed prose block or container supplies its own trailing position.
        let after = end_of(nodes.last().unwrap());
        return (nodes, after);
    }
    let last = nodes.last_mut().unwrap();
    let after = if fragment.open_end == 1 && last.text_content().is_some() {
        let after = end_of(last);
        last.native = suffix_layout(&mut right, &last.id);
        append(
            last.text_content_mut().unwrap(),
            right.text_content().unwrap(),
        );
        after
    } else {
        let after = Selection::caret(&right.id.0, 0);
        nodes.push(right);
        after
    };
    (nodes, after)
}

pub(super) fn fit_range(
    nodes: &mut Vec<Node>,
    lo: &Edge,
    hi: &Edge,
    fragment: &mut DocumentSlice,
    engine: &mut EditorEngine,
    map: &mut Vec<PositionTransform>,
) -> Result<Selection> {
    let a = node_at_mut(nodes, &lo.path).id.clone();
    let b = node_at_mut(nodes, &hi.path).id.clone();
    if let NodeKind::CodeBlock { source, .. } = &mut node_at_mut(nodes, &lo.path).kind {
        if a != b {
            return Err("Unsupported range across code boundary".into());
        }
        let text = &fragment.nodes[0]
            .text_content()
            .ok_or("Expected literal code")?
            .text;
        let mut units: Vec<_> = source.encode_utf16().collect();
        units.splice(lo.offset..hi.offset, text.encode_utf16());
        *source = String::from_utf16(&units).map_err(|_| "Invalid code offset")?;
        let inserted_len = text.encode_utf16().count();
        map.push(PositionTransform::ReplaceText {
            node_id: a.clone(),
            start: lo.offset,
            removed_len: hi.offset - lo.offset,
            inserted_len,
        });
        return Ok(Selection::caret(a.0, lo.offset + inserted_len));
    }
    let after = fit(
        nodes, &lo.path, &hi.path, lo.offset, hi.offset, fragment, engine,
    )?;
    if let Selection::Text { head, .. } = &after {
        if a == b && a == head.node_id {
            map.push(PositionTransform::ReplaceText {
                node_id: a,
                start: lo.offset,
                removed_len: hi.offset - lo.offset,
                inserted_len: head.offset - lo.offset,
            });
        } else {
            let suffix = if a == b {
                let id = engine.allocate_id("split");
                map.push(PositionTransform::SplitNode {
                    original_id: a,
                    new_id: id.clone(),
                    split_offset: lo.offset,
                });
                id
            } else {
                let len = engine
                    .doc
                    .find_node(&a)
                    .unwrap()
                    .text_content()
                    .unwrap()
                    .utf16_len();
                map.push(PositionTransform::ReplaceText {
                    node_id: a,
                    start: lo.offset,
                    removed_len: len - lo.offset,
                    inserted_len: 0,
                });
                b
            };
            map.push(PositionTransform::ReplaceText {
                node_id: suffix.clone(),
                start: 0,
                removed_len: if lo.path == hi.path {
                    hi.offset - lo.offset
                } else {
                    hi.offset
                },
                inserted_len: 0,
            });
            map.push(PositionTransform::JoinNodes {
                surviving_id: head.node_id.clone(),
                removed_id: suffix,
                join_offset: head.offset,
            });
        }
    }
    Ok(after)
}

fn fit(
    nodes: &mut Vec<Node>,
    a: &[usize],
    b: &[usize],
    lo: usize,
    hi: usize,
    fragment: &mut DocumentSlice,
    engine: &mut EditorEngine,
) -> Result<Selection> {
    let (i, j) = (a[0], b[0]);
    if i == j && a.len() > 1 {
        let parent = &mut nodes[i];
        let matching = fragment.nodes.len() == 1
            && compatible(parent, &fragment.nodes[0])
            && fragment.open_start > 1
            && fragment.open_end > 1;
        if matching {
            fragment.nodes = std::mem::take(fragment.nodes[0].children_mut().unwrap());
            fragment.open_start -= 1;
            fragment.open_end -= 1;
        }
        if is_list(parent) && (a[1] != b[1] || matching && fragment.nodes.len() > 1) {
            return fit_items(parent, &a[1..], &b[1..], lo, hi, fragment, engine);
        }
        return fit(
            parent.children_mut().unwrap(),
            &a[1..],
            &b[1..],
            lo,
            hi,
            fragment,
            engine,
        );
    }
    if a.len() != 1 || b.len() != 1 {
        return fit_branches(nodes, a, b, lo, hi, fragment, false);
    }
    if nodes[i].text_content().is_none() || nodes[j].text_content().is_none() {
        return Err("Unsupported range across code boundary".into());
    }
    let (mut left, mut right) = (nodes[i].clone(), nodes[j].clone());
    trim(&mut left, &[], lo, true);
    trim(&mut right, &[], hi, false);
    let (output, after) = splice_prose(left, right, fragment, engine);
    nodes.splice(i..=j, output);
    Ok(after)
}

fn fit_items(
    parent: &mut Node,
    a: &[usize],
    b: &[usize],
    lo: usize,
    hi: usize,
    fragment: &mut DocumentSlice,
    engine: &mut EditorEngine,
) -> Result<Selection> {
    let matching = matches!(fragment.nodes[0].kind, NodeKind::ListItem { .. });
    let items = parent.children_mut().unwrap();
    if a.len() != 2
        || b.len() != 2
        || matching && (fragment.open_start > 2 || fragment.open_end > 2)
    {
        if a[0] == b[0] {
            return Err("Incompatible nested list depth".into());
        }
        return fit_branches(items, a, b, lo, hi, fragment, matching);
    }
    let (i, j) = (a[0], b[0]);
    let mut left = items[i].clone();
    let mut right = items[j].clone();
    trim(&mut left, &a[1..], lo, true);
    trim(&mut right, &b[1..], hi, false);
    let left_kids = left.children_mut().unwrap();
    let right_kids = right.children_mut().unwrap();
    let mut first = left_kids.pop().unwrap();
    let mut last = right_kids.remove(0);
    if first.text_content().is_none() || last.text_content().is_none() {
        return Err("Unsupported list edge".into());
    }
    if !matching {
        let (output, after) = splice_prose(first, last, fragment, engine);
        left_kids.extend(output);
        left_kids.append(right_kids);
        items.splice(i..=j, [left]);
        return Ok(after);
    }
    let mut inserted = std::mem::take(&mut fragment.nodes);
    let front = inserted[0].children_mut().unwrap();
    let content = front[0]
        .text_content()
        .ok_or("Unsupported nested list edge")?;
    append(first.text_content_mut().unwrap(), content);
    front[0] = first;
    left_kids.append(front);
    inserted[0] = left;
    let back = inserted.last_mut().unwrap().children_mut().unwrap();
    let edge = back.last_mut().unwrap();
    let after = end_of(edge);
    edge.native = suffix_layout(&mut last, &edge.id);
    append(
        edge.text_content_mut()
            .ok_or("Unsupported nested list edge")?,
        last.text_content().unwrap(),
    );
    back.append(right_kids);
    items.splice(i..=j, inserted);
    Ok(after)
}

/// The endpoints are in different branches. Keep each unselected subtree
/// under its own wrappers instead of lifting a nested suffix to the root.
fn fit_branches(
    nodes: &mut Vec<Node>,
    a: &[usize],
    b: &[usize],
    lo: usize,
    hi: usize,
    fragment: &mut DocumentSlice,
    items: bool,
) -> Result<Selection> {
    fn check(mut node: &Node, path: &[usize]) -> Result<()> {
        for &index in path {
            if super::super::schema::spec(&node.kind).isolating {
                return Err("Range crosses isolated container".into());
            }
            node = &node.children().unwrap()[index];
        }
        if node.text_content().is_none() {
            return Err("Range crosses code boundary".into());
        }
        Ok(())
    }
    let (i, j) = (a[0], b[0]);
    check(&nodes[i], &a[1..])?;
    check(&nodes[j], &b[1..])?;
    let after = Selection::caret(&node_at_mut(nodes, b).id.0, 0);
    trim(&mut nodes[i], &a[1..], lo, true);
    trim(&mut nodes[j], &b[1..], hi, false);
    let mut inserted = std::mem::take(&mut fragment.nodes);
    if fragment.open_start == 1 && inserted[0].text_content().is_some() {
        append(
            node_at_mut(nodes, a).text_content_mut().unwrap(),
            inserted.remove(0).text_content().unwrap(),
        );
    }
    if !items && matches!(nodes[i].kind, NodeKind::ListItem { .. }) {
        nodes[i].children_mut().unwrap().append(&mut inserted);
    }
    nodes.splice(i + 1..j, inserted);
    Ok(after)
}
