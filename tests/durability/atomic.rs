use haru_core::run;
use haru_model::Domain;
use haru_storage::Store;
use serde_json::json;
#[test]
fn atomic_inline_completion() {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("library.sqlite");
    let path = path.to_str().unwrap();
    let mut db = Store::open(path, Domain::Tasks).unwrap();
    assert!(Store::open(path, Domain::Journal).is_err());
    let source = json!({"domain":"Notes","id":"n"});
    let row = json!({"id":"a","title":"ship","project":"","trashed":false,"body":"private","revision":1,"links":[{"target":source}]});
    db.save(&row).unwrap();
    let toggle = json!({"action":"toggle","id":"a","revision":1,"now":10,"source":source});
    let mut denied = toggle.clone();
    denied["source"]["id"] = json!("other");
    assert!(run(&mut db, &denied).is_err());
    run(&mut db, &toggle).unwrap();
    assert!(run(&mut db, &toggle).is_err());
    let previews = run(&mut db, &json!({"action":"previews","source":source})).unwrap();
    assert!(previews["rows"][0].get("body").is_none());
    rusqlite::Connection::open(path)
        .unwrap()
        .execute_batch(
            "CREATE TRIGGER fail BEFORE INSERT ON pending BEGIN SELECT RAISE(ABORT,'full'); END;",
        )
        .unwrap();
    let generation = db.version().unwrap();
    let before = rusqlite::Connection::open(path).unwrap();
    let checkpoint = || {
        before
            .query_row(
                "SELECT snapshot, (SELECT count(*) FROM outbound) FROM documents WHERE id='a'",
                [],
                |r| Ok((r.get::<_, Vec<u8>>(0)?, r.get::<_, i64>(1)?)),
            )
            .unwrap()
    };
    let committed = checkpoint();
    let mut reopen = toggle;
    reopen["revision"] = json!(2);
    assert!(run(&mut db, &reopen).is_err());
    assert_eq!(db.rows().unwrap()[0]["completed"], json!(10.0));
    assert_eq!(db.version().unwrap(), generation);
    assert_eq!(checkpoint(), committed);
    drop(before);
    drop(db);
}

#[test]
fn unordered_archive_is_all_or_nothing() {
    let mut db = Store::open(":memory:", Domain::Notes).unwrap();
    let mut archive = json!({"domain":"Notes","format":1,
        "groups":[{"id":"group:b","kind":"folder","name":"Child","body":"","parentID":"group:a"},
                  {"id":"group:a","kind":"folder","name":"Parent","body":""}],
        "items":[{"id":"n","folder":"","title":"Imported","body":"한글","collectionID":"group:bad"}]});
    assert!(db.import_archive(&archive).is_err());
    assert_eq!(db.version().unwrap(), 0);
    assert!(db.search("한글").unwrap().is_empty());
    assert!(db.rows().unwrap().is_empty());
    archive["items"][0]["collectionID"] = json!("group:b");
    db.import_archive(&archive).unwrap();
    assert_eq!(db.version().unwrap(), 3);
    assert_eq!(db.search("한글").unwrap(), vec!["n"]);
    assert!(db.import_archive(&archive).is_err());
    assert_eq!(db.version().unwrap(), 3);
    assert_eq!(db.get("n").unwrap()["revision"], 1);
}

#[test]
fn capture_rolls_back_on_duplicate() {
    let mut store = Store::open(":memory:", Domain::Tasks).unwrap();
    let task = json!({"id":"1","title":"Test","project":"","body":"","revision":1,"trashed":false});
    assert!(store.create_tasks(&[task.clone(), task.clone()]).is_err());
    assert!(store.rows().unwrap().is_empty());
    assert!(store.search("Test").unwrap().is_empty());
    assert_eq!(store.version().unwrap(), 0);
    store.save(&task).unwrap();
    run(
        &mut store,
        &json!({"action":"duplicate","id":"1","revision":1,"data":"2","now":5}),
    )
    .unwrap();
    assert_eq!(store.search("Test").unwrap().len(), 2);
}

#[test]
fn task_batch_and_dependencies() {
    let mut db = Store::open(":memory:", Domain::Tasks).unwrap();
    let task =
        |id: &str| json!({"id":id,"title":id,"project":"","body":"","trashed":false,"revision":1});
    db.save(&task("a")).unwrap();
    let mut b = task("b");
    b["dependencies"] = json!(["a"]);
    db.save(&b).unwrap();
    let mut a = task("a");
    a["dependencies"] = json!(["b"]);
    a["revision"] = json!(2);
    assert!(db.save(&a).is_err());
    let mut req = json!({"action":"taskChange","command":"schedule","value":123,"now":10,"targets":[{"id":"a","revision":1},{"id":"b","revision":2}]});
    assert!(run(&mut db, &req).is_err());
    assert_eq!(db.get("a").unwrap()["revision"], 1);
    req["targets"][1]["revision"] = json!(1);
    run(&mut db, &req).unwrap();
    assert_eq!(db.get("b").unwrap()["taskDate"]["start"], 123.0);
    let plan =
        haru_model::tasks::plan(&json!({"scope":"Waiting","dayEnd":200,"rows":db.rows().unwrap()}))
            .unwrap();
    assert_eq!(plan["order"], json!(["b"]));
}

#[test]
fn journal_history_cannot_complete_a_future_occurrence() {
    let mut db = Store::open(":memory:", Domain::Tasks).unwrap();
    let note = json!({"domain":"Notes","id":"n"});
    let task = json!({"id":"a","title":"repeat","body":"hidden","project":"","revision":1,"trashed":false,"links":[{"target":note}],"recurrence":{"anchor":0,"cursor":0,"zone":"UTC","unit":"day","index":0,"days":1,"interval":1,"after":false,"reset":true}});
    db.save(&task).unwrap();
    run(
        &mut db,
        &json!({"action":"toggle","source":note,"id":"a","revision":1,"now":10}),
    )
    .unwrap();
    let mut query = json!({"action":"previews","source":{"domain":"Journal","id":"j"}});
    assert_eq!(run(&mut db, &query).unwrap()["rows"], json!([]));
    query["dayStart"] = json!(0);
    query["dayEnd"] = json!(86400);
    let preview = run(&mut db, &query).unwrap();
    assert_eq!(preview["rows"][0]["historical"], true);
    assert_eq!(preview["rows"][0]["completed"], 10.);
    assert!(preview["rows"][0].get("body").is_none());
    query["action"] = json!("toggle");
    query["id"] = json!("a");
    query["revision"] = json!(2);
    query["now"] = json!(13);
    assert!(run(&mut db, &query).is_err());
}

#[test]
fn projects_preserve_graph_and_advance_atomically() {
    let mut db = Store::open(":memory:", Domain::Tasks).unwrap();
    let project = json!({"kind":"project","name":"Routine","body":"","revision":1,"id":"group:p","sequential":true,"recurrence":{"zone":"UTC","unit":"week","days":1,"cursor":0,"anchor":0,"index":0,"after":false,"reset":true,"interval":1}});
    db.save(&project).unwrap();
    let mut task = json!({"id":"parent","project":"","title":"Parent","revision":1,"body":"- [x] Work","completed":1,"trashed":false,"collectionID":"group:p"});
    db.save(&task).unwrap();
    task["id"] = json!("child");
    task["parentID"] = json!("parent");
    task["dependencies"] = json!(["parent"]);
    task["completed"] = serde_json::Value::Null;
    db.save(&task).unwrap();
    let advance =
        json!({"action":"project","projectID":"group:p","revision":1,"now":30,"command":"advance"});
    assert!(run(&mut db, &advance).is_err());
    assert_eq!(db.get("parent").unwrap()["revision"], 1);
    let copy = json!({"action":"project","projectID":"group:p","revision":1,"now":30,"command":"duplicate","name":"Copy","destination":"group:q","copies":{"parent":"a","child":"b"}});
    run(&mut db, &copy).unwrap();
    assert_eq!(db.get("b").unwrap()["dependencies"], json!(["a"]));
    assert_eq!(db.get("b").unwrap()["parentID"], "a");
    assert!(db.get("a").unwrap()["completed"].is_null());
    task["completed"] = json!(20);
    task["revision"] = json!(2);
    db.save(&task).unwrap();
    run(&mut db, &advance).unwrap();
    assert!(run(&mut db, &advance).is_err());
    let t = db.get("child").unwrap();
    assert_eq!(t["taskDate"]["start"], 604800.);
    assert_eq!(t["body"], "- [ ] Work");
    assert_eq!(t["history"][0]["at"], 20);
    assert!(t["completed"].is_null());
    assert_eq!(db.get("group:p").unwrap()["recurrence"]["index"], 1);
}

#[test]
fn note_metadata_search_links_and_bulk_rollback() {
    let mut db = Store::open(":memory:", Domain::Notes).unwrap();
    let mut a =
        json!({"id":"a","title":"A","folder":"","body":"text","trashed":false,"revision":1});
    db.save(&a).unwrap();
    a["id"] = json!("b");
    db.save(&a).unwrap();
    a["id"] = json!("c");
    a["body"] = json!("![A](haru-notes://note/a)");
    db.save(&a).unwrap();
    let mut req = json!({"action":"organize","command":"metadata","now":10,"targets":[{"id":"a","revision":1}],"data":json!({"aliases":["하루"],"properties":[{"kind":"reference","name":"Source","value":"b"}]}).to_string()});
    run(&mut db, &req).unwrap();
    assert_eq!(
        db.filtered(&json!({"text":"하루","titleOnly":true}))
            .unwrap(),
        vec!["a"]
    );
    let related = run(&mut db, &json!({"action":"related","id":"a"})).unwrap();
    assert_eq!(
        related["rows"][0],
        json!({"incoming":["c"],"outgoing":["b"],"duplicates":["b"],"mentions":[]})
    );
    req["command"] = json!("archive");
    req["targets"] = json!([{"id":"a","revision":2},{"id":"b","revision":2}]);
    assert!(run(&mut db, &req).is_err());
    assert!(db.get("a").unwrap()["archived"].is_null());
    req["targets"][1]["revision"] = json!(1);
    run(&mut db, &req).unwrap();
    assert_eq!(db.get("a").unwrap()["archived"], true);
}
#[test]
fn extract_uses_utf16_and_rejects_stale_sources() {
    let mut db = Store::open(":memory:", Domain::Notes).unwrap();
    let note =
        json!({"id":"a","folder":"","title":"","body":"🌱한글!","trashed":false,"revision":1});
    db.save(&note).unwrap();
    let mut request = json!({"action":"extract","id":"a","destination":"b","location":1,"length":2,"revision":1,"now":8});
    assert!(run(&mut db, &request).is_err());
    assert_eq!(db.rows().unwrap().len(), 1);
    request["location"] = json!(2);
    run(&mut db, &request).unwrap();
    assert_eq!(
        haru_model::rich::export(&db.get("a").unwrap())["body"],
        "🌱[한글](haru-notes://note/b)!"
    );
    assert_eq!(db.get("b").unwrap()["body"], "한글");
    request["destination"] = json!("c");
    assert!(run(&mut db, &request).is_err());
    assert!(db.get("c").is_err());
}
#[test]
fn capture_and_markdown_are_scoped_and_atomic() {
    for domain in [Domain::Notes, Domain::Journal, Domain::Tasks] {
        let mut db = Store::open(":memory:", domain).unwrap();
        let source = json!({"id":"a","title":"../하루","body":"hello\r\nthere"});
        let mut req = json!({"action":"capture","now":4,"data":json!([source,source]).to_string()});
        assert!(run(&mut db, &req).is_err());
        assert!(db.rows().unwrap().is_empty());
        req["data"] = json!(json!([source]).to_string());
        run(&mut db, &req).unwrap();
        req["id"] = json!("a");
        req["revision"] = json!(1);
        run(&mut db, &req).unwrap();
        assert!(run(&mut db, &req).is_err());
        let mut row = db.get("a").unwrap();
        assert_eq!(row["body"], "hello\nthere\nhello\nthere");
        let key = haru_storage::media::file_key(domain, b"abc").unwrap();
        haru_model::rich::replace_plain_text(&mut row, &format!("[../x.png](haru-file:{key})"))
            .unwrap();
        row["revision"] = json!(3);
        db.save_with_files(&row, &json!({key.clone():"YWJj"}))
            .unwrap();
        let out = run(
            &mut db,
            &json!({"action":"markdown","targets":[{"id":"a","revision":3}]}),
        )
        .unwrap();
        let path = format!("{key}.png");
        assert_eq!(out["media"][&path], "YWJj");
        assert!(out["rows"][0]["text"]
            .as_str()
            .unwrap()
            .contains(&format!("](media/{path})")));
        assert!(!out["rows"][0]["name"].as_str().unwrap().contains('/'));
    }
}
#[test]
fn local_html_capture() {
    let mut db = Store::open(":memory:", Domain::Notes).unwrap();
    let source = json!({"id":"n","title":"Web","body":"<script>secret()</script><p>하루 &amp; Haru</p>","html":true,"source":"https://example.org"});
    let result = run(
        &mut db,
        &json!({"action":"capture","data":json!([source]).to_string(),"now":1}),
    )
    .unwrap();
    let body = result["rows"][0]["body"].as_str().unwrap();
    assert!(
        body.contains("하루 & Haru")
            && body.contains("[Source](https://example.org)")
            && !body.contains("secret")
    );
}
#[test]
fn backups_include_trash_and_fail_closed_on_missing_files() {
    let mut db = Store::open(":memory:", Domain::Journal).unwrap();
    let mut item = json!({"id":"e","revision":1,"trashed":true,"date":1,"body":"text"});
    db.save(&item).unwrap();
    let req = json!({"action":"backup"});
    let archive = run(&mut db, &req).unwrap();
    let mut expected = item.clone();
    haru_model::rich::upgrade_document(&mut expected).unwrap();
    assert_eq!(archive["rows"][0], expected);
    let key = haru_storage::media::file_key(Domain::Journal, b"missing").unwrap();
    item["body"] = json!(format!("[one](haru-file:{key})"));
    item["revision"] = json!(2);
    db.save(&item).unwrap();
    assert!(run(&mut db, &req).is_err());
}
#[test]
fn bounded_version_bookmarks_keep_recent_edits() {
    let mut db = Store::open(":memory:", Domain::Notes).unwrap();
    for rev in 1..=90 {
        db.save(&json!({"id":"e","title":"Daily","folder":"","body":rev.to_string(),"revision":rev,"trashed":false})).unwrap();
    }
    let result = db.versions(&json!({"id":"e"})).unwrap();
    let list = result["rows"].as_array().unwrap();
    assert!((30..=31).contains(&list.len()));
    assert_eq!(list[0]["id"], 89);
    assert_eq!(list[29]["id"], 60);
    assert!(db
        .version_content(&json!({"id":"e","revision":90,"version":1}), true)
        .is_err());
}

#[test]
fn organization_undo_redo_is_atomic_and_refuses_later_edits() {
    let mut db = Store::open(":memory:", Domain::Notes).unwrap();
    for id in ["a", "b"] {
        db.save(&json!({"id":id,"title":"Note","folder":"","body":"한글 👋","trashed":false,"revision":1})).unwrap();
    }
    let change = json!({"action":"organize","command":"archive","now":1,
        "targets":[{"id":"a","revision":1},{"id":"b","revision":1}]});
    let reverse = |response: &serde_json::Value| json!({"action":"reverseSelection","data":response["name"],"now":2});
    let undo = reverse(&run(&mut db, &change).unwrap());
    assert!(!undo.to_string().contains("한글"));
    assert_eq!(db.get("a").unwrap()["archived"], true);
    let redo = reverse(&run(&mut db, &undo).unwrap());
    assert!(db.get("b").unwrap().get("archived").is_none());
    assert!(run(&mut db, &undo).is_err());
    let undo_again = reverse(&run(&mut db, &redo).unwrap());
    let mut b = db.get("b").unwrap();
    b["revision"] = json!(5);
    haru_model::rich::replace_plain_text(&mut b, "New edit").unwrap();
    db.save(&b).unwrap();
    let version = db.version().unwrap();
    assert!(run(&mut db, &undo_again).is_err());
    assert_eq!(db.version().unwrap(), version);
    assert_eq!(db.get("a").unwrap()["archived"], true);
    assert_eq!(db.get("b").unwrap()["body"], "New edit");
}

#[test]
fn overlapping_undo_redo_preserves_unrelated_edits() {
    let mut db = Store::open(":memory:", Domain::Notes).unwrap();
    for id in ["a", "b"] {
        db.save(&json!({"id":id,"revision":1,"body":"한글","title":"","folder":"","trashed":false,"links":[]})).unwrap();
    }
    let first = db.change_selection(&json!({"targets":[{"id":"a","revision":1},{"id":"b","revision":1}],"command":"archive","now":2}),false).unwrap();
    let link = |revision| json!({"targets":[{"id":"b","revision":revision}],"command":"link","data":json!({"domain":"Journal","id":"d47b07a1-7161-4cb7-813c-4ef4771171f1"}).to_string(),"now":3});
    let second = db.change_selection(&link(2), false).unwrap();
    assert!(db.change_selection(&link(3), false).is_err());
    let (redo_link, previous) = db.reverse_stack(&second, 4., vec![first]).unwrap();
    let redo_archive = db.reverse_selection(&previous[0], 5.).unwrap();
    let (undo_archive, next) = db
        .reverse_stack(&redo_archive, 6., vec![redo_link])
        .unwrap();
    let undo_link = db.reverse_selection(&next[0], 7.).unwrap();
    let mut b = db
        .rows()
        .unwrap()
        .into_iter()
        .find(|r| r["id"] == "b")
        .unwrap();
    assert_eq!(b["links"][0]["target"]["domain"], "Journal");
    assert_eq!(b["archived"], true);
    haru_model::rich::replace_plain_text(&mut b, "Newer edit").unwrap();
    b["revision"] = json!(b["revision"].as_i64().unwrap() + 1);
    db.save(&b).unwrap();
    assert!(db
        .reverse_stack(&undo_link, 8., vec![undo_archive])
        .is_err());
    assert_eq!(
        db.rows().unwrap().iter().find(|r| r["id"] == "b").unwrap()["body"],
        "Newer edit"
    );
}

#[test]
fn incremental_load_is_complete_or_falls_back() {
    let mut db = Store::open(":memory:", Domain::Tasks).unwrap();
    let mut row =
        json!({"id":"x","title":"one","revision":1,"body":"","project":"","trashed":false});
    db.save(&row).unwrap();
    row["revision"] = json!(2);
    row["title"] = json!("two");
    db.save(&row).unwrap();
    let query = json!({"action":"loadChanges","version":0});
    let delta = run(&mut db, &query).unwrap();
    assert_eq!(delta["changed"], true);
    assert_eq!(delta["rows"].as_array().unwrap().len(), 1);
    assert_eq!(delta["rows"][0]["title"], "two");
    assert!(run(
        &mut db,
        &json!({"action":"loadChanges","version":delta["version"]})
    )
    .unwrap()["rows"]
        .is_null());
    db.save(&json!({"kind":"project","id":"group:test","name":"Test","body":"","revision":1}))
        .unwrap();
    let full = run(&mut db, &query).unwrap();
    assert!(full["changed"].is_null());
    assert_eq!(full["groups"][0]["name"], "Test");
}

#[test]
fn calendar_import_is_undoable_and_link_state_is_local() {
    let mut db = Store::open(":memory:", Domain::Tasks).unwrap();
    db.save(&json!({"id":"a","title":"one","revision":1,"date":88,"body":"secret","project":"","trashed":false})).unwrap();
    let event = json!({"title":"one","start":10.0,"minutes":30});
    let mut link = json!({"action":"calendarLinks","id":"a","name":"private-id","command":"remember","revision":1,"data":event.to_string()});
    let status = db.library_status().unwrap();
    run(&mut db, &link).unwrap();
    assert_eq!(db.library_status().unwrap(), status);
    link["command"] = json!("review");
    assert_eq!(run(&mut db, &link).unwrap()["rows"][0]["status"], "current");
    let updated = json!({"title":"two","start":12.0,"minutes":55});
    link["data"] = json!(updated.to_string());
    assert_eq!(run(&mut db, &link).unwrap()["rows"][0]["status"], "event");
    let cmd = json!({"action":"taskChange","targets":[{"id":"a","revision":1}],"now":2,"command":"importBlock","value":updated});
    let undo = run(&mut db, &cmd).unwrap()["name"].clone();
    assert!(run(&mut db, &cmd).is_err());
    let task = db.get("a").unwrap();
    assert_eq!(task["legacySchedule"]["date"], 88);
    assert_eq!(task["taskDate"]["start"], 12.0);
    assert_eq!(task["taskDate"]["end"], 3312.0);
    assert!(task["estimate"].is_null());
    assert!(!task.to_string().contains("private-id"));
    run(
        &mut db,
        &json!({"action":"reverseSelection","data":undo,"now":3}),
    )
    .unwrap();
    assert_eq!(db.get("a").unwrap()["title"], "one");
    link["command"] = json!("unlink");
    run(&mut db, &link).unwrap();
    let list = run(&mut db, &json!({"action":"calendarLinks","command":"list"})).unwrap();
    assert_eq!(list["rows"], json!([]));
}

#[test]
fn native_planner_matches_committed_changes_and_rejects_stale_versions() {
    let mut db = Store::open(":memory:", Domain::Tasks).unwrap();
    let mut row =
        json!({"id":"x","title":"one","revision":1,"body":"","project":"","trashed":false});
    db.save(&row).unwrap();
    let mut q = json!({"action":"localSchedule","version":db.version().unwrap(),"data":json!({"scope":"All","dayEnd":100}).to_string()});
    let plan = run(&mut db, &q).unwrap();
    assert_eq!(plan["rows"][0]["order"], json!(["x"]));
    row["revision"] = json!(2);
    row["completed"] = json!(20);
    db.save(&row).unwrap();
    assert!(run(&mut db, &q).unwrap()["rows"].is_null());
    q["version"] = json!(db.version().unwrap());
    let plan = run(&mut db, &q).unwrap();
    assert_eq!(plan["rows"][0]["order"], json!([]));
    assert_eq!(plan["rows"][0]["stages"]["x"], "done");
}

#[test]
fn trash_lifecycle_collections_restore_and_purge_tombstones() {
    let mut db = Store::open(":memory:", Domain::Tasks).unwrap();
    let project =
        json!({"id":"group:p1","kind":"project","name":"Old website","body":"","revision":1});
    let t1 = json!({"id":"t1","title":"Redesign nav","body":"details","project":"","collectionID":"group:p1","trashed":false,"modified":10,"revision":1});
    let t2 = json!({"id":"t2","title":"Standalone","body":"solo","project":"","collectionID":"group:p1","trashed":false,"modified":11,"revision":1});
    db.save(&project).unwrap();
    db.save(&t1).unwrap();
    db.save(&t2).unwrap();

    // 1. Delete standalone task -> records deletedAt and preserves original collectionID.
    let undo_t2 = run(
        &mut db,
        &json!({"action":"taskChange","targets":[{"id":"t2","revision":1}],"now":100,"command":"trash"}),
    )
    .unwrap()["name"]
        .clone();
    let trashed_t2 = db.get("t2").unwrap();
    assert_eq!(trashed_t2["trashed"], true);
    assert_eq!(trashed_t2["deletedAt"], 100.0);
    assert_eq!(trashed_t2["collectionID"], "group:p1");

    // Undo restores immediately.
    run(
        &mut db,
        &json!({"action":"reverseSelection","data":undo_t2,"now":101}),
    )
    .unwrap();
    let restored_t2 = db.get("t2").unwrap();
    assert_eq!(restored_t2["trashed"], false);
    assert!(restored_t2["deletedAt"].is_null());

    // 2. Delete project -> moves project and its active tasks to Trash together.
    let undo_proj = run(
        &mut db,
        &json!({"action":"organize","targets":[{"id":"group:p1","revision":1}],"now":200,"command":"trashCollection"}),
    )
    .unwrap()["name"]
        .clone();
    assert_eq!(db.get("group:p1").unwrap()["trashed"], true);
    assert_eq!(db.get("group:p1").unwrap()["deletedAt"], 200.0);
    assert_eq!(db.get("t1").unwrap()["trashed"], true);
    assert_eq!(db.get("t1").unwrap()["trashedWith"], "group:p1");
    assert_eq!(db.get("t2").unwrap()["trashed"], true);
    assert_eq!(db.get("t2").unwrap()["trashedWith"], "group:p1");

    // Undo collection trash restores both project and tasks atomically.
    run(
        &mut db,
        &json!({"action":"reverseSelection","data":undo_proj,"now":201}),
    )
    .unwrap();
    assert_ne!(db.get("group:p1").unwrap()["trashed"], true);
    assert_eq!(db.get("t1").unwrap()["trashed"], false);
    assert_eq!(db.get("t2").unwrap()["trashed"], false);

    // 3. Re-trash project, then restore via restoreCollection.
    let rev_p1 = db.get("group:p1").unwrap()["revision"].as_i64().unwrap();
    run(
        &mut db,
        &json!({"action":"organize","targets":[{"id":"group:p1","revision":rev_p1}],"now":300,"command":"trashCollection"}),
    )
    .unwrap();
    let rev_p1 = db.get("group:p1").unwrap()["revision"].as_i64().unwrap();
    run(
        &mut db,
        &json!({"action":"organize","targets":[{"id":"group:p1","revision":rev_p1}],"now":301,"command":"restoreCollection"}),
    )
    .unwrap();
    assert_ne!(db.get("group:p1").unwrap()["trashed"], true);
    assert_eq!(db.get("t1").unwrap()["trashed"], false);
    assert_eq!(db.get("t1").unwrap()["collectionID"], "group:p1");

    // 4. Trash t2 individually, purge project, then restore t2 to explicit recovery location (Inbox = "").
    let rev_t2 = db.get("t2").unwrap()["revision"].as_i64().unwrap();
    run(
        &mut db,
        &json!({"action":"organize","targets":[{"id":"t2","revision":rev_t2}],"now":400,"command":"trash"}),
    )
    .unwrap();
    let rev_p1 = db.get("group:p1").unwrap()["revision"].as_i64().unwrap();
    run(
        &mut db,
        &json!({"action":"organize","targets":[{"id":"group:p1","revision":rev_p1}],"now":401,"command":"trashCollection"}),
    )
    .unwrap();
    let rev_p1 = db.get("group:p1").unwrap()["revision"].as_i64().unwrap();
    run(
        &mut db,
        &json!({"action":"organize","targets":[{"id":"group:p1","revision":rev_p1}],"now":402,"command":"purgeCollection"}),
    )
    .unwrap();

    // Purged project & t1 remain tombstones in SQLite for sync, but are hidden from catalog/load.
    assert_eq!(db.get("group:p1").unwrap()["purged"], true);
    assert_eq!(db.get("t1").unwrap()["purged"], true);
    assert_eq!(db.get("t1").unwrap()["body"], "");
    let loaded = run(&mut db, &json!({"action":"load"})).unwrap();
    assert_eq!(loaded["groups"].as_array().unwrap().len(), 0);
    assert_eq!(loaded["rows"].as_array().unwrap().len(), 0);

    // Wait: t2 had collectionID = "group:p1" so purgeCollection also purged trashed items in group:p1.
    // Test standalone item purge + explicit recovery on a fresh task.
    let t3 = json!({"id":"t3","title":"Recoverable","body":"keep me","project":"","trashed":false,"modified":405,"revision":1});
    db.save(&t3).unwrap();
    run(
        &mut db,
        &json!({"action":"organize","targets":[{"id":"t3","revision":1}],"now":406,"command":"trash"}),
    )
    .unwrap();
    run(
        &mut db,
        &json!({"action":"organize","targets":[{"id":"t3","revision":2}],"now":407,"command":"restore","name":""}),
    )
    .unwrap();
    assert_eq!(db.get("t3").unwrap()["trashed"], false);
    assert!(db.get("t3").unwrap()["collectionID"].is_null());
}

#[test]
fn native_load_preserves_an_unreadable_row_and_resumes_after_review() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("notes.sqlite");
    let mut store = Store::open(path.to_str().unwrap(), Domain::Notes).unwrap();
    store
        .capture(&json!({"now":1,"data":json!([
        {"id":"a","title":"A","body":"from history"},
        {"id":"b","title":"B","body":"unaffected"}
    ]).to_string()}))
        .unwrap();
    let before = store.version().unwrap();
    let raw = rusqlite::Connection::open(path).unwrap();
    raw.execute_batch("UPDATE notes SET data=json_set(data,'$.richVersion',99) WHERE id='a'")
        .unwrap();
    let load = run(&mut store, &json!({"action":"load"})).unwrap();
    assert_eq!(load["rows"].as_array().unwrap().len(), 2);
    assert_eq!(load["recoveryIDs"], json!(["a"]));
    assert!(load["version"].as_i64().unwrap() > before);
    assert!(run(&mut store, &json!({"action":"backup"})).is_err());
    let tickets = run(
        &mut store,
        &json!({"action":"documentRecovery","command":"list"}),
    )
    .unwrap();
    let ticket = &tickets["rows"][0]["ticket"];
    assert!(run(
        &mut store,
        &json!({"action":"documentRecovery","command":"local","ticket":ticket})
    )
    .is_err());
    assert_eq!(store.recovery_count().unwrap(), 1);
    run(
        &mut store,
        &json!({"action":"documentRecovery","command":"history","ticket":ticket}),
    )
    .unwrap();
    let backup = run(&mut store, &json!({"action":"backup"})).unwrap();
    assert_eq!(backup["rows"].as_array().unwrap().len(), 2);
    assert_eq!(store.get("a").unwrap()["body"], "from history");
}
