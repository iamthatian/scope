use crate::haru_v3_dry_run;
use haru_model::Domain;
use haru_storage::Store;
use serde_json::{json, Value};
use std::{fs, os::unix::fs::PermissionsExt};

#[test]
fn encrypted_dry_run_snapshots_committed_wal_without_mutating_source() {
    let scratch = tempfile::tempdir().unwrap();
    let source = scratch.path().join("notes.sqlite");
    let key = [71; 32];
    let mut store = Store::open_encrypted(source.to_str().unwrap(), Domain::Notes, &key).unwrap();
    let row = store
        .capture(&json!({"now":1,"data":json!([
            {"id":"note","title":"Private","body":"WAL content 🌱"}
        ]).to_string()}))
        .unwrap()
        .remove(0);
    store
        .save(&json!({
            "id":"group:folder-test", "kind":"folder", "name":"Archive",
            "parentID":null, "revision":1, "body":""
        }))
        .unwrap();
    assert!(source.with_extension("sqlite-wal").exists());

    let work_dir = scratch.path().join("HaruV3DryRun-test");
    fs::create_dir(&work_dir).unwrap();
    fs::set_permissions(&work_dir, fs::Permissions::from_mode(0o700)).unwrap();
    let work = work_dir.join(source.file_name().unwrap());
    let reply = haru_v3_dry_run(
        "Notes".into(),
        source.to_string_lossy().into_owned(),
        work.to_string_lossy().into_owned(),
        key.to_vec(),
    );
    let result: Value = serde_json::from_str(&reply).unwrap();
    assert!(result.get("error").is_none(), "{reply}");
    assert_eq!(result["summary"]["schema"], 16);
    assert_eq!(result["summary"]["rows"], 2);
    assert_eq!(result["summary"]["documents"], 1);
    assert_eq!(result["summary"]["typed_rows"], 1);
    assert_eq!(result["summary"]["v3"], 1);
    assert_eq!(result["summary"]["conservation"], "passed");
    assert_eq!(
        fs::metadata(&work).unwrap().permissions().mode() & 0o777,
        0o600
    );

    // The source Store remains open during copy, so the fixture includes
    // committed SQLite WAL frames rather than only a quiescent main file.
    assert_eq!(store.get("note").unwrap(), row);
    assert_eq!(store.get("group:folder-test").unwrap()["kind"], "folder");
    assert_eq!(
        Store::inspect_encrypted_content_totals(source.to_str().unwrap(), Domain::Notes, &key)
            .unwrap()
            .schema,
        16
    );
    let copied = Store::open_encrypted(work.to_str().unwrap(), Domain::Notes, &key).unwrap();
    assert_eq!(copied.get("note").unwrap()["body"], "WAL content 🌱");

    let overwrite = haru_v3_dry_run(
        "Notes".into(),
        source.to_string_lossy().into_owned(),
        work.to_string_lossy().into_owned(),
        key.to_vec(),
    );
    assert!(serde_json::from_str::<Value>(&overwrite).unwrap()["error"].is_string());
}
