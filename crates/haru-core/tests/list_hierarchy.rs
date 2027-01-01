use haru_core::{request, Store};
use haru_model::hierarchy::{ListTree, MAX_LIST_DEPTH};
use haru_model::Domain;
use serde_json::{json, Value};

fn call(path: &str, mut body: Value) -> Value {
    body["path"] = json!(path);
    body["domain"] = json!("Tasks");
    body["now"] = json!(1_700_000_000.0);
    request(&body.to_string()).unwrap()
}

fn create_list(path: &str, id: &str, name: &str, parent: Option<&str>, pos: Option<u64>) -> Value {
    let mut row = json!({
        "id": id,
        "kind": "project",
        "name": name,
        "body": "",
        "revision": 1
    });
    if let Some(p) = parent {
        row["parentID"] = json!(p);
    }
    if let Some(p) = pos {
        row["position"] = json!(p);
    }
    call(path, json!({"action": "save", "data": row.to_string()}))
}

#[test]
fn bounded_four_level_hierarchy_and_atomic_lifecycle() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("tasks.sqlite").to_str().unwrap().to_owned();

    // 4-level hierarchy succeeds
    create_list(&path, "group:l1", "Development", None, Some(0));
    create_list(&path, "group:l2", "Haru Suite", Some("group:l1"), Some(0));
    create_list(&path, "group:l3", "Haru Tasks", Some("group:l2"), Some(0));
    create_list(&path, "group:l4", "Sync", Some("group:l3"), Some(0));

    // 5th-level creation is rejected
    let fifth = json!({
        "id": "group:l5",
        "kind": "project",
        "name": "Too Deep",
        "parentID": "group:l4",
        "body": "",
        "revision": 1
    });
    let err = request(
        &json!({
            "path": path,
            "domain": "Tasks",
            "now": 1_700_000_000.0,
            "action": "save",
            "data": fifth.to_string()
        })
        .to_string(),
    );
    assert!(err.is_err(), "5th level creation must be rejected");

    // Create a 2-level subtree: Personal -> Groceries
    create_list(&path, "group:p1", "Personal", None, Some(1));
    create_list(&path, "group:p2", "Groceries", Some("group:p1"), Some(0));

    // Moving a 2-level subtree under level 3 (3 + 2 = 5) must fail
    let bad_move = request(
        &json!({
            "path": path,
            "domain": "Tasks",
            "now": 1_700_000_000.0,
            "action": "organize",
            "command": "moveCollection",
            "name": "group:l3",
            "targets": [{"id": "group:p1", "revision": 1}]
        })
        .to_string(),
    );
    assert!(bad_move.is_err(), "Move exceeding 4 levels must fail");

    // Moving a 2-level subtree under level 2 (2 + 2 = 4) must succeed
    call(
        &path,
        json!({
            "action": "organize",
            "command": "moveCollection",
            "name": "group:l2",
            "targets": [{"id": "group:p1", "revision": 1}]
        }),
    );

    let loaded = call(&path, json!({"action": "load"}));
    assert_eq!(loaded["listTree"]["nodes"]["group:p1"]["depth"], 3);
    assert_eq!(loaded["listTree"]["nodes"]["group:p2"]["depth"], 4);

    // Archive with promoteChildren promotes Groceries under Haru Suite
    call(
        &path,
        json!({
            "action": "organize",
            "command": "archiveCollection",
            "data": "promoteChildren",
            "targets": [{"id": "group:p1", "revision": 2}]
        }),
    );
    let loaded = call(&path, json!({"action": "load"}));
    assert_eq!(
        loaded["listTree"]["nodes"]["group:p2"]["parentID"],
        "group:l2"
    );
    assert_eq!(loaded["listTree"]["nodes"]["group:p2"]["depth"], 3);
    assert!(loaded["listTree"]["nodes"].get("group:p1").is_none());

    // Add direct tasks to parent and child, then trash parent with promoteChildren
    let t_parent = json!({
        "id": "11111111-1111-1111-1111-111111111111",
        "title": "Direct task on l2",
        "body": "",
        "project": "",
        "collectionID": "group:l2",
        "trashed": false,
        "pinned": false,
        "modified": 1_700_000_000.0,
        "revision": 1
    });
    let t_child = json!({
        "id": "22222222-2222-2222-2222-222222222222",
        "title": "Child task on l3",
        "body": "",
        "project": "",
        "collectionID": "group:l3",
        "trashed": false,
        "pinned": false,
        "modified": 1_700_000_000.0,
        "revision": 1
    });
    call(
        &path,
        json!({"action": "save", "data": t_parent.to_string()}),
    );
    call(
        &path,
        json!({"action": "save", "data": t_child.to_string()}),
    );

    // Trash l2 with promoteChildren: l2 and t_parent go to Trash; l3 and t_child survive under l1
    call(
        &path,
        json!({
            "action": "organize",
            "command": "trashCollection",
            "data": "promoteChildren",
            "targets": [{"id": "group:l2", "revision": 1}]
        }),
    );
    let loaded = call(&path, json!({"action": "load"}));
    let groups = loaded["groups"].as_array().unwrap();
    let rows = loaded["rows"].as_array().unwrap();
    let l3 = groups.iter().find(|g| g["id"] == "group:l3").unwrap();
    assert_eq!(l3["parentID"], "group:l1");
    assert_ne!(l3["trashed"], true);
    let child_task = rows
        .iter()
        .find(|r| r["id"] == "22222222-2222-2222-2222-222222222222")
        .unwrap();
    assert_eq!(child_task["trashed"], false);
    let parent_task = rows
        .iter()
        .find(|r| r["id"] == "11111111-1111-1111-1111-111111111111")
        .unwrap();
    assert_eq!(parent_task["trashed"], true);
}

#[test]
fn recursive_summary_uses_combined_counts_not_averaged_percentages() {
    let groups = vec![
        json!({"id": "group:suite", "kind": "project", "name": "Haru Suite", "body": "", "revision": 1}),
        json!({"id": "group:tasks", "kind": "project", "name": "Haru Tasks", "parentID": "group:suite", "body": "", "revision": 1}),
        json!({"id": "group:notes", "kind": "project", "name": "Haru Notes", "parentID": "group:suite", "body": "", "revision": 1}),
        json!({"id": "group:arch", "kind": "project", "name": "Archived", "parentID": "group:suite", "archived": true, "body": "", "revision": 1}),
    ];
    let mut tasks = Vec::new();
    // 90/100 in Haru Tasks
    for i in 0..100 {
        let mut t =
            json!({"id": format!("t-{i}"), "collectionID": "group:tasks", "trashed": false});
        if i < 90 {
            t["completed"] = json!(100.0);
        } else if i == 90 {
            t["duration"] = json!(30);
            t["history"] = json!([{"scheduled": 1.0, "at": 2.0, "skipped": false}, {"scheduled": 3.0, "at": 4.0, "skipped": false}]);
        }
        tasks.push(t);
    }
    // 1/10 in Haru Notes
    for i in 0..10 {
        let mut t =
            json!({"id": format!("n-{i}"), "collectionID": "group:notes", "trashed": false});
        if i == 0 {
            t["completed"] = json!(100.0);
        }
        tasks.push(t);
    }
    // 5 tasks in archived child (must be excluded!)
    for i in 0..5 {
        tasks.push(json!({"id": format!("a-{i}"), "collectionID": "group:arch", "trashed": false}));
    }

    let tree = ListTree::from_rows(&groups);
    let summary = tree.summarize(&groups, &tasks, "group:suite", true);
    assert_eq!(summary["completedCount"], 91);
    assert_eq!(summary["openCount"], 19);
    assert_eq!(summary["totalCount"], 110);
    let pct = summary["progress"].as_f64().unwrap();
    assert!((pct - (91.0 / 110.0)).abs() < 1e-6);
    assert_eq!(summary["openDuration"], 30);
    assert_eq!(summary["estimatedOpenCount"], 1);
    assert_eq!(summary["unestimatedOpenCount"], 18);
    assert_eq!(summary["historicalCompletions"], 2);
}

#[test]
fn concurrent_offline_moves_converge_across_replicas() {
    let dir = tempfile::tempdir().unwrap();
    let p_a = dir.path().join("a.sqlite").to_str().unwrap().to_owned();
    let p_b = dir.path().join("b.sqlite").to_str().unwrap().to_owned();

    let mut store_a = Store::open(&p_a, Domain::Tasks).unwrap();
    let mut store_b = Store::open(&p_b, Domain::Tasks).unwrap();
    store_a
        .sync(&json!({"action": "syncBind", "account": "acc"}))
        .unwrap();
    store_b
        .sync(&json!({"action": "syncBind", "account": "acc"}))
        .unwrap();

    // Seed two root lists on A and replicate to B.
    let la = json!({"id":"group:a","kind":"project","name":"A","body":"","revision":1});
    let lb = json!({"id":"group:b","kind":"project","name":"B","body":"","revision":1});
    store_a.save(&la).unwrap();
    store_a.save(&lb).unwrap();

    let import_all = |target: &mut Store, pending: &Value| {
        for r in pending["records"].as_array().unwrap() {
            target
                .sync(&json!({"action": "syncImport", "account": "acc", "name": r["name"], "payload": r["payload"]}))
                .unwrap();
        }
    };

    let pending = store_a
        .sync(&json!({"action": "syncPending", "account": "acc"}))
        .unwrap();
    import_all(&mut store_b, &pending);

    // Offline conflict: A moves B under A; B moves A under B.
    let mut lb_on_a = store_a.get("group:b").unwrap();
    lb_on_a["parentID"] = json!("group:a");
    lb_on_a["revision"] = json!(2);
    store_a.save(&lb_on_a).unwrap();

    let mut la_on_b = store_b.get("group:a").unwrap();
    la_on_b["parentID"] = json!("group:b");
    la_on_b["revision"] = json!(2);
    store_b.save(&la_on_b).unwrap();

    // Exchange updates in both directions.
    let pend_a = store_a
        .sync(&json!({"action": "syncPending", "account": "acc"}))
        .unwrap();
    let pend_b = store_b
        .sync(&json!({"action": "syncPending", "account": "acc"}))
        .unwrap();
    import_all(&mut store_b, &pend_a);
    import_all(&mut store_a, &pend_b);

    let tree_a = ListTree::from_rows(&store_a.rows().unwrap());
    let tree_b = ListTree::from_rows(&store_b.rows().unwrap());
    assert_eq!(tree_a.to_json(), tree_b.to_json());
    for id in ["group:a", "group:b"] {
        assert!((1..=MAX_LIST_DEPTH).contains(&tree_a.depth(id)));
    }
}
