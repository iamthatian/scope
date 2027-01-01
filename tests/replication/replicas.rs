use haru_model::Domain;
use haru_storage::Store;
use rusqlite::Connection;
use serde_json::{json, Value};

fn open(path: &str, d: Domain) -> Store {
    let mut db = Store::open(path, d).unwrap();
    db.sync(&json!({"action":"syncBind","account":"owner"}))
        .unwrap();
    db
}
fn pending(db: &mut Store) -> Vec<Value> {
    db.sync(&json!({"action":"syncPending","account":"owner"}))
        .unwrap()["records"]
        .as_array()
        .unwrap()
        .clone()
}
fn receive(db: &mut Store, r: &Value) -> haru_model::Result<Value> {
    db.sync(
        &json!({"action":"syncImport","account":"owner","name":r["name"],"payload":r["payload"]}),
    )
}
fn ack(db: &mut Store, records: &[Value]) {
    let names = records.iter().map(|r| &r["name"]).collect::<Vec<_>>();
    db.sync(&json!({"action":"syncAck","account":"owner","names":names}))
        .unwrap();
}
fn materialized(mut row: Value) -> Value {
    haru_model::rich::upgrade_document(&mut row).unwrap();
    row
}
fn row(d: Domain) -> Value {
    let mut data = json!({"id":"e","revision":1,"modified":1.0,"trashed":false,"body":"한글\n🍀\nend","links":[]});
    match d {
        Domain::Notes => {
            data["title"] = json!("title");
            data["folder"] = json!("");
            data["pinned"] = json!(false);
        }
        Domain::Tasks => {
            data["title"] = json!("title");
            data["project"] = json!("");
            data["pinned"] = json!(false);
        }
        Domain::Journal => data["date"] = json!(2.0),
    }
    data
}
#[test]
fn convergence() {
    for domain in [Domain::Notes, Domain::Journal, Domain::Tasks] {
        let mut a = open(":memory:", domain);
        let mut b = open(":memory:", domain);
        let mut initial = materialized(row(domain));
        a.save(&initial).unwrap();
        let first = pending(&mut a);
        assert_eq!(first, pending(&mut a));
        receive(&mut b, &first[0]).unwrap();
        receive(&mut b, &first[0]).unwrap();
        assert_eq!(b.get("e").unwrap(), initial);
        assert!(pending(&mut b).is_empty());
        haru_model::rich::replace_plain_text(&mut initial, "start\n한글\n🍀\nend").unwrap();
        initial["revision"] = json!(2);
        initial["trashed"] = json!(true);
        a.save(&initial).unwrap();
        ack(&mut a, &first);
        let mut remote = b.get("e").unwrap();
        haru_model::rich::replace_plain_text(&mut remote, "한글\n🍀\nend\n끝").unwrap();
        remote["revision"] = json!(2);
        if domain == Domain::Tasks {
            remote["completed"] = json!(4);
        }
        b.save(&remote).unwrap();
        let left = pending(&mut a);
        let right = pending(&mut b);
        assert_eq!(left.len(), 1);
        receive(&mut b, &left[0]).unwrap();
        receive(&mut a, &right[0]).unwrap();
        assert_eq!(a.get("e").unwrap(), b.get("e").unwrap());
        let merged = a.get("e").unwrap();
        assert_eq!(merged["body"], "start\n한글\n🍀\nend\n끝");
        assert_eq!(merged["trashed"], true);
        if domain == Domain::Tasks {
            assert_eq!(merged["completed"], 4);
        }
        ack(&mut a, &left);
        ack(&mut b, &right);
        assert!(pending(&mut a).is_empty() && pending(&mut b).is_empty());
    }
}
#[test]
fn durable_gaps_and_account_fence() {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("library.sqlite");
    let p = path.to_str().unwrap();
    let mut a = open(":memory:", Domain::Notes);
    let mut v = row(Domain::Notes);
    for i in 1..=5 {
        v["revision"] = json!(i);
        v["body"] = json!(format!("v{i}"));
        a.save(&v).unwrap();
    }
    let records = pending(&mut a);
    for r in records[1..].iter().rev() {
        let mut b = open(p, Domain::Notes);
        receive(&mut b, r).unwrap();
        assert!(b.rows().unwrap().is_empty());
    }
    let mut b = open(p, Domain::Notes);
    receive(&mut b, &records[0]).unwrap();
    assert_eq!(b.get("e").unwrap()["body"], "v5");
    assert!(b
        .sync(&json!({"action":"syncBind","account":"another"}))
        .is_err());
    assert!(b
        .sync(&json!({"action":"syncPending","account":"another"}))
        .is_err());
    let mut invalid = records[0].clone();
    invalid["name"] = json!("bad");
    assert!(receive(&mut b, &invalid).is_err());
    let db = Connection::open(p).unwrap();
    assert_eq!(
        db.query_row(
            "SELECT count(*) FROM inbox WHERE error IS NOT NULL",
            [],
            |r| r.get::<_, i64>(0)
        )
        .unwrap(),
        1
    );
    drop(b);
    drop(db);
}
#[test]
fn migrate_and_reopen() {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("library.sqlite");
    let p = path.to_str().unwrap();
    let db = Connection::open(p).unwrap();
    db.execute_batch("PRAGMA user_version=1; PRAGMA application_id=102; CREATE TABLE notes(id TEXT PRIMARY KEY,revision INTEGER NOT NULL,data TEXT NOT NULL);").unwrap();
    let value = row(Domain::Notes);
    db.execute("INSERT INTO notes VALUES('e',1,?)", [value.to_string()])
        .unwrap();
    drop(db);
    let mut migrated = open(p, Domain::Notes);
    let batch = pending(&mut migrated);
    assert_eq!(batch.len(), 1);
    drop(migrated);
    assert_eq!(pending(&mut open(p, Domain::Notes)), batch);
    let mut other = open(":memory:", Domain::Notes);
    receive(&mut other, &batch[0]).unwrap();
    assert_eq!(other.get("e").unwrap(), materialized(value.clone()));
}

#[test]
fn paged_outbox_does_not_lose_edits_during_upload() {
    let mut a = open(":memory:", Domain::Notes);
    let mut b = open(":memory:", Domain::Notes);
    let mut note = row(Domain::Notes);
    for revision in 1..=101 {
        note["revision"] = json!(revision);
        note["body"] = json!(format!("한글 {revision}"));
        a.save(&note).unwrap();
    }
    let batch = pending(&mut a);
    assert_eq!(batch.len(), 100);
    note["revision"] = json!(102);
    note["body"] = json!("한글 final");
    a.save(&note).unwrap();
    for packet in &batch {
        receive(&mut b, packet).unwrap();
    }
    ack(&mut a, &batch);
    ack(&mut a, &batch);
    let tail = pending(&mut a);
    assert_eq!(tail.len(), 2);
    for packet in &tail {
        receive(&mut b, packet).unwrap();
    }
    ack(&mut a, &tail);
    assert_eq!(b.get("e").unwrap(), materialized(note.clone()));
    assert!(pending(&mut a).is_empty() && pending(&mut b).is_empty());
}

fn group(id: &str, kind: &str) -> Value {
    json!({"id":format!("group:{id}"),"kind":kind,"name":id,"revision":1,"body":""})
}

#[test]
fn organization_merge() {
    for (domain, kind) in [
        (Domain::Notes, "folder"),
        (Domain::Tasks, "project"),
        (Domain::Journal, "journal"),
    ] {
        let mut a = open(":memory:", domain);
        let mut b = open(":memory:", domain);
        for g in [group("한국어", kind), group("a", "tag"), group("b", "tag")] {
            a.save(&g).unwrap();
        }
        let mut item = row(domain);
        item["collectionID"] = json!("group:한국어");
        a.save(&item).unwrap();
        let seed = pending(&mut a);
        for r in seed.iter().rev() {
            receive(&mut b, r).unwrap();
        }
        ack(&mut a, &seed);
        item["revision"] = json!(2);
        let mut other = item.clone();
        item["tagIDs"] = json!(["group:a"]);
        other["tagIDs"] = json!(["group:b"]);
        if domain == Domain::Tasks {
            item["planned"] = json!(20);
            item["duration"] = json!(30);
            other["date"] = json!(50);
            other["start"] = json!(10);
        }
        a.save(&item).unwrap();
        b.save(&other).unwrap();
        for r in pending(&mut a) {
            receive(&mut b, &r).unwrap();
        }
        for r in pending(&mut b) {
            receive(&mut a, &r).unwrap();
        }
        let merged = a.get("e").unwrap();
        assert_eq!(merged, b.get("e").unwrap());
        assert_eq!(merged["tagIDs"], json!(["group:a", "group:b"]));
        if domain == Domain::Tasks {
            assert_eq!(merged["planned"], 20);
            assert_eq!(merged["date"], 50);
            assert_eq!(merged["start"], 10);
            assert_eq!(merged["duration"], 30);
        }
    }
}

#[test]
fn hierarchy_and_legacy() {
    let mut db = open(":memory:", Domain::Notes);
    let mut note = row(Domain::Notes);
    note["folder"] = json!("기존");
    db.save(&note).unwrap();
    let load = json!({"action":"load"});
    let result = haru_core::run(&mut db, &load).unwrap();
    assert_eq!(result["rows"][0]["collectionID"], "legacy:기존");
    let mut folder = result["groups"][0].clone();
    folder["revision"] = json!(1);
    folder["name"] = json!("Renamed");
    db.save(&folder).unwrap();
    let mut child = group("child", "folder");
    child["parentID"] = folder["id"].clone();
    db.save(&child).unwrap();
    folder["revision"] = json!(2);
    folder["parentID"] = child["id"].clone();
    let version = db.version().unwrap();
    assert!(db.save(&folder).is_err());
    assert!(db.save(&group("bad", "area")).is_err());
    assert_eq!(db.version().unwrap(), version);
    let result = haru_core::run(&mut db, &load).unwrap();
    assert_eq!(result["rows"].as_array().unwrap().len(), 1);
    assert_eq!(
        haru_model::organization::paths(result["groups"].as_array().unwrap())["group:child"],
        "Renamed / child"
    );
}

#[test]
fn task_guards() {
    let mut db = open(":memory:", Domain::Tasks);
    let mut task = row(Domain::Tasks);
    db.save(&task).unwrap();
    let mut child = task.clone();
    child["id"] = json!("child");
    child["parentID"] = json!("e");
    db.save(&child).unwrap();
    task["revision"] = json!(2);
    task["parentID"] = json!("child");
    assert!(db.save(&task).is_err());
    task["parentID"] = Value::Null;
    task["duration"] = json!(-1);
    assert!(db.save(&task).is_err());
}

#[test]
fn literal_search_updates_after_sync() {
    for domain in [Domain::Notes, Domain::Journal, Domain::Tasks] {
        let mut a = open(":memory:", domain);
        let mut b = open(":memory:", domain);
        let mut v = row(domain);
        v["body"] = json!("한글로 쓴 文章と café 🍀 \"and\" 100% Привет");
        a.save(&v).unwrap();
        for r in pending(&mut a) {
            receive(&mut b, &r).unwrap();
        }
        for q in [
            "한글로",
            "글",
            "文章",
            "文章と",
            "cafe\u{301}",
            "🍀",
            "\"and\"",
            "100%",
            "ПРИВЕТ",
        ] {
            assert_eq!(b.search(q).unwrap(), vec!["e"], "{q}");
        }
        assert!(b.search("one OR two").unwrap().is_empty());
        v["revision"] = json!(2);
        v["body"] = json!("replacement");
        a.save(&v).unwrap();
        for r in pending(&mut a) {
            receive(&mut b, &r).unwrap();
        }
        assert!(b.search("한글로").unwrap().is_empty());
        assert_eq!(b.search("place").unwrap(), vec!["e"]);
    }
}

#[test]
fn tag_removal_does_not_erase_a_concurrent_addition() {
    let mut a = open(":memory:", Domain::Notes);
    let mut b = open(":memory:", Domain::Notes);
    let mut note = row(Domain::Notes);
    for tag in ["old", "new"] {
        a.save(&group(tag, "tag")).unwrap();
    }
    note["tagIDs"] = json!(["group:old"]);
    a.save(&note).unwrap();
    let initial = pending(&mut a);
    for record in &initial {
        receive(&mut b, record).unwrap();
    }
    ack(&mut a, &initial);
    note["revision"] = json!(2);
    note.as_object_mut().unwrap().remove("tagIDs");
    a.save(&note).unwrap();
    note["tagIDs"] = json!(["group:new", "group:old"]);
    b.save(&note).unwrap();
    for record in pending(&mut a) {
        receive(&mut b, &record).unwrap();
    }
    for record in pending(&mut b) {
        receive(&mut a, &record).unwrap();
    }
    assert_eq!(a.get("e").unwrap(), b.get("e").unwrap());
    assert_eq!(a.get("e").unwrap()["tagIDs"], json!(["group:new"]));
}

#[test]
fn upgrade_v2_preserves_history_and_indexes_existing_text() {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("library.sqlite");
    let p = path.to_str().unwrap();
    let mut note = row(Domain::Notes);
    note["folder"] = json!("Old project");
    let before = {
        let mut original = open(p, Domain::Notes);
        original.save(&note).unwrap();
        pending(&mut original)
    };
    let db = Connection::open(p).unwrap();
    db.execute_batch("DROP TABLE search_vocab; DROP TABLE search_terms; DROP TABLE search_text; DROP TABLE search_ids; PRAGMA user_version=2;")
        .unwrap();
    drop(db);
    let mut upgraded = open(p, Domain::Notes);
    assert_eq!(pending(&mut upgraded), before);
    assert_eq!(upgraded.get("e").unwrap(), materialized(note.clone()));
    assert_eq!(upgraded.search("한글").unwrap(), vec!["e"]);
    let load = haru_core::run(&mut upgraded, &json!({"action":"load"})).unwrap();
    assert_eq!(load["groups"][0]["name"], "Old project");
    assert_eq!(load["groups"][0]["id"], load["rows"][0]["collectionID"]);
    drop(upgraded);
    let mut reopened = open(p, Domain::Notes);
    assert_eq!(pending(&mut reopened), before);
    assert_eq!(reopened.search("한글").unwrap(), vec!["e"]);
    drop(reopened);
}

#[test]
fn attachment_packets_are_atomic_and_domain_bound() {
    for d in [Domain::Notes, Domain::Journal, Domain::Tasks] {
        let mut a = open(":memory:", d);
        let id = haru_storage::media::file_key(d, b"abc").unwrap();
        let files = json!({&id:"YWJj"});
        let mut entry = row(d);
        entry["body"] = json!(format!("[한글.pdf](haru-file:{id})"));
        let mut stale = entry.clone();
        stale["revision"] = json!(2);
        assert!(a.save_with_files(&stale, &files).is_err());
        assert!(pending(&mut a).is_empty() && a.file(&id).is_err());
        a.save_with_files(&entry, &files).unwrap();
        let records = pending(&mut a);
        assert_eq!(records.len(), 2);
        let mut wrong = open(
            ":memory:",
            if d == Domain::Tasks {
                Domain::Notes
            } else {
                Domain::Tasks
            },
        );
        assert!(receive(&mut wrong, &records[0]).is_err());
        for order in [[1, 0], [0, 1]] {
            let mut b = open(":memory:", d);
            for i in order {
                receive(&mut b, &records[i]).unwrap();
                receive(&mut b, &records[i]).unwrap();
            }
            assert_eq!(b.get("e").unwrap(), materialized(entry.clone()));
            assert_eq!(b.export_files(&[entry["body"].clone()]).unwrap(), files);
            assert!(pending(&mut b).is_empty());
        }
        let mut c = Store::open(":memory:", d).unwrap();
        let mut archive = json!({"format":1,"domain":d.name(),"items":[entry],"groups":[]});
        assert!(c.import_archive(&archive).is_err());
        archive["media"] = files.clone();
        c.import_archive(&archive).unwrap();
        assert_eq!(c.file(&id).unwrap(), "YWJj");
    }
}

#[test]
fn saved_filters_replicate_and_recompute() {
    for d in [Domain::Tasks, Domain::Notes, Domain::Journal] {
        let mut a = open(":memory:", d);
        let mut b = open(":memory:", d);
        let mut item = row(d);
        item[if d == Domain::Journal {
            "favorite"
        } else {
            "pinned"
        }] = json!(true);
        item["modified"] = json!(2);
        item["collectionID"] = json!("group:home");
        item["tagIDs"] = json!(["group:work"]);
        a.save(&group("home", haru_model::organization::primary(d)))
            .unwrap();
        a.save(&group("work", "tag")).unwrap();
        a.save(&item).unwrap();
        let mut saved = group("Saved", "search");
        saved["filter"] = json!({"text":"한글","start":2,"end":3,"starred":true,"tag":"group:work","collection":"group:home"});
        a.save(&saved).unwrap();
        for r in pending(&mut a) {
            receive(&mut b, &r).unwrap();
        }
        let filter = b.get("group:Saved").unwrap()["filter"].clone();
        assert_eq!(b.filtered(&filter).unwrap(), vec!["e"]);
        assert!(b.filtered(&json!({"end":2})).unwrap().is_empty());
        assert!(b.filtered(&json!({"start":4,"end":3})).is_err());
        assert!(b.filtered(&json!({"filesOnly":true})).unwrap().is_empty());
        if d != Domain::Journal {
            assert!(b
                .filtered(&json!({"text":"end","titleOnly":true}))
                .unwrap()
                .is_empty());
            assert_eq!(
                b.filtered(&json!({"text":"title","titleOnly":true}))
                    .unwrap(),
                vec!["e"]
            );
        }
        item["revision"] = json!(2);
        item["body"] = json!("changed");
        b.save(&item).unwrap();
        assert!(b.filtered(&filter).unwrap().is_empty());
    }
}

#[test]
fn concurrent_dependencies_and_repeat() {
    let mut a = open(":memory:", Domain::Tasks);
    let mut b = open(":memory:", Domain::Tasks);
    for id in ["x", "y", "e"] {
        let mut t = row(Domain::Tasks);
        t["id"] = json!(id);
        if id == "e" {
            t["recurrence"] = json!({"anchor":0,"cursor":0,"zone":"UTC","unit":"day","index":0,"days":1,"interval":1,"after":false,"reset":true});
            t["reminder"] = json!(5);
        }
        a.save(&t).unwrap();
    }
    let seed = pending(&mut a);
    for packet in &seed {
        receive(&mut b, packet).unwrap();
    }
    ack(&mut a, &seed);
    for (db, dep) in [(&mut a, "x"), (&mut b, "y")] {
        let mut task = db.get("e").unwrap();
        task["dependencies"] = json!([dep]);
        haru_model::tasks::change(&mut task, "toggle", 10., &Value::Null, 0).unwrap();
        db.save(&task).unwrap();
    }
    for r in pending(&mut a) {
        receive(&mut b, &r).unwrap();
    }
    for r in pending(&mut b) {
        receive(&mut a, &r).unwrap();
    }
    for db in [a, b] {
        let task = db.get("e").unwrap();
        assert_eq!(task["dependencies"], json!(["x", "y"]));
        assert_eq!(task["history"].as_array().unwrap().len(), 1);
        assert_eq!(task["reminder"], 86405.);
    }
}

#[test]
fn v5_upgrade_keeps_outbound_history() {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("library.sqlite");
    let mut db = open(path.to_str().unwrap(), Domain::Tasks);
    db.save(&row(Domain::Tasks)).unwrap();
    let batch = pending(&mut db);
    drop(db);
    let conn = Connection::open(&path).unwrap();
    conn.execute_batch("DROP TABLE search_vocab; DROP TABLE search_terms; PRAGMA user_version=5;")
        .unwrap();
    drop(conn);
    let mut upgraded = open(path.to_str().unwrap(), Domain::Tasks);
    assert_eq!(pending(&mut upgraded), batch);
    assert_eq!(upgraded.get("e").unwrap()["revision"], 1);
    drop(upgraded);
    let conn = Connection::open(&path).unwrap();
    assert_eq!(
        conn.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))
            .unwrap(),
        16
    );
    drop(conn);
}

#[test]
fn nested_search_combines_groups_and_tags() {
    let mut db = open(":memory:", Domain::Notes);
    for kind in ["folder", "tag"] {
        let parent = group(kind, kind);
        db.save(&parent).unwrap();
        let mut child = group(&format!("{kind}-kid"), kind);
        child["parentID"] = parent["id"].clone();
        db.save(&child).unwrap();
    }
    let mut item = row(Domain::Notes);
    item["collectionID"] = json!("group:folder-kid");
    item["tagIDs"] = json!(["group:tag-kid"]);
    db.save(&item).unwrap();
    let mut filter = json!({"collection":"group:folder","tag":"group:tag","text":"한글"});
    assert!(db.filtered(&filter).unwrap().is_empty());
    filter["descendants"] = json!(true);
    assert_eq!(db.filtered(&filter).unwrap(), vec!["e"]);
}

#[test]
fn recognized_text_is_local_and_follows_file_references() {
    let mut db = open(":memory:", Domain::Notes);
    let key = haru_storage::media::file_key(Domain::Notes, b"123").unwrap();
    let mut note = row(Domain::Notes);
    note["body"] = json!(format!("[photo](haru-file:{key})"));
    db.save_with_files(&note, &json!({key.clone():"MTIz"}))
        .unwrap();
    let packets = pending(&mut db);
    db.recognize(&key, "Private 영수증").unwrap();
    assert_eq!(db.search("영수증").unwrap(), vec!["e"]);
    assert!(db
        .filtered(&json!({"text":"영수증","titleOnly":true}))
        .unwrap()
        .is_empty());
    assert_eq!(pending(&mut db), packets);
    assert!(!db.get("e").unwrap().to_string().contains("영수증"));
    note["body"] = json!("replacement");
    note["revision"] = json!(2);
    db.save(&note).unwrap();
    assert!(db.search("영수증").unwrap().is_empty());
    db.recognize(&key, "").unwrap();
    assert!(db.recognized(&key).unwrap().is_none());
}
#[test]
fn private_reflection_merges_with_offline_writing() {
    let mut a = open(":memory:", Domain::Journal);
    let mut b = open(":memory:", Domain::Journal);
    a.save(&row(Domain::Journal)).unwrap();
    let initial = pending(&mut a);
    receive(&mut b, &initial[0]).unwrap();
    ack(&mut a, &initial);
    let mut left = a.get("e").unwrap();
    left["revision"] = json!(2);
    left["mood"] = json!("Quiet");
    left["activities"] = json!(["Reading", "산책"]);
    a.save(&left).unwrap();
    let mut right = b.get("e").unwrap();
    right["revision"] = json!(2);
    haru_model::rich::replace_plain_text(&mut right, "Long day").unwrap();
    right["place"] = json!("Home");
    b.save(&right).unwrap();
    let x = pending(&mut a);
    let y = pending(&mut b);
    receive(&mut a, &y[0]).unwrap();
    receive(&mut b, &x[0]).unwrap();
    let merged = a.get("e").unwrap();
    assert_eq!(merged, b.get("e").unwrap());
    assert_eq!(merged["activities"], left["activities"]);
    assert_eq!(merged["mood"], "Quiet");
    assert_eq!(merged["place"], "Home");
    assert_eq!(merged["body"], "Long day");
    assert!(receive(&mut open(":memory:", Domain::Notes), &x[0]).is_err());
}
#[test]
fn history_restores_content_as_a_new_mergeable_edit() {
    for d in [Domain::Notes, Domain::Tasks, Domain::Journal] {
        let mut a = open(":memory:", d);
        let mut b = open(":memory:", d);
        let mut item = row(d);
        item["body"] = json!("1. first\n2. **한글**");
        a.save(&item).unwrap();
        let first = pending(&mut a);
        receive(&mut b, &first[0]).unwrap();
        ack(&mut a, &first);
        let old = item["body"].clone();
        item["body"] = json!("replacement");
        item["revision"] = json!(2);
        if d == Domain::Journal {
            item["mood"] = json!("Quiet")
        } else {
            item["title"] = json!("new")
        }
        a.save(&item).unwrap();
        let second = pending(&mut a);
        receive(&mut b, &second[0]).unwrap();
        ack(&mut a, &second);
        let req = json!({"version":1,"id":"e","revision":2,"now":99});
        assert_eq!(
            a.versions(&req).unwrap()["rows"].as_array().unwrap().len(),
            1
        );
        assert_eq!(
            b.version_content(&req, false).unwrap()["rows"][0]["body"],
            old
        );
        a.version_content(&req, true).unwrap();
        assert!(a.version_content(&req, true).is_err());
        let restored = a.get("e").unwrap();
        assert_eq!(restored["body"], old);
        assert_eq!(restored["revision"], 3);
        assert_eq!(restored["mood"], item["mood"]);
        receive(&mut b, &pending(&mut a)[0]).unwrap();
        assert_eq!(b.get("e").unwrap(), restored);
    }
}

#[test]
fn dependency_cycle_is_projected_identically_after_offline_edits() {
    let mut a = open(":memory:", Domain::Tasks);
    let mut b = open(":memory:", Domain::Tasks);
    for id in ["a", "b"] {
        let mut task = row(Domain::Tasks);
        task["id"] = json!(id);
        a.save(&task).unwrap();
    }
    let initial = pending(&mut a);
    for r in &initial {
        receive(&mut b, r).unwrap();
    }
    ack(&mut a, &initial);
    let require = |db: &mut Store, id: &str, dep: &str| {
        let mut task = db.get(id).unwrap();
        task["dependencies"] = json!([dep]);
        task["revision"] = json!(2);
        db.save(&task)
    };
    require(&mut a, "a", "b").unwrap();
    assert!(require(&mut a, "b", "a").is_err());
    require(&mut b, "b", "a").unwrap();
    let (left, right) = (pending(&mut a), pending(&mut b));
    receive(&mut a, &right[0]).unwrap();
    receive(&mut b, &left[0]).unwrap();
    let view =
        |db: &mut Store| haru_core::run(db, &json!({"action":"graph"})).unwrap()["rows"][0].clone();
    let graph = view(&mut a);
    assert_eq!(graph, view(&mut b));
    assert_eq!(graph["order"], json!(["Tasks/a", "Tasks/b"]));
    assert_eq!(graph["ready"], json!(["Tasks/a"]));
    assert_eq!(graph["conflicts"][0]["source"], "Tasks/b");
    assert_eq!(a.get("a").unwrap()["dependencies"], json!(["b"]));
    let plan = haru_model::tasks::plan(&json!({"rows":a.rows().unwrap(),"dayEnd":1,"scope":"All"}))
        .unwrap();
    assert_eq!(plan["blocked"], json!(["b"]));
    assert_eq!(plan["reverse"], json!({"a":["b"]}));
    assert_eq!(plan["dependencyConflicts"], json!({"a":["b"]}));
    let mut task = a.get("a").unwrap();
    task["revision"] = json!(task["revision"].as_i64().unwrap() + 1);
    task["dependencies"] = json!([]);
    a.save(&task).unwrap();
    assert_eq!(view(&mut a)["conflicts"], json!([]));
}

#[test]
fn graph_index_only_exposes_public_identities() {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("library.sqlite");
    let index = path.to_str().unwrap();
    let mut notes = Store::open(":memory:", Domain::Notes).unwrap();
    let tasks = Store::open(":memory:", Domain::Tasks).unwrap();
    let journal = Store::open(":memory:", Domain::Journal).unwrap();
    let note = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA";
    let task = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB";
    let secret = "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC";
    let mut n = row(Domain::Notes);
    n["id"] = json!(note);
    notes.save(&n).unwrap();
    let mut t = row(Domain::Tasks);
    t["id"] = json!(task);
    t["body"] = json!(format!(
        "private text [note](haru-notes://note/{note}) haru-journal://entry/{secret}"
    ));
    tasks.index(index, Some(&t)).unwrap();
    journal.index(index, Some(&t)).unwrap();
    let request = json!({"action":"graph","focus":note,"index":index});
    let reply = haru_core::run(&mut notes, &request).unwrap();
    assert_eq!(
        reply["rows"][0]["edges"][0]["source"],
        format!("Tasks/{task}")
    );
    assert!(!reply.to_string().contains("private text"));
    assert!(!reply.to_string().contains(secret));
    let db = Connection::open(index).unwrap();
    assert_eq!(
        db.query_row("SELECT count(*) FROM backlinks", [], |r| r.get::<_, u64>(0))
            .unwrap(),
        1
    );
    db.execute(
        "INSERT INTO backlinks VALUES('Tasks',?1,'old','Journal',?2,'related')",
        [task, secret],
    )
    .unwrap();
    t["trashed"] = json!(true);
    tasks.index(index, Some(&t)).unwrap();
    assert_eq!(
        db.query_row("SELECT count(*) FROM backlinks", [], |r| r.get::<_, u64>(0))
            .unwrap(),
        0
    );
    drop(db);
}

#[test]
fn schedule_batch_replicates_and_rejects_a_stale_drag() {
    let mut local = open(":memory:", Domain::Tasks);
    let mut remote = open(":memory:", Domain::Tasks);
    let send = |from: &mut Store, to: &mut Store| {
        let records = pending(from);
        for record in &records {
            receive(to, record).unwrap();
        }
        ack(from, &records);
    };
    for (id, at) in [("a", 100.), ("b", 500.)] {
        let mut task = row(Domain::Tasks);
        task["id"] = json!(id);
        task["taskDate"] = json!({"kind":"timeRange","start":at,"end":at+2700.,"zone":"UTC"});
        task["estimate"] = json!(120);
        local.save(&task).unwrap();
    }
    send(&mut local, &mut remote);
    let movement = json!({
        "targets":[{"id":"a","revision":1},{"id":"b","revision":1}],
        "command":"schedule","value":{"edge":"move","days":1,"zone":"UTC"},"now":2.
    });
    let undo = local.change_selection(&movement, true).unwrap();
    send(&mut local, &mut remote);
    assert_eq!(remote.get("a").unwrap()["taskDate"]["start"], 86500.);
    assert_eq!(remote.get("b").unwrap()["taskDate"]["start"], 86900.);
    assert_eq!(remote.get("b").unwrap()["taskDate"]["end"], 89600.);
    assert_eq!(remote.get("b").unwrap()["estimate"], 120);
    local.reverse_selection(&undo, 3.).unwrap();
    send(&mut local, &mut remote);
    assert_eq!(remote.get("a").unwrap()["taskDate"]["start"], 100.);
    assert_eq!(remote.get("b").unwrap()["taskDate"]["start"], 500.);
    let mut pending_drag = movement;
    for target in pending_drag["targets"].as_array_mut().unwrap() {
        target["revision"] = local.get(target["id"].as_str().unwrap()).unwrap()["revision"].clone();
    }
    let mut changed = remote.get("b").unwrap();
    changed["revision"] = json!(changed["revision"].as_u64().unwrap() + 1);
    changed["taskDate"]["start"] = json!(600.);
    remote.save(&changed).unwrap();
    send(&mut remote, &mut local);
    assert!(local.change_selection(&pending_drag, true).is_err());
    assert_eq!(local.get("a").unwrap()["taskDate"]["start"], 100.);
    assert_eq!(local.get("b").unwrap()["taskDate"]["start"], 600.);
}
