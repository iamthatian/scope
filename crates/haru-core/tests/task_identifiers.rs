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
fn concurrent_prefix_changes_keep_both_names_and_offline_numbers() {
    let (mut a, mut b) = (store(), store());
    for db in [&mut a, &mut b] {
        db.sync(&json!({"action":"syncBind","account":"acc"}))
            .unwrap();
    }
    let mut group = project();
    group["identifierPrefixes"] = json!(["DEV"]);
    a.save(&group).unwrap();
    transfer(&mut a, &mut b);
    for (db, id, prefix) in [(&mut a, A, "ALPHA"), (&mut b, B, "BETA")] {
        db.save(&task(id)).unwrap();
        group["revision"] = json!(2);
        group["identifierPrefixes"] = json!([prefix]);
        db.save(&group).unwrap();
    }
    transfer(&mut a, &mut b);
    transfer(&mut b, &mut a);
    for id in [A, B] {
        let n = a.get(id).unwrap()["taskReference"]["number"]
            .as_i64()
            .unwrap();
        assert!((1_000_000..10_000_000).contains(&n));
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
