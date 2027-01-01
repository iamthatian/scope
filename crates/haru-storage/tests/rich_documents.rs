use haru_model::{rich, Domain, Result};
use haru_storage::Store;
use serde_json::{json, Value};

#[test]
fn restart_and_recover_legacy_documents() -> Result<()> {
    for domain in [Domain::Tasks, Domain::Notes, Domain::Journal] {
        let scratch = tempfile::tempdir().unwrap();
        let file = scratch.path().join("test.sqlite");
        let open = || Store::open_encrypted(file.to_str().unwrap(), domain, &[37; 32]);
        let legacy = "- [ ] =={green}Ready 🌱==\n[Docs](https://example.com)\n**한글**";
        let mut db = open()?;
        db.capture(
            &json!({"now":1,"data":json!([{"id":"one","title":"A","body":legacy}]).to_string()}),
        )?;
        let mut row = db.get("one")?;
        assert_eq!(row["body"], legacy);
        rich::Fragment::from_row(&row)?.write(&mut row);
        rich::upgrade_document(&mut row)?;
        row["revision"] = json!(2);
        row["modified"] = json!(2);
        db.save(&row)?;
        drop(db);
        let mut db = open()?;
        let before = db.get("one")?;
        assert_eq!(before["body"], legacy);
        assert_eq!(rich::export(&before)["body"], legacy);
        let mut bad = before.clone();
        bad["revision"] = json!(3);
        bad["richDocumentV3"] = json!({"version":3,"nodes":"invalid"});
        assert!(db.save(&bad).is_err());
        assert_eq!(db.get("one")?, before);
        db.version_content(&json!({"id":"one","version":1,"revision":2,"now":3}), true)?;
        drop(db);
        let restored = open()?.get("one")?;
        assert_eq!(restored["body"], legacy);
        assert_eq!(restored["richVersion"], 3);
    }
    Ok(())
}

#[test]
fn semantic_v3_storage_is_canonical_and_reopens_typed_lists() -> Result<()> {
    use haru_model::editor_v3::{
        DocumentV3, InlineMark, MarkKind, Node, NodeId, NodeKind, TextContent,
    };
    let scratch = tempfile::tempdir().unwrap();
    let file = scratch.path().join("v3.sqlite");
    let mut store = Store::open(file.to_str().unwrap(), Domain::Notes)?;
    store.capture(
        &json!({"now":1,"data":json!([{"id":"note-v3","title":"V3","body":"Before"}]).to_string()}),
    )?;
    drop(store);
    let peer_file = scratch.path().join("v3-peer.sqlite");
    std::fs::copy(&file, &peer_file)?;
    let mut store = Store::open(file.to_str().unwrap(), Domain::Notes)?;
    let mut peer = Store::open(peer_file.to_str().unwrap(), Domain::Notes)?;
    let mut row = store.get("note-v3")?;
    let doc = DocumentV3::new(vec![Node {
        native: None,
        id: NodeId::new("list"),
        kind: NodeKind::Checklist {
            items: vec![Node {
                native: None,
                id: NodeId::new("item"),
                kind: NodeKind::ListItem {
                    checked: Some(true),
                    children: vec![Node {
                        native: None,
                        id: NodeId::new("text"),
                        kind: NodeKind::Paragraph {
                            content: TextContent {
                                text: "Persisted task".into(),
                                marks: vec![InlineMark {
                                    start: 0,
                                    length: 9,
                                    kind: MarkKind::Bold,
                                }],
                            },
                        },
                    }],
                },
            }],
        },
    }]);
    row["body"] = json!("☑ Persisted task");
    row["richVersion"] = json!(3);
    row["richDocumentV3"] = serde_json::to_value(&doc)?;
    row["revision"] = json!(2);
    let mut legacy_v2 = store.get("note-v3")?;
    rich::Fragment::from_row(&legacy_v2)?.write(&mut legacy_v2);
    legacy_v2["richVersion"] = json!(2);
    legacy_v2.as_object_mut().unwrap().remove("richDocumentV3");
    legacy_v2["revision"] = json!(2);
    assert!(
        store.save(&legacy_v2).is_err(),
        "V2 writes are rejected after V3 cutover"
    );
    store.sync(&json!({"action":"syncBind","account":"v3-test"}))?;
    peer.sync(&json!({"action":"syncBind","account":"v3-test"}))?;
    let mut mismatched_body = row.clone();
    mismatched_body["body"] = json!("Persisted task");
    assert!(
        store.save(&mismatched_body).is_err(),
        "supported V3 bodies must match native projection"
    );
    store.save(&row)?;
    assert_eq!(
        store.get("note-v3")?["richDocumentV3"],
        row["richDocumentV3"]
    );
    let projected = store.get("note-v3")?;
    assert!(projected["richBlocks"].is_array(), "{projected}");
    assert_eq!(projected["richBlocks"][0]["id"], "item");
    assert_eq!(projected["richBlocks"][0]["text"], "☑ Persisted task");
    assert_eq!(projected["richBlocks"][0]["marks"][0]["kind"], "bold");
    assert_eq!(projected["richBlocks"][0]["marks"][0]["start"], 2);
    assert!(store
        .search("Persisted task")?
        .contains(&"note-v3".to_owned()));
    let mut downgrade = store.get("note-v3")?;
    downgrade["richVersion"] = json!(2);
    downgrade.as_object_mut().unwrap().remove("richDocumentV3");
    downgrade["revision"] = json!(3);
    assert!(
        store.save(&downgrade).is_err(),
        "V3 rows cannot be overwritten by V2 data"
    );
    let mut malformed = store.get("note-v3")?;
    malformed["richDocumentV3"] = json!({"version": 3, "nodes": "not-an-array"});
    malformed["revision"] = json!(3);
    assert!(
        store.save(&malformed).is_err(),
        "malformed semantic payloads fail closed"
    );
    store.capture(&json!({"now":2,"data":json!([{"id":"v3-only","title":"Object","body":"plain"}]).to_string()}))?;
    let mut unsupported = store.get("v3-only")?;
    unsupported["revision"] = json!(2);
    unsupported["body"] = json!("\u{fffc}");
    unsupported["richVersion"] = json!(3);
    unsupported["richDocumentV3"] = serde_json::to_value(DocumentV3::new(vec![Node {
        native: None,
        id: NodeId::new("equation"),
        kind: NodeKind::Equation {
            source: "E=mc^2".into(),
            display: true,
        },
    }]))?;
    store.save(&unsupported)?;
    let unsupported_reopen = store.get("v3-only")?;
    assert!(unsupported_reopen.get("richBlocks").is_none());
    assert_eq!(
        unsupported_reopen["richDocumentV3"]["nodes"][0]["kind"],
        "equation"
    );
    drop(store);

    let mut source = Store::open(file.to_str().unwrap(), Domain::Notes)?;
    let packets = source.sync(&json!({"action":"syncPending","account":"v3-test"}))?;
    for packet in packets["records"].as_array().unwrap() {
        peer.sync(&json!({"action":"syncImport","account":"v3-test","name":packet["name"],"payload":packet["payload"]}))?;
    }
    assert_eq!(
        peer.get("note-v3")?["richDocumentV3"],
        row["richDocumentV3"]
    );
    drop(peer);

    let mut latest = source.get("note-v3")?;
    let newer = DocumentV3::new(vec![Node::paragraph("later", "Later revision")]);
    latest["body"] = json!("Later revision");
    latest["richDocumentV3"] = serde_json::to_value(newer)?;
    latest["revision"] = json!(3);
    latest["modified"] = json!(3);
    source.save(&latest)?;
    let versions = source.versions(&json!({"id":"note-v3"}))?;
    assert!(versions["rows"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["id"] == 2));
    source.version_content(
        &json!({"id":"note-v3","version":2,"revision":3,"now":4}),
        true,
    )?;
    assert_eq!(
        source.get("note-v3")?["richDocumentV3"],
        row["richDocumentV3"]
    );
    drop(source);

    let mut legacy = Store::open(file.to_str().unwrap(), Domain::Notes)?;
    assert_eq!(legacy.get("note-v3")?["richVersion"], 3);
    legacy.reconcile_documents()?;
    let reopened = legacy.get("note-v3")?;
    assert_eq!(reopened["richVersion"], 3);
    assert_eq!(
        serde_json::from_value::<DocumentV3>(reopened["richDocumentV3"].clone())?,
        doc
    );
    Ok(())
}

#[test]
fn concurrent_v3_checklist_and_text_edits_converge_after_restart() -> Result<()> {
    use haru_model::editor_v3::{DocumentV3, Node, NodeId, NodeKind, TextContent};
    let scratch = tempfile::tempdir().unwrap();
    let first_path = scratch.path().join("first.sqlite");
    let second_path = scratch.path().join("second.sqlite");
    let mut first = Store::open(first_path.to_str().unwrap(), Domain::Notes)?;
    let mut second = Store::open(second_path.to_str().unwrap(), Domain::Notes)?;
    first.capture(&json!({"now":1,"data":json!([{"id":"concurrent","title":"V3","body":"start"}]).to_string()}))?;
    first.sync(&json!({"action":"syncBind","account":"v3-concurrent"}))?;
    second.sync(&json!({"action":"syncBind","account":"v3-concurrent"}))?;
    let list_doc = |checked, text: &str| {
        DocumentV3::new(vec![Node {
            native: None,
            id: NodeId::new("list"),
            kind: NodeKind::Checklist {
                items: vec![Node {
                    native: None,
                    id: NodeId::new("item"),
                    kind: NodeKind::ListItem {
                        checked: Some(checked),
                        children: vec![Node {
                            native: None,
                            id: NodeId::new("text"),
                            kind: NodeKind::Paragraph {
                                content: TextContent::plain(text),
                            },
                        }],
                    },
                }],
            },
        }])
    };
    let mut initial = first.get("concurrent")?;
    initial["body"] = json!("☐ start");
    initial["richVersion"] = json!(3);
    initial["richDocumentV3"] = serde_json::to_value(list_doc(false, "start"))?;
    initial["revision"] = json!(2);
    first.save(&initial)?;
    let packets = first.sync(&json!({"action":"syncPending","account":"v3-concurrent"}))?;
    for packet in packets["records"].as_array().unwrap() {
        second.sync(&json!({"action":"syncImport","account":"v3-concurrent","name":packet["name"],"payload":packet["payload"]}))?;
    }
    let mut left = first.get("concurrent")?;
    let mut right = second.get("concurrent")?;
    left["revision"] = json!(3);
    left["body"] = json!("☑ First text");
    left["richDocumentV3"] = serde_json::to_value(list_doc(true, "First text"))?;
    right["revision"] = json!(3);
    right["body"] = json!("☐ Second text");
    right["richDocumentV3"] = serde_json::to_value(list_doc(false, "Second text"))?;
    first.save(&left)?;
    second.save(&right)?;
    for packet in first.sync(&json!({"action":"syncPending","account":"v3-concurrent"}))?["records"]
        .as_array()
        .unwrap()
    {
        second.sync(&json!({"action":"syncImport","account":"v3-concurrent","name":packet["name"],"payload":packet["payload"]}))?;
    }
    for packet in second.sync(&json!({"action":"syncPending","account":"v3-concurrent"}))?
        ["records"]
        .as_array()
        .unwrap()
    {
        first.sync(&json!({"action":"syncImport","account":"v3-concurrent","name":packet["name"],"payload":packet["payload"]}))?;
    }
    let merged_first = first.get("concurrent")?;
    let merged_second = second.get("concurrent")?;
    assert_eq!(
        merged_first["richDocumentV3"],
        merged_second["richDocumentV3"]
    );
    assert_eq!(merged_first["body"], merged_second["body"]);
    assert_eq!(merged_first["richBlocks"], merged_second["richBlocks"]);
    drop(first);
    drop(second);
    let reopened = Store::open(first_path.to_str().unwrap(), Domain::Notes)?;
    assert_eq!(
        reopened.get("concurrent")?["richDocumentV3"],
        merged_first["richDocumentV3"]
    );
    Ok(())
}

#[test]
fn schema_15_cutover_promotes_plain_and_lossless_v2_rows() -> Result<()> {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("schema15.sqlite");
    let mut store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    store.capture(&json!({"now":1,"data":json!([
        {"id":"legacy-v2","title":"Legacy V2","body":"Checklist"},
        {"id":"legacy-plain","title":"Legacy plain","body":"Plain text"}
    ]).to_string()}))?;

    let mut rich_row = store.get("legacy-v2")?;
    let semantic: haru_model::editor_v3::DocumentV3 =
        serde_json::from_value(rich_row["richDocumentV3"].clone())?;
    let blocks = haru_model::editor_v3::v2::project_to_v2(&semantic, "Checklist")?
        .ok_or("expected a lossless fixture projection")?;
    rich_row["richVersion"] = json!(2);
    rich_row["richBlocks"] = blocks;
    rich_row.as_object_mut().unwrap().remove("richDocumentV3");

    let mut plain_row = store.get("legacy-plain")?;
    plain_row.as_object_mut().unwrap().remove("richVersion");
    plain_row.as_object_mut().unwrap().remove("richBlocks");
    plain_row.as_object_mut().unwrap().remove("richDocumentV3");

    let rich_replica = haru_replica::Document::restore(None)?.edit_historical_fixture(
        Domain::Notes,
        &rich_row,
        901,
    )?;
    let plain_replica = haru_replica::Document::restore(None)?.edit_historical_fixture(
        Domain::Notes,
        &plain_row,
        902,
    )?;
    drop(store);
    {
        let conn = rusqlite::Connection::open(&path)?;
        for (row, snapshot) in [
            (&rich_row, rich_replica.snapshot.as_slice()),
            (&plain_row, plain_replica.snapshot.as_slice()),
        ] {
            conn.execute(
                "UPDATE notes SET data=? WHERE id=?",
                [row.to_string(), row["id"].as_str().unwrap().to_owned()],
            )?;
            conn.execute(
                "UPDATE documents SET snapshot=? WHERE id=?",
                rusqlite::params![snapshot, row["id"].as_str().unwrap()],
            )?;
        }
        conn.pragma_update(None, "user_version", 15)?;
    }

    let migrated = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    assert_eq!(migrated.get("legacy-v2")?["richVersion"], 3);
    assert_eq!(migrated.get("legacy-plain")?["richVersion"], 3);
    assert_eq!(migrated.get("legacy-v2")?["body"], "Checklist");
    assert_eq!(migrated.get("legacy-plain")?["body"], "Plain text");
    assert!(migrated.get("legacy-v2")?["richDocumentV3"].is_object());
    assert!(migrated.get("legacy-plain")?["richDocumentV3"].is_object());
    Ok(())
}

#[test]
fn unsupported_historical_mark_is_preserved_for_recovery() -> Result<()> {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("legacy-mark.sqlite");
    let mut store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    store.capture(&json!({"now":1,"data":json!([
        {"id":"legacy","title":"Legacy","body":"Text"}
    ]).to_string()}))?;
    let mut row = store.get("legacy")?;
    row["richVersion"] = json!(2);
    row.as_object_mut().unwrap().remove("richDocumentV3");
    row["richBlocks"][0]["marks"] = json!([
        {"kind":"bold","value":"custom-weight","start":0,"length":4}
    ]);
    haru_model::validate(Domain::Notes, &row)?;
    assert!(rich::upgrade_document(&mut row.clone()).is_err());
    let replica =
        haru_replica::Document::restore(None)?.edit_historical_fixture(Domain::Notes, &row, 903)?;
    drop(store);
    {
        let conn = rusqlite::Connection::open(&path)?;
        conn.execute(
            "UPDATE notes SET data=? WHERE id='legacy'",
            [row.to_string()],
        )?;
        conn.execute(
            "UPDATE documents SET snapshot=? WHERE id='legacy'",
            [replica.snapshot],
        )?;
        conn.pragma_update(None, "user_version", 15)?;
    }
    for _ in 0..2 {
        let migrated = Store::open(path.to_str().unwrap(), Domain::Notes)?;
        assert!(!migrated.recovery_only());
        assert_eq!(migrated.recovery_ids()?, vec!["legacy"]);
        let conn = rusqlite::Connection::open(&path)?;
        let original: String = conn.query_row(
            "SELECT original FROM document_recovery WHERE entity='legacy' AND resolved=0",
            [],
            |r| r.get(0),
        )?;
        assert_eq!(serde_json::from_str::<serde_json::Value>(&original)?, row);
    }
    Ok(())
}

#[test]
fn schema16_retries_only_byte_identical_awaiting_legacy_rows() -> Result<()> {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("awaiting-v2.sqlite");
    let mut store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    store.capture(&json!({"now":1,"data":json!([
        {"id":"legacy","title":"Legacy","body":"Preserved body"}
    ]).to_string()}))?;
    let mut row = store.get("legacy")?;
    row["richVersion"] = json!(2);
    row.as_object_mut().unwrap().remove("richDocumentV3");
    let original = row.to_string();
    let snapshot = haru_replica::Document::restore(None)?
        .edit_historical_fixture(Domain::Notes, &row, 904)?
        .snapshot;
    drop(store);
    {
        let conn = rusqlite::Connection::open(&path)?;
        conn.execute("UPDATE notes SET data=? WHERE id='legacy'", [&original])?;
        conn.execute(
            "UPDATE documents SET snapshot=? WHERE id='legacy'",
            [&snapshot],
        )?;
        conn.execute(
            "INSERT INTO document_recovery(entity,revision,original,snapshot,reason,readable,pending_revision,resolved,reason_code,state)
             VALUES('legacy',1,?,?, 'Preserved for a newer document promoter',1,NULL,0,'unsupportedLegacyFormat','awaitingUpgrade')",
            rusqlite::params![original, snapshot],
        )?;
        conn.pragma_update(None, "user_version", 16)?;
    }

    let migrated = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    assert_eq!(migrated.get("legacy")?["richVersion"], 3);
    assert!(migrated.recovery_ids()?.is_empty());
    let conn = rusqlite::Connection::open(&path)?;
    let (resolved, state, preserved): (i64, String, String) = conn.query_row(
        "SELECT resolved,state,original FROM document_recovery WHERE entity='legacy'",
        [],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    assert_eq!(resolved, 1);
    assert_eq!(state, "resolved");
    assert_eq!(preserved, original);
    Ok(())
}

#[test]
fn schema16_retry_preserves_empty_heading_level_and_terminator() -> Result<()> {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("awaiting-empty-heading.sqlite");
    let mut store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    store.capture(&json!({"now":1,"data":json!([
        {"id":"legacy","title":"Legacy","body":"\nnext"}
    ]).to_string()}))?;
    let mut row = store.get("legacy")?;
    row["richVersion"] = json!(2);
    row.as_object_mut().unwrap().remove("richDocumentV3");
    let blocks = json!([
        {"id":"heading","kind":"heading","text":"\n","marks":[{"kind":"heading","value":"2","start":0,"length":1}],"objects":[]},
        {"id":"paragraph","kind":"paragraph","text":"next","marks":[],"objects":[]}
    ]);
    row["richBlocks"] = blocks.clone();
    haru_model::validate(Domain::Notes, &row)?;
    let original = row.to_string();
    let snapshot = haru_replica::Document::restore(None)?
        .edit_historical_fixture(Domain::Notes, &row, 905)?
        .snapshot;
    drop(store);
    {
        let conn = rusqlite::Connection::open(&path)?;
        conn.execute("UPDATE notes SET data=? WHERE id='legacy'", [&original])?;
        conn.execute(
            "UPDATE documents SET snapshot=? WHERE id='legacy'",
            [&snapshot],
        )?;
        conn.execute(
            "INSERT INTO document_recovery(entity,revision,original,snapshot,reason,readable,pending_revision,resolved,reason_code,state)
             VALUES('legacy',1,?,?, 'Preserved for a newer document promoter',1,NULL,0,'unsupportedLegacyFormat','awaitingUpgrade')",
            rusqlite::params![original, snapshot],
        )?;
        conn.pragma_update(None, "user_version", 16)?;
    }

    let migrated = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    let promoted = migrated.get("legacy")?;
    assert_eq!(promoted["richVersion"], 3);
    assert_eq!(promoted["richBlocks"], blocks);
    assert!(migrated.recovery_ids()?.is_empty());
    let doc: haru_model::editor_v3::DocumentV3 =
        serde_json::from_value(promoted["richDocumentV3"].clone())?;
    assert_eq!(
        haru_model::editor_v3::v2::project_to_v2(&doc, "\nnext")?,
        Some(blocks)
    );
    Ok(())
}

#[test]
fn schema16_retry_preserves_historical_fence_mark_length() -> Result<()> {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("awaiting-fence-range.sqlite");
    let mut store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    store.capture(&json!({"now":1,"data":json!([
        {"id":"legacy","title":"Legacy","body":"abcdef\nnext"}
    ]).to_string()}))?;
    let mut row = store.get("legacy")?;
    row["richVersion"] = json!(2);
    row.as_object_mut().unwrap().remove("richDocumentV3");
    let blocks = json!([
        {"id":"code","kind":"code","text":"abcdef\n","marks":[{"kind":"fence","value":"swift","start":0,"length":3}],"objects":[]},
        {"id":"paragraph","kind":"paragraph","text":"next","marks":[],"objects":[]}
    ]);
    row["richBlocks"] = blocks.clone();
    haru_model::validate(Domain::Notes, &row)?;
    let original = row.to_string();
    let snapshot = haru_replica::Document::restore(None)?
        .edit_historical_fixture(Domain::Notes, &row, 906)?
        .snapshot;
    drop(store);
    {
        let conn = rusqlite::Connection::open(&path)?;
        conn.execute("UPDATE notes SET data=? WHERE id='legacy'", [&original])?;
        conn.execute(
            "UPDATE documents SET snapshot=? WHERE id='legacy'",
            [&snapshot],
        )?;
        conn.execute(
            "INSERT INTO document_recovery(entity,revision,original,snapshot,reason,readable,pending_revision,resolved,reason_code,state)
             VALUES('legacy',1,?,?, 'Preserved for a newer document promoter',1,NULL,0,'unsupportedLegacyFormat','awaitingUpgrade')",
            rusqlite::params![original, snapshot],
        )?;
        conn.pragma_update(None, "user_version", 16)?;
    }

    let migrated = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    let promoted = migrated.get("legacy")?;
    assert_eq!(promoted["richVersion"], 3);
    assert_eq!(promoted["richBlocks"], blocks);
    assert!(migrated.recovery_ids()?.is_empty());
    Ok(())
}

#[test]
fn upgrade_promotes_only_v2_rows_materialized_by_reconciliation() -> Result<()> {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("rebuild-materialized-v2.sqlite");
    let mut store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    store.capture(&json!({"now":1,"data":json!([
        {"id":"restored","title":"Restored","body":"Restore me"},
        {"id":"blocked","title":"Blocked","body":"Keep this mark"}
    ]).to_string()}))?;
    let mut restored = store.get("restored")?;
    restored["richVersion"] = json!(2);
    restored.as_object_mut().unwrap().remove("richDocumentV3");
    let restored_raw = restored.to_string();
    let restored_snapshot = haru_replica::Document::restore(None)?
        .edit_historical_fixture(Domain::Notes, &restored, 907)?
        .snapshot;

    let mut blocked = store.get("blocked")?;
    blocked["richVersion"] = json!(2);
    blocked.as_object_mut().unwrap().remove("richDocumentV3");
    blocked["richBlocks"][0]["marks"] = json!([
        {"kind":"bold","value":"custom-weight","start":0,"length":4}
    ]);
    haru_model::validate(Domain::Notes, &blocked)?;
    assert!(rich::upgrade_document(&mut blocked.clone()).is_err());
    let blocked_raw = blocked.to_string();
    let blocked_snapshot = haru_replica::Document::restore(None)?
        .edit_historical_fixture(Domain::Notes, &blocked, 908)?
        .snapshot;
    drop(store);

    {
        let conn = rusqlite::Connection::open(&path)?;
        conn.execute_batch("PRAGMA foreign_keys=OFF")?;
        conn.execute("DELETE FROM notes WHERE id='restored'", [])?;
        conn.execute("UPDATE notes SET data=? WHERE id='blocked'", [&blocked_raw])?;
        conn.execute(
            "UPDATE documents SET snapshot=? WHERE id='restored'",
            [&restored_snapshot],
        )?;
        conn.execute(
            "UPDATE documents SET snapshot=? WHERE id='blocked'",
            [&blocked_snapshot],
        )?;
        conn.execute(
            "INSERT INTO document_recovery(entity,revision,original,snapshot,reason,readable,pending_revision,resolved,reason_code,state)
             VALUES('restored',1,?,?, 'Local row was unavailable',0,NULL,0,'invalidLocalRecord','needsReview')",
            rusqlite::params![restored_raw, restored_snapshot],
        )?;
        conn.execute(
            "INSERT INTO document_recovery(entity,revision,original,snapshot,reason,readable,pending_revision,resolved,reason_code,state)
             VALUES('blocked',1,?,?, 'Preserved unsupported historical marks',1,NULL,0,'unsupportedLegacyFormat','awaitingUpgrade')",
            rusqlite::params![blocked_raw, blocked_snapshot],
        )?;
        conn.pragma_update(None, "user_version", 15)?;
    }

    let migrated = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    assert_eq!(migrated.get("restored")?["richVersion"], 3);
    assert_eq!(migrated.get("blocked")?["richVersion"], 2);
    assert_eq!(migrated.recovery_ids()?, vec!["blocked"]);
    drop(migrated);

    let reopened = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    assert_eq!(reopened.get("restored")?["richVersion"], 3);
    assert_eq!(reopened.get("blocked")?["richVersion"], 2);
    assert_eq!(reopened.recovery_ids()?, vec!["blocked"]);
    let conn = rusqlite::Connection::open(path)?;
    let unresolved: i64 = conn.query_row(
        "SELECT count(*) FROM document_recovery WHERE resolved<>1",
        [],
        |row| row.get(0),
    )?;
    assert_eq!(unresolved, 1);
    Ok(())
}

#[test]
fn schema16_legacy_retry_does_not_replace_changed_current_bytes() -> Result<()> {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("changed-awaiting-v2.sqlite");
    let mut store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    store.capture(&json!({"now":1,"data":json!([
        {"id":"legacy","title":"Legacy","body":"Saved body"}
    ]).to_string()}))?;
    let mut original_row = store.get("legacy")?;
    original_row["richVersion"] = json!(2);
    original_row
        .as_object_mut()
        .unwrap()
        .remove("richDocumentV3");
    let original = original_row.to_string();
    let snapshot = haru_replica::Document::restore(None)?
        .edit_historical_fixture(Domain::Notes, &original_row, 905)?
        .snapshot;
    let mut changed_row = original_row.clone();
    changed_row["body"] = json!("Changed body");
    changed_row["richBlocks"][0]["text"] = json!("Changed body");
    haru_model::validate(Domain::Notes, &changed_row)?;
    let changed = changed_row.to_string();
    drop(store);
    {
        let conn = rusqlite::Connection::open(&path)?;
        conn.execute("UPDATE notes SET data=? WHERE id='legacy'", [&changed])?;
        conn.execute(
            "UPDATE documents SET snapshot=? WHERE id='legacy'",
            [&snapshot],
        )?;
        conn.execute(
            "INSERT INTO document_recovery(entity,revision,original,snapshot,reason,readable,pending_revision,resolved,reason_code,state)
             VALUES('legacy',1,?,?, 'Preserved for a newer document promoter',1,NULL,0,'unsupportedLegacyFormat','awaitingUpgrade')",
            rusqlite::params![original, snapshot],
        )?;
        conn.pragma_update(None, "user_version", 16)?;
    }

    let reopened = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    assert_eq!(reopened.get("legacy")?["body"], "Changed body");
    assert_eq!(reopened.get("legacy")?["richVersion"], 2);
    assert_eq!(reopened.recovery_ids()?, vec!["legacy"]);
    let conn = rusqlite::Connection::open(&path)?;
    let (resolved, preserved): (i64, String) = conn.query_row(
        "SELECT resolved,original FROM document_recovery WHERE entity='legacy'",
        [],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    assert_eq!(resolved, 0);
    assert_eq!(preserved, original);
    Ok(())
}

#[test]
fn valid_v2_row_with_invalid_replica_snapshot_is_quarantined_during_upgrade() -> Result<()> {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("invalid-replica-v2.sqlite");
    let mut store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    store.capture(&json!({"now":1,"data":json!([
        {"id":"legacy","title":"Legacy","body":"Text"}
    ]).to_string()}))?;
    let mut row = store.get("legacy")?;
    row["richVersion"] = json!(2);
    row.as_object_mut().unwrap().remove("richDocumentV3");
    haru_model::validate(Domain::Notes, &row)?;
    assert!(rich::upgrade_document(&mut row.clone()).is_ok());
    let raw = row.to_string();
    let invalid_snapshot = vec![0xde, 0xad, 0xbe, 0xef];
    drop(store);

    {
        let conn = rusqlite::Connection::open(&path)?;
        conn.execute("UPDATE notes SET data=? WHERE id='legacy'", [&raw])?;
        conn.execute(
            "UPDATE documents SET snapshot=? WHERE id='legacy'",
            [&invalid_snapshot],
        )?;
        conn.pragma_update(None, "user_version", 15)?;
    }

    let migrated = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    assert!(!migrated.recovery_only());
    assert_eq!(migrated.recovery_ids()?, vec!["legacy"]);
    assert!(migrated.get("legacy").is_err());
    let conn = rusqlite::Connection::open(&path)?;
    let (original, snapshot, readable, reason_code, state): (
        String,
        Vec<u8>,
        bool,
        String,
        String,
    ) = conn.query_row(
        "SELECT original,snapshot,readable,reason_code,state FROM document_recovery
             WHERE entity='legacy' AND resolved=0",
        [],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
    )?;
    assert_eq!(original, raw);
    assert_eq!(snapshot, invalid_snapshot);
    assert!(!readable);
    assert_eq!(reason_code, "invalidReplica");
    assert_eq!(state, "needsReview");
    let schema: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    assert_eq!(schema, 16);
    Ok(())
}

#[test]
fn inbound_legacy_rich_packet_cannot_downgrade_an_accepted_v3_packet() -> Result<()> {
    use haru_model::editor_v3::{DocumentV3, Node};
    let mut target = Store::open(":memory:", Domain::Notes)?;
    target.sync(&json!({"action":"syncBind","account":"v3-packet-test"}))?;
    let base = json!({"id":"packet-note","revision":1,"title":"Packet","folder":"",
        "pinned":false,"trashed":false,"links":[],"body":"V3 body"});
    let semantic = DocumentV3::new(vec![Node::paragraph("p-v3", "V3 body")]);
    let mut v3row = base.clone();
    v3row["richVersion"] = json!(3);
    v3row["richDocumentV3"] = serde_json::to_value(&semantic)?;
    let v3 = haru_replica::Document::restore(None)?.edit(Domain::Notes, &v3row, 501)?;
    let mut v2row = base;
    v2row["body"] = json!("Legacy body");
    v2row["richVersion"] = json!(2);
    v2row["richBlocks"] =
        json!([{"id":"p-v2","kind":"paragraph","text":"Legacy body","marks":[],"objects":[]}]);
    let v2 = haru_replica::Document::restore(None)?.edit_historical_fixture(
        Domain::Notes,
        &v2row,
        502,
    )?;

    let v3_name = haru_replica::key(&v3.payload);
    target.sync(&json!({"action":"syncImport","account":"v3-packet-test",
        "name":v3_name,"payload":haru_replica::encode(&v3.payload)}))?;
    let v2_name = haru_replica::key(&v2.payload);
    let rejected = target.sync(&json!({"action":"syncImport","account":"v3-packet-test",
        "name":v2_name,"payload":haru_replica::encode(&v2.payload)}))?;
    assert_eq!(rejected["changed"], false);
    assert_eq!(rejected["quarantined"], true);
    let saved = target.get("packet-note")?;
    assert_eq!(saved["richVersion"], 3);
    assert_eq!(saved["body"], "V3 body");
    assert_eq!(saved["richDocumentV3"], serde_json::to_value(semantic)?);
    Ok(())
}

#[test]
#[ignore = "requires HARU_EDITOR_FIXTURES/spec.json"]
fn commonmark_migration_invariants() -> Result<()> {
    let path = std::path::PathBuf::from(std::env::var_os("HARU_EDITOR_FIXTURES").unwrap());
    let examples: Vec<Value> =
        serde_json::from_slice(&std::fs::read(path.join("spec.json")).unwrap())?;
    assert_eq!(examples.len(), 652);
    for example in examples {
        let source = example["markdown"].as_str().unwrap();
        let mut row = json!({"id":"one","body":source});
        rich::Fragment::from_row(&row)?
            .write_document(&mut row)
            .unwrap_or_else(|error| {
                panic!(
                    "CommonMark {} failed conversion: {error}",
                    example["example"]
                )
            });
        assert_eq!(row["richVersion"], 3);
        let mut doc = haru_replica::Document::restore(None)?;
        let change = doc.edit(Domain::Notes, &row, 1)?;
        doc = haru_replica::Document::restore(Some(&change.snapshot))?;
        let projected = doc.project(Domain::Notes, "one", 2)?;
        assert_eq!(
            projected["richDocumentV3"], row["richDocumentV3"],
            "fixture {}",
            example["example"]
        );
        assert_eq!(
            projected["body"], row["body"],
            "fixture {}",
            example["example"]
        );
        rich::runs(&projected)?;
        let exported = rich::export(&projected);
        assert!(exported["body"].is_string());
        let reimport = rich::Fragment::from_row(&exported)?;
        assert!(
            !reimport.body.contains('\u{fffd}') || source.contains('\u{fffd}'),
            "{source:?}"
        );
        let mut second = projected.clone();
        rich::Fragment::from_row(&projected)?.write_document(&mut second)?;
        assert_eq!(second, projected, "fixture {}", example["example"]);
    }
    Ok(())
}

#[test]
fn extension_roundtrip() -> Result<()> {
    for (source, plain) in [
        ("## Title ## {#top .hero}", "Title"),
        ("Title\n=====", "Title"),
        (
            "See [[Roadmap|milestones]] or [[Other]]",
            "See milestones or Other",
        ),
        ("![Chart](https://example.com/p.png \"Sales\")", "\u{fffc}"),
        ("![[plan.png]]", "\u{fffc}"),
        ("[Guide][doc]\n\n[doc]: /docs \"Title\"", "Guide\n\n"),
        ("<https://example.com>", "https://example.com"),
        ("$x+1$ and $$a=b$$", "\u{fffc} and \u{fffc}"),
        ("See [^a].\n\n[^a]: Long **note**", "See a.\n\na Long note"),
        ("Term\n:   Meaning", "Term\nMeaning"),
        (
            "| A | **B** |\n|:---|---:|\n| 🌱 | [link](https://example.com) |",
            "\u{fffc}",
        ),
        ("---", "────────────"),
        (
            "<mark>hi</mark> <strong>there</strong> H<sub>2</sub>O",
            "hi there H2O",
        ),
        ("x^2^ H~2~O", "x2 H2O"),
        ("a &amp; b \\*", "a & b *"),
        ("> [!TIP]\n> Read\n> Me", "Read\nMe"),
        (">Quote", "Quote"),
        ("`[[literal]]`", "[[literal]]"),
    ] {
        let mut row = json!({"id":"one","body":source});
        rich::Fragment::from_row(&row)?.write_document(&mut row)?;
        assert_eq!(row["body"], plain, "{source}: {row}");
        let doc = haru_replica::Document::restore(None)?;
        let saved = doc.edit(Domain::Notes, &row, 1)?;
        let restored = haru_replica::Document::restore(Some(&saved.snapshot))?.project(
            Domain::Notes,
            "one",
            2,
        )?;
        assert_eq!(rich::runs(&restored)?, rich::runs(&row)?);
        let exported = rich::export(&restored);
        let again = rich::Fragment::from_row(&exported)?;
        assert_eq!(again.body, plain, "{source} exported as {exported}");
        assert_eq!(
            again.marks,
            rich::runs(&row)?,
            "{source} exported as {exported}"
        );
    }
    Ok(())
}

#[test]
fn html_and_inline_objects() -> Result<()> {
    let raw = r#"<div><h2>News</h2><p>Hello &amp; <strong>world</strong></p><script>alert(1)</script><p><img src="haru-file:key" alt="Chart"></p></div>"#;
    let doc = rich::input(raw, &[]);
    assert_eq!(doc["body"], "News\nHello & world\nChart");
    assert_eq!(doc["richRuns"][0]["kind"], "bold");
    assert_eq!(doc["richRuns"][2]["value"], "haru-file:key");
    assert_eq!(
        rich::input(
            r#"Read <span class="x">this</span> <!-- hidden -->now."#,
            &[]
        )["body"],
        "Read this now."
    );
    assert_eq!(
        rich::input("Here <script>bad()</script>ok", &[])["body"],
        "Here ok"
    );
    assert_eq!(
        rich::input("use \x60<div>code</div>\x60", &[])["body"],
        "use <div>code</div>"
    );
    let mut row = json!({"id":"one","body":"🌱 \u{fffc} \u{fffc}","richRuns":[
      {"kind":"image","start":3,"length":1,"value":"haru-file:key"},
      {"kind":"payload","start":3,"length":1,"value":"\"Chart\""},
      {"kind":"math","start":5,"length":1,"value":"2"},
      {"kind":"payload","start":5,"length":1,"value":serde_json::to_string(r"\frac{1}{2}").unwrap()}]});
    let marks = row.as_object_mut().unwrap().remove("richRuns").unwrap();
    rich::set_runs(&mut row, serde_json::from_value(marks)?);
    rich::upgrade_document(&mut row)?;
    for domain in [Domain::Notes, Domain::Tasks, Domain::Journal] {
        let doc = haru_replica::Document::restore(None)?;
        let saved = doc.edit(domain, &row, 1)?;
        let restored =
            haru_replica::Document::restore(Some(&saved.snapshot))?.project(domain, "one", 2)?;
        assert_eq!(
            rich::export(&restored)["body"],
            r"🌱 ![Chart](haru-file:key) $$\frac{1}{2}$$"
        );
    }
    Ok(())
}

#[test]
fn offline_previews_keep_source_after_reopen() -> Result<()> {
    let chart = r#"---
title: Publishing
config:
  theme: forest
---
%%{init: {'flowchart': {'rankSpacing': 65}}}%%
flowchart LR
 A[🌱] --> B"#;
    let math = r"\frac{1}{2}";
    for domain in [Domain::Tasks, Domain::Notes, Domain::Journal] {
        let scratch = tempfile::tempdir().unwrap();
        let file = scratch.path().join("test.sqlite");
        let open = || Store::open_encrypted(file.to_str().unwrap(), domain, &[37; 32]);
        let mut db = open()?;
        db.capture(
            &json!({"now":1,"data":json!([{"id":"one","title":"A","body":"Draft"}]).to_string()}),
        )?;
        let mut row = db.get("one")?;
        row["body"] = json!("\u{fffc}\n\n\u{fffc}");
        let marks = json!([
            {"kind":"fence","start":0,"length":1,"value":"mermaid"},
            {"kind":"payload","start":0,"length":1,"value":json!(chart).to_string()},
            {"kind":"math","start":3,"length":1,"value":"2"},
            {"kind":"payload","start":3,"length":1,"value":json!(math).to_string()}
        ]);
        rich::set_runs(&mut row, serde_json::from_value(marks)?);
        rich::upgrade_document(&mut row)?;
        rich::upgrade_document(&mut row)?;
        row["revision"] = json!(2);
        row["modified"] = json!(2);
        db.save(&row)?;
        drop(db);
        let loaded = open()?.get("one")?;
        assert_eq!(loaded["body"], row["body"]);
        assert_eq!(
            rich::export(&loaded)["body"],
            format!("```mermaid\n{chart}\n```\n\n$${math}$$")
        );
    }
    Ok(())
}

#[test]
fn valid_v1_is_migrated_on_upgrade_without_manual_recovery() -> Result<()> {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("notes.sqlite");
    let open = || Store::open(path.to_str().unwrap(), Domain::Notes);
    drop(open()?);
    let raw = rusqlite::Connection::open(&path)?;
    raw.pragma_update(None, "user_version", 12)?;
    for (id, length) in [("one", 2), ("two", 2)] {
        let row = json!({"id":id,"revision":1,"modified":1,"title":id,"folder":"","pinned":false,
            "trashed":false,"links":[],"body":"🌱","richVersion":1,
            "richRuns":[{"kind":"bold","start":0,"length":length,"value":"1"}]});
        raw.execute("INSERT INTO notes VALUES(?,1,?)", [id, &row.to_string()])?;
    }
    let store = open()?;
    assert_eq!(store.get("one")?["richVersion"], 3);
    assert_eq!(store.get("two")?["richVersion"], 3);
    assert_eq!(
        haru_model::rich::export(&store.get("one")?)["body"],
        "**🌱**"
    );
    Ok(())
}
