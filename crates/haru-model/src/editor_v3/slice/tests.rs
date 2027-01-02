use super::*;
use crate::editor_v3::Affinity;

fn point(id: &str, offset: usize) -> TextPoint {
    TextPoint {
        node_id: NodeId::new(id),
        offset,
        affinity: Affinity::Downstream,
    }
}
fn range(a: &str, start: usize, b: &str, end: usize) -> Selection {
    Selection::Text {
        anchor: point(a, start),
        head: point(b, end),
    }
}
fn node(id: &str, kind: NodeKind) -> Node {
    Node {
        id: NodeId::new(id),
        native: None,
        kind,
    }
}
fn snippet(text: &str) -> DocumentSlice {
    DocumentSlice::new(vec![Node::paragraph("source", text)], 1, 1)
}
fn list() -> Node {
    let items = ["zero", "one", "two"]
        .into_iter()
        .map(|id| {
            node(
                &format!("item-{id}"),
                NodeKind::ListItem {
                    checked: None,
                    children: vec![Node::paragraph(id, id)],
                },
            )
        })
        .collect();
    node("list", NodeKind::OrderedList { start: 4, items })
}

#[test]
fn nested_reverse_preserves_depth_ordinals_and_history() {
    let source = DocumentV3::new(vec![node(
        "quote",
        NodeKind::Blockquote {
            attribution: None,
            children: vec![list()],
        },
    )]);
    let backwards = range("two", 2, "one", 1);
    let s = DocumentSlice::try_extract(&source, &backwards)
        .unwrap()
        .unwrap();
    assert_eq!(
        s,
        DocumentSlice::extract(&source, &range("one", 1, "two", 2))
    );
    assert_eq!((s.open_start, s.open_end), (4, 4));
    let NodeKind::OrderedList { start, items } = &s.nodes[0].children().unwrap()[0].kind else {
        panic!()
    };
    assert_eq!((*start, items.len()), (5, 2));
    let mut engine = EditorEngine::new(source.clone()).unwrap();
    engine.selection = range("two", 1, "one", 2);
    let previous = engine.selection.clone();
    let result = s.paste_into(&mut engine).unwrap();
    assert_eq!(
        engine
            .doc
            .find_node(&NodeId::new("one"))
            .unwrap()
            .text_content()
            .unwrap()
            .text,
        "onne"
    );
    let Selection::Text { head, .. } = result.selection else {
        panic!()
    };
    assert_eq!(
        engine
            .doc
            .find_node(&head.node_id)
            .unwrap()
            .text_content()
            .unwrap()
            .text,
        "twwo"
    );
    assert_eq!(result.position_map.map_point(point("two", 3)).offset, 4);
    assert_eq!(engine.undo().unwrap().selection, previous);
    assert_eq!(engine.doc, source);
    engine.selection = Selection::All;
    s.paste_into(&mut engine).unwrap();
    assert!(engine.doc.find_node(&NodeId::new("one")).is_none());
    assert_eq!(engine.doc.nodes.len(), 1);
}

#[test]
fn mixed_open_edges_clip_receiver_marks_and_map_suffix() {
    let mut p = Node::paragraph("p", "a😀b");
    p.text_content_mut().unwrap().marks.push(InlineMark {
        start: 0,
        length: 4,
        kind: MarkKind::Bold,
    });
    let mut e = EditorEngine::new(DocumentV3::new(vec![p])).unwrap();
    assert!(DocumentSlice::try_extract(&e.doc, &range("p", 2, "p", 3)).is_err());
    e.selection = range("p", 3, "p", 1);
    let s = DocumentSlice::new(
        vec![
            Node::paragraph("x", "x"),
            node(
                "pic",
                NodeKind::Drawing {
                    attachment: "resource".into(),
                },
            ),
            Node::paragraph("y", "y"),
        ],
        1,
        1,
    );
    let result = s.paste_into(&mut e).unwrap();
    let first = e.doc.nodes[0].text_content().unwrap();
    let last = e.doc.nodes[2].text_content().unwrap();
    assert_eq!((&*first.text, &*last.text), ("ax", "yb"));
    assert_eq!((first.marks[0].length, last.marks[0].start), (1, 1));
    assert_eq!(
        result.position_map.map_point(point("p", 4)),
        point(&e.doc.nodes[2].id.0, 2)
    );
    assert_eq!(result.selection, Selection::caret(&e.doc.nodes[2].id.0, 1));
}

#[test]
fn invalid_or_denied_slices_leave_no_history() {
    let mut e = EditorEngine::new(DocumentV3::new(vec![Node::paragraph("p", "abc")])).unwrap();
    let mut s = snippet("test");
    s.open_end = usize::MAX;
    assert!(s.paste_into(&mut e).is_err());
    s.open_end = 1;
    s.schema_version = 4;
    assert!(s.paste_into(&mut e).is_err());
    let mut asset = DocumentSlice::new(
        vec![node(
            "asset",
            NodeKind::File {
                attachment: "private".into(),
                title: None,
            },
        )],
        0,
        0,
    );
    assert!(e
        .replace_selection_with_slice(
            &Selection::All,
            &asset,
            SlicePolicy {
                allow_resource: &|_| false,
                ..Default::default()
            }
        )
        .is_err());
    asset.attachments.clear();
    assert!(asset.paste_into(&mut e).is_err());
    e.selection = Selection::caret("missing", 0);
    assert!(snippet("X").paste_into(&mut e).is_err());
    assert!(!e.can_undo());
    assert_eq!(e.revision, 0);
}

#[test]
fn boundaries_and_object_replacement_are_local() {
    let mut e = EditorEngine::new(DocumentV3::new(vec![node(
        "q",
        NodeKind::Blockquote {
            attribution: None,
            children: vec![node("divider", NodeKind::Divider)],
        },
    )]))
    .unwrap();
    for (side, text) in [
        (BoundarySide::Before, "left"),
        (BoundarySide::After, "right"),
    ] {
        e.selection = Selection::Boundary {
            position: DocumentPosition {
                node_id: NodeId::new("divider"),
                side,
            },
        };
        assert!(DocumentSlice::try_extract(&e.doc, &e.selection)
            .unwrap()
            .is_none());
        snippet(text).paste_into(&mut e).unwrap();
    }
    e.selection = Selection::Object {
        id: NodeId::new("divider"),
    };
    snippet("middle").paste_into(&mut e).unwrap();
    let text: Vec<_> = e.doc.nodes[0]
        .children()
        .unwrap()
        .iter()
        .map(|n| n.text_content().unwrap().text.as_str())
        .collect();
    assert_eq!(text, ["left", "middle", "right"]);
}

#[test]
fn code_and_title_fit_literal_text() {
    let mut engine = EditorEngine::new(DocumentV3::new(vec![
        node(
            "code",
            NodeKind::CodeBlock {
                source: "<>".into(),
                language: "rust".into(),
            },
        ),
        Node::paragraph("title", ""),
    ]))
    .unwrap();
    let s = DocumentSlice::new(
        vec![Node::paragraph("a", "hello"), Node::paragraph("b", "world")],
        1,
        1,
    );
    engine.selection = Selection::caret("code", 1);
    s.paste_into(&mut engine).unwrap();
    assert!(
        matches!(&engine.doc.nodes[0].kind,NodeKind::CodeBlock{source,..}if source=="<hello\nworld>")
    );
    engine
        .replace_selection_with_slice(
            &Selection::caret("title", 0),
            &s,
            SlicePolicy {
                single_line: true,
                ..Default::default()
            },
        )
        .unwrap();
    assert_eq!(
        engine.doc.nodes[1].text_content().unwrap().text,
        "hello world"
    );
}

fn table() -> Node {
    let row = |id: &str, text: [&str; 2]| TableRow {
        id: NodeId::new(id),
        cells: text
            .into_iter()
            .enumerate()
            .map(|(i, text)| TableCell {
                id: NodeId::new(format!("{id}{i}")),
                content: TextContent::plain(text),
            })
            .collect(),
    };
    node(
        "t",
        NodeKind::Table {
            columns: ["x", "y"]
                .into_iter()
                .map(|id| TableColumn {
                    id: NodeId::new(id),
                    alignment: TableAlignment::None,
                    width: None,
                })
                .collect(),
            header: row("h", ["foo", "bar"]),
            rows: vec![row("a", ["", "quux"]), row("b", ["hi", "there"])],
        },
    )
}
fn grid(a: &str, b: &str) -> Selection {
    Selection::Cells {
        table: NodeId::new("t"),
        anchor: NodeId::new(a),
        head: NodeId::new(b),
    }
}

#[test]
fn rectangle_preserves_blanks_and_rejects_overflow() {
    let mut e = EditorEngine::new(DocumentV3::new(vec![table()])).unwrap();
    let s = DocumentSlice::extract(&e.doc, &grid("b1", "a0"));
    assert_eq!(s.plain_text().unwrap(), "\tquux\nhi\tthere");
    e.selection = grid("b0", "b0");
    assert!(s.paste_into(&mut e).is_err());
    e.selection = grid("h0", "h0");
    let selection = s.paste_into(&mut e).unwrap().selection;
    assert_eq!(selection, grid("h0", "a1"));
    assert_eq!(
        DocumentSlice::extract(&e.doc, &selection)
            .plain_text()
            .unwrap(),
        s.plain_text().unwrap()
    );
    assert_eq!(e.revision, 1);
}

#[test]
fn repeated_media_rekeys_table_and_inline_occurrences() {
    let mut t = table();
    let NodeKind::Table { header, .. } = &mut t.kind else {
        panic!()
    };
    header.cells[0].content = TextContent {
        text: "\u{fffc}".into(),
        marks: vec![InlineMark {
            start: 0,
            length: 1,
            kind: MarkKind::Object {
                id: "occurrence".into(),
                object: InlineObject::Media {
                    attachment: "asset".into(),
                },
            },
        }],
    };
    let s = DocumentSlice::new(vec![t], 0, 0);
    assert_eq!(s.attachments, ["asset"]);
    let mut e = EditorEngine::new(DocumentV3::new(vec![Node::paragraph("p", "")])).unwrap();
    e.selection = Selection::All;
    s.paste_into(&mut e).unwrap();
    s.paste_into(&mut e).unwrap();
    let ids = e
        .doc
        .nodes
        .iter()
        .map(|n| {
            let NodeKind::Table { header, .. } = &n.kind else {
                panic!()
            };
            let MarkKind::Object { id, .. } = &header.cells[0].content.marks[0].kind else {
                panic!()
            };
            (&header.cells[0].id, id)
        })
        .collect::<Vec<_>>();
    assert_ne!(ids[0].0, ids[1].0);
    assert_ne!(ids[0].1, ids[1].1);
}

#[test]
fn mismatched_depth_keeps_nested_suffix_in_its_list() {
    let mut engine = EditorEngine::new(DocumentV3::new(vec![
        Node::paragraph("start", "abcd"),
        list(),
    ]))
    .unwrap();
    engine.selection = range("one", 1, "start", 2);
    snippet("X").paste_into(&mut engine).unwrap();
    assert_eq!(engine.doc.nodes[0].text_content().unwrap().text, "abX");
    let NodeKind::OrderedList { start, items } = &engine.doc.nodes[1].kind else {
        panic!()
    };
    assert_eq!((*start, items.len()), (5, 2));
    assert_eq!(
        engine
            .doc
            .find_node(&NodeId::new("one"))
            .unwrap()
            .text_content()
            .unwrap()
            .text,
        "ne"
    );
}

#[test]
fn extension_and_invalid_url_never_enter_the_document() {
    let doc = DocumentV3::new(vec![node(
        "unsupported",
        NodeKind::Custom {
            extension_id: "custom".into(),
            schema_version: 1,
            state: serde_json::Value::Null,
            fallback: "text".into(),
        },
    )]);
    assert_eq!(
        DocumentSlice::extract_selection(&doc, &Selection::All).unwrap(),
        SliceExtraction::Unsupported
    );
    let mut s = snippet("unsafe");
    s.nodes[0]
        .text_content_mut()
        .unwrap()
        .marks
        .push(InlineMark {
            start: 0,
            length: 6,
            kind: MarkKind::Link {
                url: "javascript:alert(1)".into(),
                title: None,
            },
        });
    assert!(s.validate().is_err());
}

#[test]
fn large_utf16_edges_keep_inline_occurrences_and_redo_identity() {
    for size in [32767, 32768, 32769] {
        let mut p = Node::paragraph("source", format!("{}😀\u{fffc}", "a".repeat(size - 3)));
        p.text_content_mut().unwrap().marks.push(InlineMark {
            start: size - 1,
            length: 1,
            kind: MarkKind::Object {
                id: "original".into(),
                object: InlineObject::Media {
                    attachment: "asset".into(),
                },
            },
        });
        let mut engine = EditorEngine::new(DocumentV3::new(vec![p])).unwrap();
        let s = DocumentSlice::extract(&engine.doc, &range("source", size, "source", 0));
        engine.selection = Selection::caret("source", size);
        s.paste_into(&mut engine).unwrap();
        let pasted = engine.doc.clone();
        let c = pasted.nodes[0].text_content().unwrap();
        assert_eq!(c.utf16_len(), size * 2);
        let mut offsets = c.marks.iter().map(|m| m.start).collect::<Vec<_>>();
        offsets.sort_unstable();
        assert_eq!(offsets, [size - 1, size * 2 - 1]);
        assert_ne!(c.marks[0].kind, c.marks[1].kind);
        engine.undo().unwrap();
        engine.redo().unwrap();
        assert_eq!(engine.doc, pasted);
    }
}

#[test]
fn prose_paste_keeps_unselected_native_line_break() {
    use crate::editor_v3::v2::{migrate_from_v2, project_to_v2_derived};
    let blocks = serde_json::json!([{
        "id": "p", "kind": "paragraph", "text": "ab\n", "objects": [],
        "marks": [{"kind": "bold", "value": "1", "start": 2, "length": 1}]
    }]);
    let original = migrate_from_v2(&blocks).unwrap();
    let mut e = EditorEngine::new(original.clone()).unwrap();
    e.selection = Selection::caret("p", 1);
    snippet("X").paste_into(&mut e).unwrap();
    let (projected, body) = project_to_v2_derived(&e.doc).unwrap().unwrap();
    assert_eq!(body, "aXb\n");
    assert_eq!(projected[0]["marks"][0]["start"], 3);
    e.undo().unwrap();
    assert_eq!(e.doc, original);

    let two = DocumentSlice::new(
        vec![Node::paragraph("x", "X"), Node::paragraph("y", "Y")],
        1,
        1,
    );
    two.paste_into(&mut e).unwrap();
    let (projected, body) = project_to_v2_derived(&e.doc).unwrap().unwrap();
    assert_eq!(body, "aX\nYb\n");
    assert_eq!(projected[1]["marks"][0]["start"], 2);
    assert_eq!(migrate_from_v2(&projected).unwrap(), e.doc);
}

#[test]
fn whole_document_into_empty_prose_does_not_append_a_blank_line() {
    let mut engine = EditorEngine::new(DocumentV3::new(vec![Node::paragraph("p", "")])).unwrap();
    engine.selection = Selection::caret("p", 0);
    let mut slice = snippet("last");
    slice.open_start = 0;
    slice.open_end = 0;
    slice.paste_into(&mut engine).unwrap();
    assert_eq!(engine.doc.nodes.len(), 1);
    assert_eq!(engine.selection, end_of(&engine.doc.nodes[0]));
}

#[test]
fn unsafe_native_terminator_refuses_paste() {
    let mut slice = snippet("label");
    slice.nodes[0].native = Some(NativeLayout {
        lines: vec![NativeLine {
            id: "source".into(),
            prefix: String::new(),
            marks: vec![],
            terminator: vec![crate::rich::Run {
                kind: "url".into(),
                start: 0,
                length: 1,
                value: "javascript:bad()".into(),
            }],
        }],
    });
    assert!(slice.validate().is_err());
}

#[test]
fn raw_payload_cannot_bypass_resource_manifest() {
    let mut slice = snippet("\u{fffc}");
    slice.nodes[0]
        .text_content_mut()
        .unwrap()
        .marks
        .push(InlineMark {
            start: 0,
            length: 1,
            kind: MarkKind::Native {
                name: "payload".into(),
                value: "resource".into(),
            },
        });
    assert!(slice.validate().is_err());
}
