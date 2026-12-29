use haru_api::{Access, Command, Grant};
use haru_core::{execute, Store};
use haru_model::Domain;
use serde_json::{json, Value};

const A: &str = "11111111-1111-4111-8111-111111111111";
const B: &str = "22222222-2222-4222-8222-222222222222";

fn project() -> Value {
    json!({"kind":"project","id":"group:dev","name":"Development","revision":1,"body":""})
}
fn task(id: &str) -> Value {
    json!({"id":id,"title":"Sync","collectionID":"group:dev","project":"","revision":1,"modified":1000.0,"body":"","links":[],"trashed":false,"pinned":false})
}
fn store() -> Store {
    Store::open(":memory:", Domain::Tasks).unwrap()
}
fn grant() -> Grant {
    Grant {
        domain: Domain::Tasks,
        access: Access::Write,
        collection: None,
        actor: "test".into(),
    }
}

#[test]
fn identifiers_survive_lifecycle_and_resolve_for_automation() {
    let mut db = store();
    let mut group = project();
    db.save(&group).unwrap();
    db.save(&task(A)).unwrap();
    assert!(db.get(A).unwrap()["taskReference"].is_null());
    group["revision"] = json!(2);
    group["identifierPrefixes"] = json!(["HR"]);
    db.save(&group).unwrap();
    let mut a = db.get(A).unwrap();
    assert_eq!(a["taskReference"]["number"], 1);
    assert_eq!(db.search("hr-1").unwrap(), [A]);
    a["revision"] = json!(3);
    a["collectionID"] = Value::Null;
    a["taskReference"] = Value::Null;
    db.save(&a).unwrap();
    group["name"] = json!("Renamed");
    group["revision"] = json!(3);
    group["identifierPrefixes"] = json!(["NEW"]);
    db.save(&group).unwrap();
    for name in ["HR-1", "new-1"] {
        assert_eq!(db.resolve_task(name).unwrap(), A);
        assert_eq!(
            db.search_page(&json!({"text":name,"pageSize":1})).unwrap()["rows"],
            json!([A])
        );
    }
    let mut other = project();
    other["id"] = json!("group:other");
    other["identifierPrefixes"] = json!(["HR"]);
    assert!(db.save(&other).is_err());
    let mut copy = task(B);
    copy["taskReference"] = db.get(A).unwrap()["taskReference"].clone();
    db.save(&copy).unwrap();
    assert_eq!(db.resolve_task("NEW-2").unwrap(), B);
    group["revision"] = json!(4);
    group["identifiersDisabled"] = json!(true);
    db.save(&group).unwrap();
    let mut scoped = grant();
    scoped.collection = Some("group:dev".into());
    let get = Command::parse("get", json!({"id":"HR-1"})).unwrap();
    assert!(execute(&mut db, &scoped, &get, None).is_err());
    assert_eq!(
        execute(&mut db, &grant(), &get, None).unwrap()["row"]["id"],
        A
    );
    let complete = Command::parse("complete", json!({"id":"NEW-2","revision":1})).unwrap();
    assert_eq!(execute(&mut db, &scoped, &complete, None).unwrap()["id"], B);
    assert!(db.get(B).unwrap()["completed"].is_number());
}

#[test]
fn ambiguous_offline_claims_are_searchable_but_never_actionable() {
    let mut db = store();
    let mut group = project();
    group["identifierPrefixes"] = json!(["HR"]);
    let rows = [A, B].map(|id| {
        let mut r = task(id);
        r["taskReference"] = json!({"namespace":"group:dev","number":3});
        r
    });
    db.import_archive(&json!({"domain":"Tasks","format":1,"groups":[group],"items":rows}))
        .unwrap();
    assert_eq!(db.search("HR-3").unwrap().len(), 2);
    assert!(db.resolve_task("HR-3").is_err());
}

#[test]
fn purge_reserves_number_and_reenable_backfills() {
    let mut db = store();
    let mut group = project();
    group["identifierPrefixes"] = json!(["HT"]);
    db.save(&group).unwrap();
    db.save(&task(A)).unwrap();
    let mut a = db.get(A).unwrap();
    haru_model::organization::purge_entity(&mut a);
    a["revision"] = json!(2);
    db.save(&a).unwrap();
    let (items, groups) = haru_model::organization::catalog(Domain::Tasks, db.rows().unwrap());
    assert!(items.is_empty());
    let mut restored = store();
    restored
        .import_archive(&json!({"domain":"Tasks","format":1,"groups":groups,"items":items}))
        .unwrap();
    restored.save(&task(B)).unwrap();
    assert_eq!(restored.resolve_task("HT-2").unwrap(), B);
    group["revision"] = json!(2);
    group["identifiersDisabled"] = json!(true);
    db.save(&group).unwrap();
    db.save(&task(B)).unwrap();
    assert!(db.get(B).unwrap()["taskReference"].is_null());
    group["revision"] = json!(3);
    group["identifiersDisabled"] = json!(false);
    db.save(&group).unwrap();
    assert_eq!(db.resolve_task("HT-2").unwrap(), B);
    assert!(db.search("HT-1").unwrap().is_empty());
}

fn transfer(from: &mut Store, to: &mut Store) {
    let pending = from
        .sync(&json!({"action":"syncPending","account":"acc"}))
        .unwrap();
    for r in pending["records"].as_array().unwrap() {
        to.sync(
            &json!({"action":"syncImport","account":"acc","name":r["name"],"payload":r["payload"]}),
        )
        .unwrap();
    }
}

#[test]
fn concurrent_prefix_changes_keep_both_names_and_sequential_numbers() {
    let (mut a, mut b) = (store(), store());
    for db in [&mut a, &mut b] {
        db.sync(&json!({"action":"syncBind","account":"acc"}))
            .unwrap();
    }
    let mut group = project();
    group["identifierPrefixes"] = json!(["DEV"]);
    a.save(&group).unwrap();
    a.save(&task(A)).unwrap();
    transfer(&mut a, &mut b);
    // Synced peers allocate regular sequential numbers starting from 1.
    assert_eq!(a.get(A).unwrap()["taskReference"]["number"], 1);
    b.save(&task(B)).unwrap();
    assert_eq!(b.get(B).unwrap()["taskReference"]["number"], 2);
    // Concurrent prefix renames keep both prefixes resolvable.
    let mut ga = a.get("group:dev").unwrap();
    ga["revision"] = json!(ga["revision"].as_i64().unwrap() + 1);
    ga["identifierPrefixes"] = json!(["ALPHA"]);
    a.save(&ga).unwrap();
    let mut gb = b.get("group:dev").unwrap();
    gb["revision"] = json!(gb["revision"].as_i64().unwrap() + 1);
    gb["identifierPrefixes"] = json!(["BETA"]);
    b.save(&gb).unwrap();
    transfer(&mut a, &mut b);
    transfer(&mut b, &mut a);
    for (id, expected) in [(A, 1), (B, 2)] {
        let n = a.get(id).unwrap()["taskReference"]["number"]
            .as_i64()
            .unwrap();
        assert_eq!(n, expected);
        for db in [&a, &b] {
            for prefix in ["DEV", "ALPHA", "BETA"] {
                assert_eq!(db.resolve_task(&format!("{prefix}-{n}")).unwrap(), id);
            }
        }
    }
}

#[test]
fn automation_returns_display_identifier_and_preserves_uuid() {
    let mut db = store();
    let mut group = project();
    group["identifierPrefixes"] = json!(["DEV"]);
    db.save(&group).unwrap();
    db.save(&task(A)).unwrap();
    let get = Command::parse("get", json!({"id":"dev-1"})).unwrap();
    let result = execute(&mut db, &grant(), &get, None).unwrap();
    assert_eq!(result["row"]["id"], A);
    assert_eq!(result["row"]["identifier"], "DEV-1");
    assert!(db.get(A).unwrap().get("identifier").is_none());
}

#[test]
fn duplication_trash_restore_and_reordering_leave_existing_references_intact() {
    let mut db = store();
    let mut group = project();
    group["identifierPrefixes"] = json!(["DEV"]);
    db.save(&group).unwrap();
    db.save(&task(A)).unwrap();
    let copy = haru_model::tasks::duplicate(&db.get(A).unwrap(), B, 2000.).unwrap();
    db.save(&copy).unwrap();
    assert_eq!(db.resolve_task("DEV-2").unwrap(), B);
    for (revision, command) in [(1, "trash"), (2, "restore")] {
        db.change_selection(
            &json!({"targets":[{"id":A,"revision":revision}],"command":command,"now":3000.}),
            false,
        )
        .unwrap();
        assert_eq!(db.resolve_task("DEV-1").unwrap(), A);
    }
    let mut row = db.get(A).unwrap();
    row["position"] = json!(99);
    row["revision"] = json!(4);
    db.save(&row).unwrap();
    assert_eq!(db.resolve_task("DEV-1").unwrap(), A);
    assert_eq!(db.resolve_task("DEV-2").unwrap(), B);
}

#[test]
fn conflicting_offline_prefixes_can_be_renamed_without_losing_old_claims() {
    let mut db = store();
    let mut first = project();
    first["identifierPrefixes"] = json!(["HR"]);
    let mut second = first.clone();
    second["id"] = json!("group:other");
    let mut b = task(B);
    b["collectionID"] = second["id"].clone();
    db.import_archive(
        &json!({"domain":"Tasks","format":1,"groups":[first,second],"items":[task(A),b]}),
    )
    .unwrap();
    assert!(db.resolve_task("HR-1").is_err());
    second["revision"] = json!(2);
    second["identifierPrefixes"] = json!(["OTHER"]);
    db.save(&second).unwrap();
    assert_eq!(db.resolve_task("OTHER-1").unwrap(), B);
    assert!(db.resolve_task("HR-1").is_err());
}

#[test]
fn child_list_can_inherit_parent_identifiers_and_backfill() {
    let mut db = store();
    let mut parent = project();
    parent["id"] = json!("group:suite");
    parent["name"] = json!("Haru Suite");
    parent["identifierPrefixes"] = json!(["HS"]);
    db.save(&parent).unwrap();

    let mut child = json!({
        "kind": "project",
        "id": "group:child",
        "name": "Tasks",
        "parentID": "group:suite",
        "revision": 1,
        "body": ""
    });
    db.save(&child).unwrap();

    // Without inheritance enabled, child tasks get no identifier.
    let mut t1 = task(A);
    t1["collectionID"] = json!("group:child");
    db.save(&t1).unwrap();
    assert!(db.get(A).unwrap()["taskReference"].is_null());

    // Opt into inheriting identifiers from parent -> backfills existing child task.
    child["revision"] = json!(2);
    child["inheritSettings"] = json!({"identifiers": true});
    db.save(&child).unwrap();
    let a = db.get(A).unwrap();
    assert_eq!(a["taskReference"]["namespace"], "group:suite");
    assert_eq!(a["taskReference"]["number"], 1);
    assert_eq!(db.resolve_task("HS-1").unwrap(), A);

    // New task in parent shares the same sequential counter.
    let mut t2 = task(B);
    t2["collectionID"] = json!("group:suite");
    db.save(&t2).unwrap();
    let b = db.get(B).unwrap();
    assert_eq!(b["taskReference"]["namespace"], "group:suite");
    assert_eq!(b["taskReference"]["number"], 2);
    assert_eq!(db.resolve_task("HS-2").unwrap(), B);
}

#[test]
fn schema_migration_renumbers_legacy_seven_digit_ids_sequentially() {
    let path = std::env::temp_dir().join(format!(
        "haru-migrate-seq-{}.sqlite",
        std::process::id()
    ));
    let _ = std::fs::remove_file(&path);
    let path_str = path.to_str().unwrap();

    {
        let mut db = Store::open(path_str, Domain::Tasks).unwrap();
        let mut group = project();
        group["identifierPrefixes"] = json!(["KEW"]);
        let mut t1 = task(A);
        t1["created"] = json!(100.0);
        t1["taskReference"] = json!({"namespace": "group:dev", "number": 2_686_680});
        let mut t2 = task(B);
        t2["created"] = json!(200.0);
        t2["taskReference"] = json!({"namespace": "group:dev", "number": 7_123_456});
        db.import_archive(&json!({
            "domain": "Tasks",
            "format": 1,
            "groups": [group],
            "items": [t1, t2]
        }))
        .unwrap();
        assert_eq!(db.get(A).unwrap()["taskReference"]["number"], 2_686_680);
        assert_eq!(db.get(B).unwrap()["taskReference"]["number"], 7_123_456);
    }

    // Downgrade user_version to 11 so opening triggers the v12 migration.
    {
        let conn = rusqlite::Connection::open(path_str).unwrap();
        conn.pragma_update(None, "user_version", 11).unwrap();
    }

    let db = Store::open(path_str, Domain::Tasks).unwrap();
    assert_eq!(db.get(A).unwrap()["taskReference"]["number"], 1);
    assert_eq!(db.get(B).unwrap()["taskReference"]["number"], 2);
    assert_eq!(db.resolve_task("KEW-1").unwrap(), A);
    assert_eq!(db.resolve_task("KEW-2").unwrap(), B);

    let _ = std::fs::remove_file(&path);
}

#[test]
fn child_list_inherits_rules_sequential_and_workflow() {
    let mut db = store();
    let parent = json!({
        "kind": "project",
        "id": "group:parent",
        "name": "Parent",
        "revision": 1,
        "body": "",
        "sequential": true,
        "planning": {
            "startFocus": true,
            "readyOnUnblock": true,
            "deadlineLead": 3,
            "milestones": [],
            "stages": [
                {"id": "ready", "name": "Queued", "category": "ready", "color": "blue", "hidden": false},
                {"id": "started", "name": "Doing", "category": "started", "color": "orange", "hidden": false},
                {"id": "done", "name": "Done", "category": "done", "color": "green", "hidden": false},
                {"id": "canceled", "name": "Canceled", "category": "canceled", "color": "gray", "hidden": false}
            ]
        }
    });
    let child = json!({
        "kind": "project",
        "id": "group:child",
        "name": "Child",
        "parentID": "group:parent",
        "revision": 1,
        "body": "",
        "inheritSettings": {
            "workflow": true,
            "sequential": true,
            "rules": true
        }
    });
    db.save(&parent).unwrap();
    db.save(&child).unwrap();

    let mut t1 = task(A);
    t1["collectionID"] = json!("group:child");
    db.save(&t1).unwrap();

    // Moving to a "started" stage should auto-start focus via inherited startFocus rule.
    db.change_tasks(&json!({
        "targets": [{"id": A, "revision": 1}],
        "command": "stage",
        "value": {"id": "started", "category": "started"},
        "now": 5000.0
    }))
    .unwrap();
    assert_eq!(db.get(A).unwrap()["focusStart"], 5000.0);
}
