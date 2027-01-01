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
        row["revision"] = json!(2);
        row["modified"] = json!(2);
        db.save(&row)?;
        drop(db);
        let mut db = open()?;
        let before = db.get("one")?;
        assert_eq!(before["body"], "☐ Ready 🌱\nDocs\n한글");
        assert_eq!(rich::export(&before)["body"], legacy);
        let mut bad = before.clone();
        bad["revision"] = json!(3);
        bad["richBlocks"][0]["marks"][0]["length"] = json!(u64::MAX);
        assert!(db.save(&bad).is_err());
        assert_eq!(db.get("one")?, before);
        db.version_content(&json!({"id":"one","version":1,"revision":2,"now":3}), true)?;
        drop(db);
        let restored = open()?.get("one")?;
        assert_eq!(restored["body"], legacy);
        assert!(restored.get("richVersion").is_none());
    }
    Ok(())
}

#[test]
fn semantic_v3_storage_is_per_store_opt_in_and_reopens_typed_lists() -> Result<()> {
    use haru_model::editor_v3::{DocumentV3, InlineMark, MarkKind, Node, NodeId, NodeKind, TextContent};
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
        id: NodeId::new("list"),
        kind: NodeKind::Checklist {
            items: vec![Node {
                id: NodeId::new("item"),
                kind: NodeKind::ListItem {
                    checked: Some(true),
                    children: vec![Node {
                        id: NodeId::new("text"),
                        kind: NodeKind::Paragraph {
                            content: TextContent {
                                text: "Persisted task".into(),
                                marks: vec![InlineMark { start: 0, length: 9, kind: MarkKind::Bold }],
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
    assert!(
        store.save(&row).is_err(),
        "V3 writes stay disabled by default"
    );
    store.set_editor_v3_enabled(true);
    peer.set_editor_v3_enabled(true);
    let mut legacy_v2 = store.get("note-v3")?;
    rich::Fragment::from_row(&legacy_v2)?.write(&mut legacy_v2);
    legacy_v2["revision"] = json!(2);
    assert!(store.save(&legacy_v2).is_err(), "V2 writes are rejected after V3 cutover");
    store.sync(&json!({"action":"syncBind","account":"v3-test"}))?;
    peer.sync(&json!({"action":"syncBind","account":"v3-test"}))?;
    let mut mismatched_body = row.clone();
    mismatched_body["body"] = json!("Persisted task");
    assert!(store.save(&mismatched_body).is_err(), "supported V3 bodies must match native projection");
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
    assert!(store.search("Persisted task")?.contains(&"note-v3".to_owned()));
    let mut downgrade = store.get("note-v3")?;
    downgrade["richVersion"] = json!(2);
    downgrade.as_object_mut().unwrap().remove("richDocumentV3");
    downgrade["revision"] = json!(3);
    assert!(store.save(&downgrade).is_err(), "V3 rows cannot be overwritten by V2 data");
    let mut malformed = store.get("note-v3")?;
    malformed["richDocumentV3"] = json!({"version": 3, "nodes": "not-an-array"});
    malformed["revision"] = json!(3);
    assert!(store.save(&malformed).is_err(), "malformed semantic payloads fail closed");
    store.capture(&json!({"now":2,"data":json!([{"id":"v3-only","title":"Object","body":"plain"}]).to_string()}))?;
    let mut unsupported = store.get("v3-only")?;
    unsupported["revision"] = json!(2);
    unsupported["body"] = json!("\u{fffc}");
    unsupported["richVersion"] = json!(3);
    unsupported["richDocumentV3"] = serde_json::to_value(DocumentV3::new(vec![Node {
        id: NodeId::new("equation"),
        kind: NodeKind::Equation { source: "E=mc^2".into(), display: true },
    }]))?;
    store.save(&unsupported)?;
    let unsupported_reopen = store.get("v3-only")?;
    assert!(unsupported_reopen.get("richBlocks").is_none());
    assert_eq!(unsupported_reopen["richDocumentV3"]["nodes"][0]["kind"], "equation");
    drop(store);

    let mut source = Store::open(file.to_str().unwrap(), Domain::Notes)?;
    source.set_editor_v3_enabled(true);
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
    assert!(!legacy.editor_v3_enabled());
    assert!(legacy.get("note-v3").is_err(), "V2 reader rejects V3 rows");
    legacy.set_editor_v3_enabled(true);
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
    first.set_editor_v3_enabled(true);
    second.set_editor_v3_enabled(true);
    first.capture(&json!({"now":1,"data":json!([{"id":"concurrent","title":"V3","body":"start"}]).to_string()}))?;
    first.sync(&json!({"action":"syncBind","account":"v3-concurrent"}))?;
    second.sync(&json!({"action":"syncBind","account":"v3-concurrent"}))?;
    let list_doc = |checked, text: &str| DocumentV3::new(vec![Node {
        id: NodeId::new("list"),
        kind: NodeKind::Checklist { items: vec![Node {
            id: NodeId::new("item"),
            kind: NodeKind::ListItem { checked: Some(checked), children: vec![Node {
                id: NodeId::new("text"),
                kind: NodeKind::Paragraph { content: TextContent::plain(text) },
            }] },
        }] },
    }]);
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
    for packet in first.sync(&json!({"action":"syncPending","account":"v3-concurrent"}))?["records"].as_array().unwrap() {
        second.sync(&json!({"action":"syncImport","account":"v3-concurrent","name":packet["name"],"payload":packet["payload"]}))?;
    }
    for packet in second.sync(&json!({"action":"syncPending","account":"v3-concurrent"}))?["records"].as_array().unwrap() {
        first.sync(&json!({"action":"syncImport","account":"v3-concurrent","name":packet["name"],"payload":packet["payload"]}))?;
    }
    let merged_first = first.get("concurrent")?;
    let merged_second = second.get("concurrent")?;
    assert_eq!(merged_first["richDocumentV3"], merged_second["richDocumentV3"]);
    assert_eq!(merged_first["body"], merged_second["body"]);
    assert_eq!(merged_first["richBlocks"], merged_second["richBlocks"]);
    drop(first);
    drop(second);
    let mut reopened = Store::open(first_path.to_str().unwrap(), Domain::Notes)?;
    reopened.set_editor_v3_enabled(true);
    assert_eq!(reopened.get("concurrent")?["richDocumentV3"], merged_first["richDocumentV3"]);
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
        rich::Fragment::from_row(&row)?.write(&mut row);
        let mut doc = haru_replica::Document::restore(None)?;
        let change = doc.edit(Domain::Notes, &row, 1)?;
        doc = haru_replica::Document::restore(Some(&change.snapshot))?;
        let projected = doc.project(Domain::Notes, "one", 2)?;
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
        rich::Fragment::from_row(&projected)?.write(&mut second);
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
        rich::Fragment::from_row(&row)?.write(&mut row);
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
    assert_eq!(store.get("one")?["richVersion"], 2);
    assert_eq!(store.get("two")?["richVersion"], 2);
    assert_eq!(
        haru_model::rich::export(&store.get("one")?)["body"],
        "**🌱**"
    );
    Ok(())
}
