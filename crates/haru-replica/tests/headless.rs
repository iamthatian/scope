use haru_model::editor_v3::{
    migrate_from_v2, search, DocumentSlice, EditorEngine, NodeId, NodeKind, SearchField, Selection,
    Step, Transaction, TransactionOrigin,
};
use haru_replica::editor_session::EditorSession;
use serde_json::json;

// Mirror the UniFFI fixture in tests/ux/EditorSurfaces.swift, including its wire names.
#[test]
fn headless_compound_edit_syncs_and_undo_preserves_remote_prose() {
    let seed = migrate_from_v2(&json!([
        {"id":"h-arch","kind":"heading","text":"Architecture\n","marks":[{"kind":"heading","start":0,"length":12,"value":"1"}],"objects":[]},
        {"id":"h-model","kind":"heading","text":"Model\n","marks":[{"kind":"heading","start":0,"length":5,"value":"2"}],"objects":[]},
        {"id":"p-body","kind":"paragraph","text":"Haru engine prose\n","marks":[],"objects":[]},
        {"id":"c-code","kind":"code","text":"let haru = 3;\n","marks":[{"kind":"fence","start":0,"length":14,"value":"rust"}],"objects":[]},
        {"id":"t-blk","kind":"table","text":"\u{fffc}","marks":[],"objects":[{
            "id":"tbl-1","offset":0,"kind":"table","table":{
                "alignments":["l"],"header":{"cells":[{"text":"Col","runs":[]}]},
                "rows":[{"cells":[{"text":"Haru cell","runs":[]}]}]
            }
        }]}
    ])).unwrap();
    let mut local = EditorSession::with_document("headless", 1, &seed).unwrap();
    let mut remote = local.fork(2);
    let tx = Transaction {
        base_revision: 0,
        steps: serde_json::from_value(json!([
            {"step":"insertNode","index":5,"node":{"id":"drawing","kind":"drawing","attachment":"asset"}},
            {"step":"tableEdit","table_id":"tbl-1","op":{"op":"setCellText","row":1,"col":0,"start":0,"removed_len":9,"text":"Updated cell"}},
            {"step":"insertNode","index":6,"node":{"id":"entity","kind":"entityEmbed","entity_id":"note"}}
        ])).unwrap(),
        selection_before: Selection::caret("p-body", 0),
        selection_after: None,
        origin: TransactionOrigin::Command,
        history_group: None,
    };
    let mut invalid = tx.clone();
    invalid.steps[2] = Step::DeleteNode {
        node_id: NodeId::new("unknown"),
    };
    assert!(local.apply_engine_transaction(invalid).is_err());
    assert_eq!(local.project().unwrap(), seed);
    assert_eq!(local.revision(), 0);
    assert_eq!(local.undo_depth(), 0);

    let remote_only = remote
        .apply_engine_transaction(Transaction {
            steps: vec![Step::ReplaceText {
                node_id: NodeId::new("p-body"),
                start: 0,
                removed_len: 0,
                text: "Remote ".into(),
            }],
            ..tx.clone()
        })
        .unwrap()
        .document;
    assert!(
        matches!(&remote_only.nodes[2].kind, NodeKind::Paragraph { content }
        if content.text == "Remote Haru engine prose")
    );
    // The disjoint, concurrent operations must match sequential semantic dispatch.
    let mut expected = EditorEngine::new(remote_only.clone()).unwrap();
    expected.dispatch(tx.clone()).unwrap();
    local.apply_engine_transaction(tx).unwrap();
    assert_eq!(local.revision(), 1);
    assert_eq!(local.undo_depth(), 1);
    local.sync_with(&mut remote).unwrap();
    assert_eq!(local.project().unwrap(), expected.doc);
    let received = remote.project().unwrap();
    assert_eq!(received, expected.doc);
    let slice = DocumentSlice::try_extract(&received, &Selection::All)
        .unwrap()
        .unwrap();
    assert_eq!(slice.nodes, received.nodes);
    assert_eq!(slice.attachments, ["asset"]);
    assert_eq!(slice.nodes[5].id.as_str(), "drawing");
    assert!(
        matches!(&slice.nodes[5].kind, NodeKind::Drawing { attachment } if attachment == "asset")
    );
    assert_eq!(slice.nodes[6].id.as_str(), "entity");
    assert!(
        matches!(&slice.nodes[6].kind, NodeKind::EntityEmbed { entity_id, .. } if entity_id == "note")
    );
    let NodeKind::Table { rows, .. } = &seed.nodes[4].kind else {
        panic!("missing seed table")
    };
    let hits = search(
        &EditorEngine::new(received).unwrap(),
        "Updated cell",
        Default::default(),
    );
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].node_id, seed.nodes[4].id);
    assert_eq!(
        hits[0].field,
        SearchField::TableCell {
            row: 1,
            col: 0,
            cell_id: rows[0].cells[0].id.clone()
        }
    );

    assert_eq!(local.undo().unwrap().document, remote_only);
    local.sync_with(&mut remote).unwrap();
    assert_eq!(local.project().unwrap(), remote_only);
    assert_eq!(remote.project().unwrap(), remote_only);
    assert_eq!(local.redo().unwrap().document, expected.doc);
    local.sync_with(&mut remote).unwrap();
    assert_eq!(local.project().unwrap(), expected.doc);
    assert_eq!(remote.project().unwrap(), expected.doc);
}
