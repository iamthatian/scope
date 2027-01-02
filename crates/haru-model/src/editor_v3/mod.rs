//! Haru Editor V3 — Hierarchical semantic document model, schema validation,
//! deterministic normalization, first-class selection/position mapping,
//! derived Org-mode/Outline-mode hierarchy, and lossless V2→V3 migration.

pub mod command;
pub mod node;
pub mod outline;
pub mod schema;
pub mod search;
pub mod selection;
pub mod slice;
pub mod transaction;
pub mod v2;

pub use command::{execute_command, query_command, CommandState, EditorCommand};
pub use node::{
    CalloutVariant, DocumentV3, InlineMark, InlineObject, MarkKind, NativeLayout, NativeLine, Node,
    NodeId, NodeKind, TableAlignment, TableCell, TableColumn, TableRow, TextContent,
};
pub use outline::{
    apply_outline_command, OutlineCommand, OutlineIndex, OutlineSection, SectionDestination,
};
pub use schema::{
    has_meaningful_content, is_handle_eligible, normalize, spec, validate, EditingRole, MoveUnit,
    NodeSpec, PresentationCapabilities, ReturnPolicy,
};
pub use search::{replace_all, search, SearchField, SearchMatch, SearchOptions};
pub use selection::{
    Affinity, BoundarySide, DocumentPosition, PositionMap, PositionTransform, Selection, TextPoint,
};
pub use slice::DocumentSlice;
pub use transaction::{
    EditorEngine, ListKind, MapResult, MoveAnchor, OutlineStep, Step, StepMap, TableStep,
    Transaction, TransactionOrigin, TransactionResult,
};
pub use v2::migrate_from_v2;

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn semantic_list_wrap_roundtrips_history_selection_and_wire_shape() {
        let mut engine =
            EditorEngine::new(DocumentV3::new(vec![Node::paragraph("p1", "Keep me")])).unwrap();
        let tx = Transaction {
            base_revision: engine.revision,
            steps: vec![Step::WrapInList {
                node_id: NodeId::new("p1"),
                list_id: NodeId::new("list1"),
                item_id: NodeId::new("item1"),
                content_id: NodeId::new("content1"),
                list_kind: ListKind::Checklist,
                start: None,
                checked: false,
            }],
            selection_before: Selection::caret("p1", 0),
            selection_after: Some(Selection::caret("content1", 0)),
            origin: TransactionOrigin::Command,
            history_group: None,
        };
        let wire = serde_json::to_value(&tx.steps[0]).unwrap();
        assert_eq!(wire["step"], "wrapInList");
        assert_eq!(wire["list_kind"], "checklist");
        assert!(serde_json::from_value::<Step>(wire).is_ok());
        let result = engine.dispatch(tx).unwrap();
        assert_eq!(result.selection, Selection::caret("content1", 0));
        assert!(matches!(
            engine.doc.nodes[0].kind,
            NodeKind::Checklist { .. }
        ));
        let undone = engine.undo().unwrap();
        assert_eq!(undone.selection, Selection::caret("p1", 0));
        assert!(matches!(
            engine.doc.nodes[0].kind,
            NodeKind::Paragraph { .. }
        ));
        engine.redo().unwrap();
        assert!(matches!(
            engine.doc.nodes[0].kind,
            NodeKind::Checklist { .. }
        ));
    }

    #[test]
    fn checklist_split_starts_unchecked_and_preserves_utf16_selection() {
        let doc = migrate_from_v2(&json!([
            {"id":"one", "kind":"list", "text":"☑ 🌱hello"}
        ]))
        .unwrap();
        let mut engine = EditorEngine::new(doc.clone()).unwrap();
        let mut tx = Transaction {
            base_revision: 0,
            steps: vec![Step::SplitListItem {
                item_id: NodeId::new("one"),
                offset: 1,
                new_item_id: NodeId::new("two"),
                new_content_id: NodeId::new("two:p"),
            }],
            selection_before: Selection::caret("one:p", 2),
            selection_after: Some(Selection::caret("two:p", 0)),
            origin: TransactionOrigin::NativeTyping,
            history_group: None,
        };
        assert!(engine.dispatch(tx.clone()).is_err());
        assert_eq!(engine.doc, doc);
        if let Step::SplitListItem { offset, .. } = &mut tx.steps[0] {
            *offset = 2;
        }
        let result = engine.dispatch(tx).unwrap();
        assert_eq!(result.selection, Selection::caret("two:p", 0));
        let item = engine.doc.find_node(&NodeId::new("two")).unwrap();
        assert!(matches!(
            item.kind,
            NodeKind::ListItem {
                checked: Some(false),
                ..
            }
        ));
        assert_eq!(
            item.children().unwrap()[0],
            Node::paragraph("two:p", "hello")
        );
        engine.undo().unwrap();
        assert_eq!(engine.doc, doc);
    }

    #[test]
    fn unwrap_middle_item_preserves_siblings_and_undo() {
        let before = migrate_from_v2(&json!([
            {"id":"a", "kind":"list", "text":"1. first\n"},
            {"id":"b", "kind":"list", "text":"2. middle\n"},
            {"id":"c", "kind":"list", "text":"3. last"}
        ]))
        .unwrap();
        let mut engine = EditorEngine::new(before.clone()).unwrap();
        engine
            .dispatch(Transaction {
                base_revision: 0,
                steps: vec![Step::UnwrapListItem {
                    list_id: NodeId::new("a:list"),
                    item_id: NodeId::new("b"),
                }],
                selection_before: Selection::caret("b:p", 0),
                selection_after: None,
                origin: TransactionOrigin::Command,
                history_group: None,
            })
            .unwrap();
        assert_eq!(engine.doc.nodes.len(), 3);
        assert_eq!(engine.doc.nodes[1], Node::paragraph("b:p", "middle"));
        assert!(matches!(
            engine.doc.nodes[2].kind,
            NodeKind::OrderedList { start: 3, .. }
        ));
        engine.undo().unwrap();
        assert_eq!(engine.doc, before);
    }

    #[test]
    fn checking_bullet_item_is_rejected_atomically() {
        let bullet = Node {
            native: None,
            id: NodeId::new("list"),
            kind: NodeKind::BulletList {
                items: vec![Node {
                    native: None,
                    id: NodeId::new("item"),
                    kind: NodeKind::ListItem {
                        checked: None,
                        children: vec![Node::paragraph("content", "x")],
                    },
                }],
            },
        };
        let mut engine = EditorEngine::new(DocumentV3::new(vec![bullet])).unwrap();
        let before = engine.doc.clone();
        let err = engine.dispatch(Transaction {
            base_revision: 0,
            steps: vec![Step::SetListItemChecked {
                item_id: NodeId::new("item"),
                checked: true,
            }],
            selection_before: Selection::caret("content", 0),
            selection_after: None,
            origin: TransactionOrigin::Command,
            history_group: None,
        });
        assert!(err.is_err());
        assert_eq!(engine.doc, before);
        assert_eq!(engine.revision, 0);
    }

    #[test]
    fn v2_to_v3_migration_preserves_identities_and_builds_nested_structure() {
        let v2_blocks = json!([
            { "id": "h-1", "kind": "heading", "text": "Architecture\n", "marks": [{"kind": "heading", "start": 0, "length": 12, "value": "1"}], "objects": [] },
            { "id": "p-1", "kind": "paragraph", "text": "Intro bold text\n", "marks": [{"kind": "bold", "start": 6, "length": 4, "value": "1"}], "objects": [] },
            { "id": "q-1", "kind": "quote", "text": "First callout line\n", "marks": [{"kind": "quote", "start": 0, "length": 19, "value": "NOTE"}], "objects": [] },
            { "id": "q-2", "kind": "quote", "text": "Second callout line\n", "marks": [{"kind": "quote", "start": 0, "length": 20, "value": "NOTE"}], "objects": [] },
            { "id": "l-1", "kind": "list", "text": "• Parent item\n", "marks": [], "objects": [] },
            { "id": "l-2", "kind": "list", "text": "  • Nested child\n", "marks": [], "objects": [] },
            { "id": "c-1", "kind": "code", "text": "let x = 1;\n", "marks": [{"kind": "fence", "start": 0, "length": 11, "value": "rust"}], "objects": [] },
            { "id": "c-2", "kind": "code", "text": "let y = 2;\n", "marks": [{"kind": "fence", "start": 0, "length": 11, "value": "rust"}], "objects": [] },
            { "id": "t-blk", "kind": "table", "text": "\u{fffc}", "marks": [], "objects": [{
                "id": "tbl-99", "offset": 0, "kind": "table",
                "table": {
                    "alignments": ["l", "r"],
                    "header": { "cells": [{"text": "Name", "runs": []}, {"text": "Score", "runs": []}] },
                    "rows": [{ "cells": [{"text": "Haru", "runs": [{"kind": "bold", "start": 0, "length": 4, "value": "1"}]}, {"text": "100", "runs": []}] }]
                }
            }] }
        ]);

        let doc = migrate_from_v2(&v2_blocks).expect("V2->V3 migration must succeed");
        validate(&doc).expect("Migrated V3 doc must pass schema validation");

        // Verify identities & hierarchy
        assert_eq!(doc.nodes[0].id, NodeId::new("h-1"));
        assert_eq!(doc.nodes[1].id, NodeId::new("p-1"));
        assert_eq!(doc.nodes[2].id, NodeId::new("q-1"));
        match &doc.nodes[2].kind {
            NodeKind::Callout { variant, children } => {
                assert_eq!(*variant, CalloutVariant::Note);
                assert_eq!(children.len(), 2);
            }
            other => panic!("Expected Callout, got {other:?}"),
        }
        // Nested BulletList inside ListItem l-1
        match &doc.nodes[3].kind {
            NodeKind::BulletList { items } => {
                assert_eq!(items.len(), 1);
                assert_eq!(items[0].id, NodeId::new("l-1"));
                let NodeKind::ListItem { children, .. } = &items[0].kind else {
                    panic!()
                };
                assert_eq!(
                    children.len(),
                    2,
                    "ListItem should hold paragraph + nested BulletList"
                );
            }
            other => panic!("Expected BulletList, got {other:?}"),
        }
        // Merged CodeBlock
        match &doc.nodes[4].kind {
            NodeKind::CodeBlock { language, source } => {
                assert_eq!(language, "rust");
                assert_eq!(source, "let x = 1;\nlet y = 2;");
            }
            other => panic!("Expected CodeBlock, got {other:?}"),
        }
        // Structured Table preserving object ID "tbl-99"
        assert_eq!(doc.nodes[5].id, NodeId::new("tbl-99"));
    }

    #[test]
    fn outline_promotion_preserves_sibling_ownership_and_relative_depth() {
        // V3 Section 24.1 canonical example:
        // H1 Architecture / H2 Model / H2 Rendering / H3 TextKit / H2 Testing / H1 References
        let mut doc = DocumentV3::new(vec![
            Node::heading("h-arch", 1, "Architecture"),
            Node::heading("h-model", 2, "Model"),
            Node::paragraph("p-model", "Model body"),
            Node::heading("h-rend", 2, "Rendering"),
            Node::heading("h-tk", 3, "TextKit"),
            Node::paragraph("p-tk", "TextKit body"),
            Node::heading("h-test", 2, "Testing"),
            Node::paragraph("p-test", "Testing body"),
            Node::heading("h-ref", 1, "References"),
        ]);

        apply_outline_command(&mut doc, OutlineCommand::Promote(NodeId::new("h-rend")))
            .expect("Promote Rendering must succeed");

        let ids: Vec<&str> = doc.nodes.iter().map(|n| n.id.as_str()).collect();
        assert_eq!(
            ids,
            vec![
                "h-arch", "h-model", "p-model", "h-test", "p-test", "h-rend", "h-tk", "p-tk",
                "h-ref"
            ],
            "Promoting Rendering must lift it after Architecture without capturing Testing"
        );
        // Verify relative depths preserved: Rendering -> H1, TextKit -> H2!
        let idx = OutlineIndex::derive(&doc);
        assert_eq!(idx.section(&NodeId::new("h-rend")).unwrap().level, 1);
        assert_eq!(idx.section(&NodeId::new("h-tk")).unwrap().level, 2);
        assert_eq!(
            idx.section(&NodeId::new("h-test")).unwrap().parent,
            Some(NodeId::new("h-arch"))
        );
    }

    #[test]
    fn outline_rejects_self_nesting_atomically() {
        let mut doc = DocumentV3::new(vec![
            Node::heading("h1", 1, "Parent"),
            Node::heading("h2", 2, "Child"),
        ]);
        let before = doc.clone();
        let err = apply_outline_command(
            &mut doc,
            OutlineCommand::Relocate {
                section: NodeId::new("h1"),
                destination: SectionDestination::LastChildOf(NodeId::new("h2")),
            },
        );
        assert!(err.is_err());
        assert_eq!(
            doc, before,
            "Failed outline command must leave document untouched"
        );
    }

    #[test]
    fn selection_rejects_object_selection_on_ordinary_paragraph_and_mid_surrogate() {
        let doc = DocumentV3::new(vec![
            Node::paragraph("p1", "🌱 hi"),
            Node {
                native: None,
                id: NodeId::new("img1"),
                kind: NodeKind::Image {
                    attachment: Some("att-1".into()),
                    source: None,
                    caption: None,
                    alt: None,
                },
            },
        ]);
        // Ordinary paragraph cannot be Object-selected (V3 Section 13.2).
        assert!(Selection::Object {
            id: NodeId::new("p1")
        }
        .validate(&doc)
        .is_err());
        // Image CAN be Object-selected.
        assert!(Selection::Object {
            id: NodeId::new("img1")
        }
        .validate(&doc)
        .is_ok());
        // Offset 1 is inside UTF-16 surrogate pair of 🌱 -> must fail!
        assert!(Selection::caret("p1", 1).validate(&doc).is_err());
        // Offset 2 is right after 🌱 -> valid!
        assert!(Selection::caret("p1", 2).validate(&doc).is_ok());
    }

    #[test]
    fn position_map_survives_insert_split_and_join() {
        let mut map = PositionMap::default();
        map.push(PositionTransform::ReplaceText {
            node_id: NodeId::new("p1"),
            start: 0,
            removed_len: 0,
            inserted_len: 5,
        });
        map.push(PositionTransform::SplitNode {
            original_id: NodeId::new("p1"),
            new_id: NodeId::new("p2"),
            split_offset: 8,
        });
        let p = TextPoint {
            node_id: NodeId::new("p1"),
            offset: 6,
            affinity: Affinity::Downstream,
        };
        // 6 + 5 = 11 -> split at 8 -> moves to p2 at offset 3!
        let mapped = map.map_point(p);
        assert_eq!(mapped.node_id, NodeId::new("p2"));
        assert_eq!(mapped.offset, 3);
    }

    #[test]
    fn normalization_is_deterministic_and_idempotent() {
        let mut doc = DocumentV3::new(vec![
            Node {
                native: None,
                id: NodeId::new("bad-list"),
                kind: NodeKind::BulletList { items: vec![] },
            },
            Node {
                native: None,
                id: NodeId::new("c1"),
                kind: NodeKind::Callout {
                    variant: CalloutVariant::Tip,
                    children: vec![],
                },
            },
            Node {
                native: None,
                id: NodeId::new("p1"),
                kind: NodeKind::Paragraph {
                    content: TextContent {
                        text: "hello world".into(),
                        marks: vec![
                            InlineMark {
                                start: 0,
                                length: 3,
                                kind: MarkKind::Bold,
                            },
                            InlineMark {
                                start: 3,
                                length: 2,
                                kind: MarkKind::Bold,
                            },
                        ],
                    },
                },
            },
        ]);
        normalize(&mut doc);
        validate(&doc).expect("Normalized doc must be valid");
        let once = doc.clone();
        normalize(&mut doc);
        assert_eq!(doc, once, "Normalization must be idempotent");
        // Empty list removed, callout got deterministic child, adjacent bold marks merged!
        assert_eq!(doc.nodes.len(), 2);
        let p1 = doc.find_node(&NodeId::new("p1")).unwrap();
        assert_eq!(p1.text_content().unwrap().marks.len(), 1);
        assert_eq!(p1.text_content().unwrap().marks[0].length, 5);
    }

    #[test]
    fn fuzz_outline_commands_preserve_all_node_ids_and_validity() {
        // Deterministic LCG fuzz over 200 random heading hierarchies & outline commands.
        let mut seed: u64 = 0x5eed_cafe_beef_1234;
        let mut next = || {
            seed = seed
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            (seed >> 33) as usize
        };

        for trial in 0..200 {
            let count = 4 + (next() % 12);
            let mut nodes = Vec::with_capacity(count);
            for i in 0..count {
                if next() % 2 == 0 {
                    let lvl = 1 + (next() % 6) as u8;
                    nodes.push(Node::heading(
                        format!("h-{trial}-{i}"),
                        lvl,
                        format!("Sec {i}"),
                    ));
                } else {
                    nodes.push(Node::paragraph(
                        format!("p-{trial}-{i}"),
                        format!("Body {i}"),
                    ));
                }
            }
            let mut doc = DocumentV3::new(nodes);
            let initial_ids: std::collections::BTreeSet<String> =
                doc.nodes.iter().map(|n| n.id.0.clone()).collect();

            for _ in 0..10 {
                let idx = OutlineIndex::derive(&doc);
                if idx.sections.is_empty() {
                    break;
                }
                let target = idx.sections[next() % idx.sections.len()].heading_id.clone();
                let before = doc.clone();
                let cmd = match next() % 4 {
                    0 => OutlineCommand::MoveUp(target),
                    1 => OutlineCommand::MoveDown(target),
                    2 => OutlineCommand::Promote(target),
                    _ => OutlineCommand::Demote(target),
                };
                match apply_outline_command(&mut doc, cmd) {
                    Ok(()) => {
                        validate(&doc).expect("Valid doc after outline command");
                        let after_ids: std::collections::BTreeSet<String> =
                            doc.nodes.iter().map(|n| n.id.0.clone()).collect();
                        assert_eq!(
                            initial_ids, after_ids,
                            "Outline command must never lose or duplicate NodeIds"
                        );
                    }
                    Err(_) => {
                        assert_eq!(
                            doc, before,
                            "Failed outline command must not partially mutate doc"
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn step_map_tracks_deletions_and_inverts_cleanly() {
        let map = StepMap::single(5, 3, 7); // replace [5..8) with 7 units
        assert_eq!(map.map(3, 1), 3);
        assert_eq!(map.map(8, 1), 12);
        let inside = map.map_result(6, 1);
        assert!(inside.deleted);
        assert_eq!(inside.pos, 12);
        let inv = map.invert();
        assert_eq!(inv.map(12, 1), 8);
        assert_eq!(inv.map(3, 1), 3);
    }

    #[test]
    fn transaction_engine_commits_atomically_and_roundtrips_undo_redo() {
        let doc = DocumentV3::new(vec![
            Node::paragraph("p1", "Hello world"),
            Node::paragraph("p2", "Second line"),
        ]);
        let mut engine = EditorEngine::new(doc.clone()).expect("init engine");

        // Invalid revision fails atomically without mutating state.
        let bad_tx = Transaction {
            base_revision: 99,
            steps: vec![Step::ReplaceText {
                node_id: NodeId::new("p1"),
                start: 5,
                removed_len: 0,
                text: "!".into(),
            }],
            selection_before: Selection::caret("p1", 5),
            selection_after: None,
            origin: TransactionOrigin::NativeTyping,
            history_group: None,
        };
        assert!(engine.dispatch(bad_tx).is_err());
        assert_eq!(engine.doc, doc);
        assert_eq!(engine.revision, 0);

        // Valid edit + split paragraph
        let tx = Transaction {
            base_revision: engine.revision,
            steps: vec![
                Step::ReplaceText {
                    node_id: NodeId::new("p1"),
                    start: 5,
                    removed_len: 0,
                    text: " Haru".into(),
                },
                Step::SplitNode {
                    node_id: NodeId::new("p1"),
                    offset: 10,
                    new_node_id: NodeId::new("p1-split"),
                },
            ],
            selection_before: Selection::caret("p1", 5),
            selection_after: Some(Selection::caret("p1-split", 0)),
            origin: TransactionOrigin::Command,
            history_group: None,
        };
        let res = engine.dispatch(tx).expect("valid tx must commit");
        assert_eq!(res.revision, 1);
        assert_eq!(engine.doc.nodes.len(), 3);
        assert_eq!(
            engine
                .doc
                .find_node(&NodeId::new("p1"))
                .unwrap()
                .text_content()
                .unwrap()
                .text,
            "Hello Haru"
        );
        assert_eq!(
            engine
                .doc
                .find_node(&NodeId::new("p1-split"))
                .unwrap()
                .text_content()
                .unwrap()
                .text,
            " world"
        );

        // Undo restores exact original document
        let undone = engine.undo().expect("undo must succeed");
        assert_eq!(undone.revision, 2);
        assert_eq!(engine.doc, doc);

        // Redo restores split document
        let redone = engine.redo().expect("redo must succeed");
        assert_eq!(redone.revision, 3);
        assert_eq!(engine.doc.nodes.len(), 3);
    }

    #[test]
    fn document_slice_extracts_and_pastes_with_fresh_ids() {
        let doc = DocumentV3::new(vec![
            Node::paragraph("p1", "Alpha Beta"),
            Node {
                native: None,
                id: NodeId::new("img1"),
                kind: NodeKind::Image {
                    attachment: Some("att-42".into()),
                    source: None,
                    caption: Some("cap".into()),
                    alt: None,
                },
            },
            Node::paragraph("p2", "Gamma Delta"),
        ]);
        let sel = Selection::Text {
            anchor: TextPoint {
                node_id: NodeId::new("p1"),
                offset: 6,
                affinity: Affinity::Downstream,
            },
            head: TextPoint {
                node_id: NodeId::new("p2"),
                offset: 5,
                affinity: Affinity::Downstream,
            },
        };
        let slice = DocumentSlice::extract(&doc, &sel);
        assert_eq!(slice.open_start, 1);
        assert_eq!(slice.open_end, 1);
        assert_eq!(slice.attachments, vec!["att-42".to_string()]);

        let mut target =
            EditorEngine::new(DocumentV3::new(vec![Node::paragraph("t1", "Start End")]))
                .expect("init target");
        target.selection = Selection::caret("t1", 6);
        let res = slice.paste_into(&mut target).expect("paste slice");
        validate(&target.doc).expect("pasted doc must be schema-valid");
        assert!(target.doc.nodes.len() >= 3);
        assert!(
            target.doc.nodes.iter().all(|n| n.id != NodeId::new("p2")),
            "Pasted nodes must receive fresh IDs"
        );
        assert!(res.revision == 1);
    }

    #[test]
    fn editor_commands_query_active_mixed_and_execute() {
        let mut engine =
            EditorEngine::new(DocumentV3::new(vec![Node::paragraph("p1", "Hello world")]))
                .expect("init engine");
        engine.selection = Selection::Text {
            anchor: TextPoint {
                node_id: NodeId::new("p1"),
                offset: 0,
                affinity: Affinity::Downstream,
            },
            head: TextPoint {
                node_id: NodeId::new("p1"),
                offset: 5,
                affinity: Affinity::Downstream,
            },
        };
        let st_before = query_command(&engine, &EditorCommand::ToggleMark(MarkKind::Bold));
        assert!(st_before.can_execute && !st_before.active && !st_before.mixed);

        execute_command(&mut engine, EditorCommand::ToggleMark(MarkKind::Bold))
            .expect("toggle bold");
        let st_after = query_command(&engine, &EditorCommand::ToggleMark(MarkKind::Bold));
        assert!(st_after.active && !st_after.mixed);

        engine.selection = Selection::Text {
            anchor: TextPoint {
                node_id: NodeId::new("p1"),
                offset: 0,
                affinity: Affinity::Downstream,
            },
            head: TextPoint {
                node_id: NodeId::new("p1"),
                offset: 11,
                affinity: Affinity::Downstream,
            },
        };
        let st_mixed = query_command(&engine, &EditorCommand::ToggleMark(MarkKind::Bold));
        assert!(
            st_mixed.mixed,
            "Half-bold selection should report mixed=true"
        );

        execute_command(&mut engine, EditorCommand::SetHeading(2)).expect("set heading");
        assert!(matches!(
            engine.doc.nodes[0].kind,
            NodeKind::Heading { level: 2, .. }
        ));
    }

    #[test]
    fn unified_search_and_atomic_replace_all_covers_all_fields() {
        let mut engine = EditorEngine::new(DocumentV3::new(vec![
            Node::paragraph("p1", "Haru prose"),
            Node {
                native: None,
                id: NodeId::new("code1"),
                kind: NodeKind::CodeBlock {
                    language: "rust".into(),
                    source: "let haru = 1;".into(),
                },
            },
            Node {
                native: None,
                id: NodeId::new("eq1"),
                kind: NodeKind::Equation {
                    source: "haru^2".into(),
                    display: true,
                },
            },
            Node {
                native: None,
                id: NodeId::new("tbl1"),
                kind: NodeKind::Table {
                    columns: vec![TableColumn {
                        id: NodeId::new("c1"),
                        width: None,
                        alignment: TableAlignment::Left,
                    }],
                    header: TableRow {
                        id: NodeId::new("rh"),
                        cells: vec![TableCell {
                            id: NodeId::new("ch1"),
                            content: TextContent::plain("Header"),
                        }],
                    },
                    rows: vec![TableRow {
                        id: NodeId::new("r1"),
                        cells: vec![TableCell {
                            id: NodeId::new("cell1"),
                            content: TextContent::plain("Haru cell"),
                        }],
                    }],
                },
            },
        ]))
        .expect("init engine");

        let hits = search(&engine, "haru", SearchOptions::default());
        assert_eq!(
            hits.len(),
            4,
            "Must find matches across paragraph, code, equation, and table cell"
        );

        let rev = engine.revision;
        let res = replace_all(&mut engine, "haru", "Scope", SearchOptions::default(), rev)
            .expect("atomic replace_all");
        assert_eq!(res.revision, 1);
        assert_eq!(search(&engine, "haru", SearchOptions::default()).len(), 0);
        assert_eq!(search(&engine, "Scope", SearchOptions::default()).len(), 4);
    }

    #[test]
    fn movement_capabilities_and_handle_eligibility_suppress_blank_paragraphs() {
        use crate::editor_v3::{has_meaningful_content, is_handle_eligible, MoveUnit};
        let paragraph = Node::paragraph("p", "Hello");
        let empty = Node::paragraph("p-empty", "");
        let spaces = Node::paragraph("p-space", "  \t\n ");
        assert_eq!(spec(&paragraph.kind).editing_role, EditingRole::TextFlow);
        assert_eq!(spec(&paragraph.kind).capabilities.move_unit, MoveUnit::Node);
        assert!(is_handle_eligible(&paragraph, true, false));
        assert!(!is_handle_eligible(&paragraph, false, false));
        assert!(!is_handle_eligible(&paragraph, true, true));
        assert!(!has_meaningful_content(&empty));
        assert!(!has_meaningful_content(&spaces));
        assert!(!is_handle_eligible(&empty, true, false));
        assert!(!is_handle_eligible(&spaces, true, false));

        let heading = Node::heading("h", 2, "Section");
        assert_eq!(
            spec(&heading.kind).capabilities.move_unit,
            MoveUnit::OutlineSection
        );
        assert!(spec(&heading.kind).capabilities.collapsible);
        assert!(is_handle_eligible(&heading, true, false));

        let list_item = Node {
            native: None,
            id: NodeId::new("li"),
            kind: NodeKind::ListItem {
                checked: None,
                children: vec![Node::paragraph("lip", "Item")],
            },
        };
        assert_eq!(
            spec(&list_item.kind).capabilities.move_unit,
            MoveUnit::Subtree
        );
        let callout = Node {
            native: None,
            id: NodeId::new("co"),
            kind: NodeKind::Callout {
                variant: CalloutVariant::Note,
                children: vec![Node::paragraph("cop", "Note")],
            },
        };
        assert_eq!(
            spec(&callout.kind).capabilities.move_unit,
            MoveUnit::Subtree
        );
        let code = Node {
            native: None,
            id: NodeId::new("cb"),
            kind: NodeKind::CodeBlock {
                language: "rust".into(),
                source: String::new(),
            },
        };
        assert_eq!(spec(&code.kind).capabilities.move_unit, MoveUnit::Node);
        assert!(
            is_handle_eligible(&code, true, false),
            "Empty structured blocks stay movable"
        );
        let table = Node {
            native: None,
            id: NodeId::new("tb"),
            kind: NodeKind::Table {
                columns: vec![TableColumn {
                    id: NodeId::new("c"),
                    width: None,
                    alignment: TableAlignment::Left,
                }],
                header: TableRow {
                    id: NodeId::new("rh"),
                    cells: vec![TableCell {
                        id: NodeId::new("ch"),
                        content: TextContent::plain(""),
                    }],
                },
                rows: vec![],
            },
        };
        assert_eq!(spec(&table.kind).capabilities.move_unit, MoveUnit::Node);
        assert!(is_handle_eligible(&table, true, false));
        assert_eq!(
            serde_json::to_value(MoveUnit::OutlineSection).unwrap(),
            json!("outlineSection")
        );
    }

    #[test]
    fn move_node_anchored_crosses_heading_boundary_and_undo_redo_preserve_order() {
        let mut engine = EditorEngine::new(DocumentV3::new(vec![
            Node::heading("h1", 1, "One"),
            Node::paragraph("p1", "First body"),
            Node::heading("h2", 2, "Two"),
            Node::paragraph("p2", "Second body"),
        ]))
        .expect("init engine");
        let before: Vec<String> = engine.doc.nodes.iter().map(|n| n.id.0.clone()).collect();

        let tx = Transaction {
            base_revision: engine.revision,
            steps: vec![Step::MoveNodeAnchored {
                node_id: NodeId::new("p2"),
                anchor: MoveAnchor::After {
                    target_id: NodeId::new("h1"),
                },
            }],
            selection_before: Selection::caret("p2", 0),
            selection_after: None,
            origin: TransactionOrigin::Command,
            history_group: None,
        };
        let res = engine.dispatch(tx).expect("anchored move");
        let after: Vec<String> = engine.doc.nodes.iter().map(|n| n.id.0.clone()).collect();
        assert_eq!(after, vec!["h1", "p2", "p1", "h2"]);
        assert!(res.changed_nodes.contains(&NodeId::new("p2")));
        validate(&engine.doc).unwrap();

        // Cycle rejection leaves the document untouched.
        let snapshot = engine.doc.clone();
        let rev = engine.revision;
        let bad = Transaction {
            base_revision: rev,
            steps: vec![Step::MoveNodeAnchored {
                node_id: NodeId::new("h1"),
                anchor: MoveAnchor::EndOf {
                    parent_id: Some(NodeId::new("h2")),
                },
            }],
            selection_before: Selection::caret("h1", 0),
            selection_after: None,
            origin: TransactionOrigin::Command,
            history_group: None,
        };
        assert!(engine.dispatch(bad).is_err());
        assert_eq!(engine.doc, snapshot);
        assert_eq!(engine.revision, rev);

        // Undo restores original order; redo re-applies the move.
        let undone = engine.undo().expect("undo move");
        assert_eq!(undone.selection, Selection::caret("p2", 0));
        assert_eq!(
            engine
                .doc
                .nodes
                .iter()
                .map(|n| n.id.0.clone())
                .collect::<Vec<_>>(),
            before
        );
        engine.redo().expect("redo move");
        assert_eq!(
            engine
                .doc
                .nodes
                .iter()
                .map(|n| n.id.0.clone())
                .collect::<Vec<_>>(),
            after
        );
    }

    #[test]
    fn outline_relocate_accepts_semantic_node_destinations_and_tracks_changes() {
        let mut engine = EditorEngine::new(DocumentV3::new(vec![
            Node::heading("h1", 1, "One"),
            Node::paragraph("p1", "First body"),
            Node::heading("h2", 2, "Two"),
            Node::paragraph("p2", "Second body"),
        ]))
        .expect("init engine");

        let res = engine
            .dispatch(Transaction {
                base_revision: engine.revision,
                steps: vec![Step::Outline(OutlineStep::Relocate {
                    heading_id: NodeId::new("h2"),
                    destination: SectionDestination::Before(NodeId::new("p1")),
                })],
                selection_before: Selection::caret("h1", 0),
                selection_after: None,
                origin: TransactionOrigin::Outline,
                history_group: None,
            })
            .expect("relocate section before node");
        let order: Vec<&str> = engine.doc.nodes.iter().map(|n| n.id.as_str()).collect();
        assert_eq!(order, vec!["h1", "h2", "p2", "p1"]);
        assert!(res.changed_nodes.contains(&NodeId::new("h2")));
        assert!(res.changed_nodes.contains(&NodeId::new("p2")));

        engine.undo().expect("undo relocate");
        assert_eq!(
            engine
                .doc
                .nodes
                .iter()
                .map(|n| n.id.as_str())
                .collect::<Vec<_>>(),
            vec!["h1", "p1", "h2", "p2"]
        );

        // Relocating a section relative to a node inside itself must fail atomically.
        let before = engine.doc.clone();
        let err = engine.dispatch(Transaction {
            base_revision: engine.revision,
            steps: vec![Step::Outline(OutlineStep::Relocate {
                heading_id: NodeId::new("h2"),
                destination: SectionDestination::After(NodeId::new("p2")),
            })],
            selection_before: Selection::caret("h1", 0),
            selection_after: None,
            origin: TransactionOrigin::Outline,
            history_group: None,
        });
        assert!(err.is_err());
        assert_eq!(engine.doc, before);
    }

    #[test]
    fn incremental_history_coalesces_same_node_typing_and_undoes_locally() {
        let mut engine = EditorEngine::new(DocumentV3::new(vec![
            Node::paragraph("p1", "abc"),
            Node::paragraph("p2", "def"),
        ]))
        .expect("init engine");
        let mut typed = 0usize;
        for ch in ["x", "y", "z"] {
            let tx = Transaction {
                base_revision: engine.revision,
                steps: vec![Step::ReplaceText {
                    node_id: NodeId::new("p1"),
                    start: 3 + typed,
                    removed_len: 0,
                    text: ch.into(),
                }],
                selection_before: Selection::caret("p1", 3 + typed),
                selection_after: Some(Selection::caret("p1", 4 + typed)),
                origin: TransactionOrigin::NativeTyping,
                history_group: Some("typing-1".into()),
            };
            engine.dispatch(tx).expect("type");
            typed += 1;
        }
        assert_eq!(
            engine
                .doc
                .find_node(&NodeId::new("p1"))
                .unwrap()
                .text_content()
                .unwrap()
                .text,
            "abcxyz"
        );

        // Separate edit on another paragraph with a different group.
        engine
            .dispatch(Transaction {
                base_revision: engine.revision,
                steps: vec![Step::ReplaceText {
                    node_id: NodeId::new("p2"),
                    start: 3,
                    removed_len: 0,
                    text: "!".into(),
                }],
                selection_before: Selection::caret("p2", 3),
                selection_after: Some(Selection::caret("p2", 4)),
                origin: TransactionOrigin::NativeTyping,
                history_group: Some("typing-2".into()),
            })
            .expect("type p2");
        assert_eq!(
            engine
                .doc
                .find_node(&NodeId::new("p2"))
                .unwrap()
                .text_content()
                .unwrap()
                .text,
            "def!"
        );

        let undone = engine.undo().expect("undo p2 only");
        assert_eq!(undone.changed_nodes, vec![NodeId::new("p2")]);
        assert_eq!(
            engine
                .doc
                .find_node(&NodeId::new("p2"))
                .unwrap()
                .text_content()
                .unwrap()
                .text,
            "def"
        );
        assert_eq!(
            engine
                .doc
                .find_node(&NodeId::new("p1"))
                .unwrap()
                .text_content()
                .unwrap()
                .text,
            "abcxyz"
        );

        // The coalesced typing group undoes as one event.
        engine.undo().expect("undo typing");
        assert_eq!(
            engine
                .doc
                .find_node(&NodeId::new("p1"))
                .unwrap()
                .text_content()
                .unwrap()
                .text,
            "abc"
        );

        engine.redo().expect("redo typing");
        assert_eq!(
            engine
                .doc
                .find_node(&NodeId::new("p1"))
                .unwrap()
                .text_content()
                .unwrap()
                .text,
            "abcxyz"
        );
    }
    #[test]
    fn json_contract_for_structural_dispatch() {
        let tx = Transaction {
            base_revision: 0,
            steps: vec![
                Step::MoveNodeAnchored {
                    node_id: NodeId::new("p2"),
                    anchor: MoveAnchor::After {
                        target_id: NodeId::new("h1"),
                    },
                },
                Step::Outline(OutlineStep::Relocate {
                    heading_id: NodeId::new("h2"),
                    destination: SectionDestination::After(NodeId::new("p1")),
                }),
            ],
            selection_before: Selection::caret("p2", 0),
            selection_after: None,
            origin: TransactionOrigin::Command,
            history_group: None,
        };
        let v = serde_json::to_value(&tx).unwrap();
        println!("TXJSON={}", serde_json::to_string(&v).unwrap());
        let round: Transaction = serde_json::from_value(v.clone()).unwrap();
        assert_eq!(round, tx);
    }

    fn nested_sections(depth: usize) -> Node {
        let mut node = Node::paragraph("leaf", "Leaf");
        for i in (0..depth).rev() {
            node = Node::section(format!("s{i}"), format!("t{i}"), format!("Title {i}"), vec![node]);
        }
        node
    }

    #[test]
    fn section_normalization_repairs_missing_titles_and_is_idempotent() {
        let mut doc = DocumentV3::new(vec![Node {
            native: None,
            id: NodeId::new("s"),
            kind: NodeKind::Section {
                children: vec![Node::heading("h", 2, "Heading body"), Node::paragraph("p", "Body")],
            },
        }]);
        assert!(validate(&doc).is_err());
        normalize(&mut doc);
        validate(&doc).unwrap();
        let NodeKind::Section { children } = &doc.nodes[0].kind else {
            panic!("expected section");
        };
        assert_eq!(children[0].id.as_str(), "s:title");
        assert!(matches!(
            &children[0].kind,
            NodeKind::Paragraph { content } if content.text.is_empty()
        ));
        assert_eq!(children[1].id.as_str(), "h");
        assert_eq!(children[2].id.as_str(), "p");
        let mut again = doc.clone();
        normalize(&mut again);
        assert_eq!(again, doc);

        let mut empty = DocumentV3::new(vec![Node {
            native: None,
            id: NodeId::new("s2"),
            kind: NodeKind::Section { children: Vec::new() },
        }]);
        assert!(validate(&empty).is_err());
        normalize(&mut empty);
        validate(&empty).unwrap();
        let NodeKind::Section { children } = &empty.nodes[0].kind else {
            panic!("expected section");
        };
        assert_eq!(children.len(), 1);
        assert_eq!(children[0].id.as_str(), "s2:title");
    }

    #[test]
    fn section_schema_enforces_title_and_reuses_document_depth_limit() {
        let no_title = DocumentV3::new(vec![Node {
            native: None,
            id: NodeId::new("s"),
            kind: NodeKind::Section {
                children: vec![Node::heading("h", 1, "Title")],
            },
        }]);
        assert!(validate(&no_title).is_err());

        let deep = DocumentV3::new(vec![nested_sections(32)]);
        validate(&deep).unwrap();
        let too_deep = DocumentV3::new(vec![nested_sections(80)]);
        let error = validate(&too_deep).unwrap_err().to_string();
        assert!(error.contains("nesting"), "{error}");

        let in_list = DocumentV3::new(vec![Node {
            native: None,
            id: NodeId::new("l"),
            kind: NodeKind::BulletList {
                items: vec![Node {
                    native: None,
                    id: NodeId::new("li"),
                    kind: NodeKind::ListItem {
                        checked: None,
                        children: vec![Node::paragraph("lp", "Item"), nested_sections(1)],
                    },
                }],
            },
        }]);
        assert!(validate(&in_list).is_err());
    }

    #[test]
    fn section_accepts_every_block_kind_in_its_body() {
        let table = Node {
            native: None,
            id: NodeId::new("table"),
            kind: NodeKind::Table {
                columns: vec![TableColumn {
                    id: NodeId::new("col"),
                    alignment: TableAlignment::Left,
                    width: None,
                }],
                header: TableRow {
                    id: NodeId::new("head"),
                    cells: vec![TableCell {
                        id: NodeId::new("hc"),
                        content: TextContent::plain("H"),
                    }],
                },
                rows: vec![TableRow {
                    id: NodeId::new("row"),
                    cells: vec![TableCell {
                        id: NodeId::new("rc"),
                        content: TextContent::plain("C"),
                    }],
                }],
            },
        };
        let body = vec![
            Node::paragraph("p", "Paragraph"),
            Node::heading("h", 2, "Heading"),
            Node {
                native: None,
                id: NodeId::new("bl"),
                kind: NodeKind::BulletList {
                    items: vec![list_item("bli", "Bullet", None)],
                },
            },
            Node {
                native: None,
                id: NodeId::new("ol"),
                kind: NodeKind::OrderedList {
                    start: 1,
                    items: vec![list_item("oli", "Ordered", None)],
                },
            },
            Node {
                native: None,
                id: NodeId::new("cl"),
                kind: NodeKind::Checklist {
                    items: vec![list_item("cli", "Check", Some(false))],
                },
            },
            Node {
                native: None,
                id: NodeId::new("quote"),
                kind: NodeKind::Blockquote {
                    attribution: None,
                    children: vec![Node::paragraph("qp", "Quote")],
                },
            },
            Node {
                native: None,
                id: NodeId::new("callout"),
                kind: NodeKind::Callout {
                    variant: CalloutVariant::Tip,
                    children: vec![Node::paragraph("cp", "Tip")],
                },
            },
            Node {
                native: None,
                id: NodeId::new("code"),
                kind: NodeKind::CodeBlock {
                    language: "rust".into(),
                    source: "let x = 1;".into(),
                },
            },
            Node {
                native: None,
                id: NodeId::new("div"),
                kind: NodeKind::Divider,
            },
            table,
            Node {
                native: None,
                id: NodeId::new("image"),
                kind: NodeKind::Image {
                    attachment: Some("att".into()),
                    source: None,
                    caption: None,
                    alt: None,
                },
            },
            Node {
                native: None,
                id: NodeId::new("video"),
                kind: NodeKind::Video {
                    attachment: "vatt".into(),
                    caption: None,
                },
            },
            Node {
                native: None,
                id: NodeId::new("audio"),
                kind: NodeKind::Audio {
                    attachment: "aatt".into(),
                    caption: None,
                },
            },
            Node {
                native: None,
                id: NodeId::new("file"),
                kind: NodeKind::File {
                    attachment: "fatt".into(),
                    title: None,
                },
            },
            Node {
                native: None,
                id: NodeId::new("equation"),
                kind: NodeKind::Equation {
                    source: "x^2".into(),
                    display: true,
                },
            },
            Node {
                native: None,
                id: NodeId::new("diagram"),
                kind: NodeKind::Diagram {
                    language: "mermaid".into(),
                    source: "graph LR".into(),
                },
            },
            Node {
                native: None,
                id: NodeId::new("bookmark"),
                kind: NodeKind::Bookmark {
                    url: "https://example.com".into(),
                    title: None,
                },
            },
            Node {
                native: None,
                id: NodeId::new("embed"),
                kind: NodeKind::EntityEmbed {
                    entity_id: "task-1".into(),
                    attachment: None,
                },
            },
            Node {
                native: None,
                id: NodeId::new("drawing"),
                kind: NodeKind::Drawing {
                    attachment: "datt".into(),
                },
            },
            Node {
                native: None,
                id: NodeId::new("custom"),
                kind: NodeKind::Custom {
                    extension_id: "ext".into(),
                    schema_version: 1,
                    state: json!({"value": 1}),
                    fallback: "Custom".into(),
                },
            },
            Node::section("nested", "nested-title", "Nested", vec![Node::paragraph("np", "Nested body")]),
        ];
        let doc = DocumentV3::new(vec![Node::section("outer", "outer-title", "Outer", body)]);
        validate(&doc).unwrap();
        let spec = spec(&doc.nodes[0].kind);
        assert_eq!(spec.editing_role, EditingRole::EditableContainer);
        assert_eq!(spec.capabilities.move_unit, MoveUnit::Subtree);
        assert!(spec.capabilities.collapsible);
        assert_eq!(spec.return_policy, ReturnPolicy::Section);
    }

    fn list_item(id: &str, text: &str, checked: Option<bool>) -> Node {
        Node {
            native: None,
            id: NodeId::new(id),
            kind: NodeKind::ListItem {
                checked,
                children: vec![Node::paragraph(format!("{id}:p"), text)],
            },
        }
    }

    #[test]
    fn section_v2_projection_roundtrips_nested_identity() {
        use super::v2;
        let doc = DocumentV3::new(vec![
            Node::paragraph("before", "Before"),
            Node::section(
                "s1",
                "t1",
                "Title one",
                vec![
                    Node::paragraph("b1", "Body one"),
                    Node::section(
                        "s2",
                        "t2",
                        "Title two",
                        vec![Node::paragraph("b2", "Body two")],
                    ),
                ],
            ),
            Node::paragraph("after", "After"),
        ]);
        validate(&doc).unwrap();
        let (blocks, _body) = v2::project_to_v2_derived(&doc)
            .unwrap()
            .expect("section projection must be lossless");
        let array = blocks.as_array().unwrap();
        let title = array.iter().find(|block| block["id"] == "t1").unwrap();
        assert_eq!(title["kind"], "section");
        assert_eq!(title["section"]["id"], "s1");
        assert_eq!(title["section"]["depth"], 0);
        let nested = array.iter().find(|block| block["id"] == "t2").unwrap();
        assert_eq!(nested["section"]["id"], "s2");
        assert_eq!(nested["section"]["depth"], 1);
        assert!(v2::projection_blockers(&doc).is_empty());
        let migrated = migrate_from_v2(&blocks).unwrap();
        assert_eq!(migrated, doc);

        let mut malformed = blocks.clone();
        let list = malformed.as_array_mut().unwrap();
        list[1].as_object_mut().unwrap().remove("section");
        assert!(migrate_from_v2(&malformed).is_err());
    }

    #[test]
    fn section_enter_exits_exactly_one_level_and_preserves_ids_through_undo() {
        let doc = DocumentV3::new(vec![Node::section(
            "a",
            "ta",
            "Section A",
            vec![Node::section(
                "b",
                "tb",
                "Section B",
                vec![Node::paragraph("content", "Content"), Node::paragraph("tail", "")],
            )],
        )]);
        let mut engine = EditorEngine::new(doc).unwrap();
        engine.selection = Selection::caret("tail", 0);
        execute_command(&mut engine, EditorCommand::InsertParagraph).unwrap();
        let a = engine.doc.find_node(&NodeId::new("a")).unwrap();
        let NodeKind::Section { children: a_children } = &a.kind else {
            panic!("expected section");
        };
        let ids: Vec<_> = a_children.iter().map(|node| node.id.as_str()).collect();
        assert_eq!(ids, ["ta", "b", "tail"]);
        let b = engine.doc.find_node(&NodeId::new("b")).unwrap();
        let b_ids: Vec<_> = b.children().unwrap().iter().map(|node| node.id.as_str()).collect();
        assert_eq!(b_ids, ["tb", "content"]);
        assert_eq!(engine.selection, Selection::caret("tail", 0));

        engine.undo().unwrap();
        let b = engine.doc.find_node(&NodeId::new("b")).unwrap();
        assert_eq!(b.children().unwrap().last().unwrap().id.as_str(), "tail");
        engine.redo().unwrap();
        let a = engine.doc.find_node(&NodeId::new("a")).unwrap();
        assert_eq!(a.children().unwrap().last().unwrap().id.as_str(), "tail");

        engine.selection = Selection::caret("ta", 0);
        execute_command(&mut engine, EditorCommand::EnterSectionBody).unwrap();
        assert_eq!(engine.selection, Selection::caret("tb", 0));
        engine.selection = Selection::caret("tb", 0);
        execute_command(&mut engine, EditorCommand::EnterSectionBody).unwrap();
        assert_eq!(engine.selection, Selection::caret("content", 0));

        engine.selection = Selection::caret("tb", 0);
        execute_command(&mut engine, EditorCommand::DeleteBackward).unwrap();
        assert!(engine.doc.find_node(&NodeId::new("b")).is_none());
        let a = engine.doc.find_node(&NodeId::new("a")).unwrap();
        let promoted: Vec<_> = a.children().unwrap().iter().map(|node| node.id.as_str()).collect();
        assert_eq!(promoted, ["ta", "tb", "content", "tail"]);
        assert_eq!(engine.selection, Selection::caret("tb", 0));
    }

    #[test]
    fn section_title_return_creates_and_focuses_first_body_paragraph() {
        let doc = DocumentV3::new(vec![Node::section("s", "title", "Title", Vec::new())]);
        let mut engine = EditorEngine::new(doc).unwrap();
        engine.selection = Selection::caret("title", 5);
        execute_command(&mut engine, EditorCommand::InsertParagraph).unwrap();
        let NodeKind::Section { children } = &engine.doc.nodes[0].kind else {
            panic!("expected section");
        };
        assert_eq!(children.len(), 2);
        assert!(matches!(children[1].kind, NodeKind::Paragraph { .. }));
        let body_id = children[1].id.clone();
        assert_eq!(engine.selection, Selection::caret(body_id.0.clone(), 0));
        engine.undo().unwrap();
        let NodeKind::Section { children } = &engine.doc.nodes[0].kind else {
            panic!("expected section");
        };
        assert_eq!(children.len(), 1);
    }

    #[test]
    fn section_wrap_indent_and_outdent_commands_keep_identity_and_undo() {
        let doc = DocumentV3::new(vec![
            Node::paragraph("p1", "First"),
            Node::paragraph("p2", "Second"),
        ]);
        let mut engine = EditorEngine::new(doc).unwrap();
        engine.selection = Selection::caret("p1", 3);
        execute_command(&mut engine, EditorCommand::WrapInSection).unwrap();
        assert_eq!(engine.selection, Selection::caret("p1", 3));
        assert!(matches!(engine.doc.nodes[0].kind, NodeKind::Section { .. }));
        assert_eq!(engine.doc.nodes[1].id.as_str(), "p2");

        engine.selection = Selection::caret("p2", 0);
        execute_command(&mut engine, EditorCommand::WrapInSection).unwrap();
        assert!(matches!(engine.doc.nodes[1].kind, NodeKind::Section { .. }));
        execute_command(&mut engine, EditorCommand::IndentSection).unwrap();
        assert_eq!(engine.doc.nodes.len(), 1);
        let outer = engine.doc.node_by_index(0);
        let nested = outer.children().unwrap();
        assert!(matches!(nested.last().unwrap().kind, NodeKind::Section { .. }));
        assert_eq!(nested.last().unwrap().children().unwrap()[0].id.as_str(), "p2");

        execute_command(&mut engine, EditorCommand::OutdentSection).unwrap();
        assert_eq!(engine.doc.nodes.len(), 2);
        assert!(matches!(engine.doc.nodes[1].kind, NodeKind::Section { .. }));
        assert_eq!(engine.doc.nodes[1].children().unwrap()[0].id.as_str(), "p2");

        engine.undo().unwrap();
        assert_eq!(engine.doc.nodes.len(), 1);
        let outer_children = engine.doc.nodes[0].children().unwrap();
        assert!(matches!(
            outer_children.last().unwrap().kind,
            NodeKind::Section { .. }
        ));
        assert_eq!(engine.selection, Selection::caret("p2", 0));
    }

    trait NodeByIndex {
        fn node_by_index(&self, index: usize) -> &Node;
    }
    impl NodeByIndex for DocumentV3 {
        fn node_by_index(&self, index: usize) -> &Node {
            &self.nodes[index]
        }
    }

    #[test]
    fn wrap_in_list_accepts_a_paragraph_inside_section_body() {
        let doc = DocumentV3::new(vec![Node::section(
            "s",
            "t",
            "Title",
            vec![Node::paragraph("b", "Body")],
        )]);
        let mut engine = EditorEngine::new(doc).unwrap();
        engine.selection = Selection::caret("b", 0);
        let tx = Transaction {
            base_revision: engine.revision,
            steps: vec![Step::WrapInList {
                node_id: NodeId::new("b"),
                list_id: NodeId::new("l"),
                item_id: NodeId::new("li"),
                content_id: NodeId::new("bp"),
                list_kind: ListKind::Bullet,
                start: None,
                checked: false,
            }],
            selection_before: engine.selection.clone(),
            selection_after: Some(Selection::caret("bp", 0)),
            origin: TransactionOrigin::Command,
            history_group: None,
        };
        engine.dispatch(tx).unwrap();
        let NodeKind::Section { children } = &engine.doc.nodes[0].kind else {
            panic!("expected section");
        };
        assert!(matches!(children[1].kind, NodeKind::BulletList { .. }));
        validate(&engine.doc).unwrap();
    }

    #[test]
    fn nested_section_slice_copy_and_paste_rekeys_identities() {
        use super::slice::{DocumentSlice, SliceExtraction, SlicePolicy};
        let source = EditorEngine::new(DocumentV3::new(vec![
            Node::paragraph("p", "Start"),
            Node::section(
                "s1",
                "t1",
                "Outer",
                vec![
                    Node::paragraph("b1", "Inner"),
                    Node::section(
                        "s2",
                        "t2",
                        "Nested",
                        vec![Node::paragraph("b2", "Deep")],
                    ),
                ],
            ),
        ]))
        .unwrap();
        let SliceExtraction::Content { slice, .. } =
            DocumentSlice::extract_selection(&source.doc, &Selection::All).unwrap()
        else {
            panic!("expected content slice");
        };
        let pasted_section = slice
            .nodes
            .iter()
            .find(|node| matches!(node.kind, NodeKind::Section { .. }))
            .unwrap();
        assert_eq!(pasted_section.children().unwrap().len(), 3);

        let mut target = EditorEngine::new(DocumentV3::new(vec![Node::paragraph("dest", "D")])).unwrap();
        target
            .replace_selection_with_slice(&Selection::All, &slice, SlicePolicy::default())
            .unwrap();
        validate(&target.doc).unwrap();
        let pasted = target
            .doc
            .nodes
            .iter()
            .find(|node| matches!(node.kind, NodeKind::Section { .. }))
            .unwrap();
        assert_ne!(pasted.id.as_str(), "s1");
        let text = pasted.children().unwrap()[0].text_content().unwrap();
        assert_eq!(text.text, "Outer");
        let nested = pasted
            .children()
            .unwrap()
            .iter()
            .find(|node| matches!(node.kind, NodeKind::Section { .. }))
            .unwrap();
        assert_ne!(nested.id.as_str(), "s2");
        assert_eq!(nested.children().unwrap()[0].text_content().unwrap().text, "Nested");
        assert_eq!(nested.children().unwrap()[1].text_content().unwrap().text, "Deep");
        target.undo().unwrap();
        assert_eq!(target.doc.nodes.len(), 1);
        assert_eq!(target.doc.nodes[0].id.as_str(), "dest");
    }

    #[test]
    fn search_includes_section_titles_and_nested_bodies() {
        let doc = DocumentV3::new(vec![Node::section(
            "s",
            "t",
            "needle title",
            vec![
                Node::paragraph("b", "needle body"),
                Node::section(
                    "n",
                    "nt",
                    "nested needle",
                    vec![Node::paragraph("nb", "deep needle")],
                ),
            ],
        )]);
        let engine = EditorEngine::new(doc).unwrap();
        let matches = search(&engine, "needle", SearchOptions::default());
        let ids: Vec<_> = matches.iter().map(|m| m.node_id.as_str()).collect();
        assert!(ids.contains(&"t"));
        assert!(ids.contains(&"b"));
        assert!(ids.contains(&"nt"));
        assert!(ids.contains(&"nb"));
    }
}
