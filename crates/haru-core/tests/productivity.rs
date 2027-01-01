use haru_core::{request, run, Store};
use haru_model::Domain;
use serde_json::{json, Value};
const ID: &str = "AA70FF4E-F492-4406-AF45-89BDDC8A6D7D";
fn replica(d: Domain) -> Store {
    let mut db = Store::open(":memory:", d).unwrap();
    db.sync(&json!({"action":"syncBind","account":"owner"}))
        .unwrap();
    db
}
fn sync(a: &mut Store, b: &mut Store) {
    let records = a
        .sync(&json!({"action":"syncPending","account":"owner"}))
        .unwrap();
    for packet in records["records"].as_array().unwrap() {
        for _ in 0..2 {
            b.sync(&json!({"action":"syncImport","account":"owner","name":packet["name"],"payload":packet["payload"]})).unwrap();
        }
    }
}
fn query(q: Value) -> Value {
    request(&q.to_string()).unwrap()
}
#[test]
fn native_routes() {
    assert_eq!(
        query(json!({"action":"spokenTasks","body":"전화. Clean."})),
        json!(["전화", "Clean"])
    );
    assert_eq!(
        query(json!({"action":"focusPhases","start":0,"minutes":25}))[7]["end"],
        7800.
    );
    assert_eq!(
        query(
            json!({"action":"tracking","today":"2026-12-27","rows":[{"day":"2026-12-27","tracking":"habit","name":"Read"}]})
        )["habits"][0]["done"],
        true
    );
    assert_eq!(
        query(
            json!({"action":"tickTick","zone":"UTC","body":"Title,List Name,Status\nReview,Work,1"})
        )["rows"][0]["closed"],
        true
    );
}
#[test]
fn task_timer_and_alerts_replicate() {
    let mut a = replica(Domain::Tasks);
    let mut b = replica(Domain::Tasks);
    a.create_tasks(&[json!({"id":ID,"revision":1,"modified":0,"body":"","title":"Review","project":"","trashed":false,"pinned":true,"date":120,"reminder":300,"alertMinutes":[1,2]})]).unwrap();
    let start = json!({"action":"taskChange","command":"focus","now":100.0,"value":25,"targets":[{"id":ID,"revision":1}]});
    run(&mut a, &start).unwrap();
    assert!(run(&mut a, &start).is_err());
    sync(&mut a, &mut b);
    assert_eq!(b.get(ID).unwrap()["pomodoro"], 25);
    let p = b
        .local_schedule(b.version().unwrap(), &json!({"scope":"All","dayEnd":800}))
        .unwrap();
    assert_eq!(p["rows"][0]["matrix"][0][0], ID, "{p}");
    assert_eq!(p["rows"][0]["alerts"][ID], json!([180., 240., 300.]));
    let stop = json!({"action":"taskChange","command":"stop","now":2000.0,"targets":[{"id":ID,"revision":2}]});
    run(&mut a, &stop).unwrap();
    sync(&mut a, &mut b);
    let row = b.get(ID).unwrap();
    assert!(row["pomodoro"].is_null());
    assert_eq!(
        row["sessions"],
        json!([{"start":100.0,"end":1600.0},{"start":1900.0,"end":2000.0}])
    );
}
#[test]
fn journal_metadata_replicates() {
    let mut a = replica(Domain::Journal);
    let mut b = replica(Domain::Journal);
    a.save(&json!({"id":ID,"tracking":"habit","date":10,"revision":1,"modified":10,"trashed":false,"body":"Read"})).unwrap();
    sync(&mut a, &mut b);
    assert_eq!(b.get(ID).unwrap()["tracking"], "habit");
}
#[test]
fn import_is_atomic_and_replay_safe() {
    let mut a = replica(Domain::Tasks);
    let mut b = replica(Domain::Tasks);
    let csv="Version:7\nTitle,Status,Folder Name,List Name,Tags,taskId,parentId,Start Date,Reminder,Repeat\nChild,0,Product,Haru,\"a,b\",c,p,,,\nParent,0,Product,Haru,b,p,,2026-12-27T10:00:00+0900,TRIGGER:-PT10M,RRULE:FREQ=DAILY;COUNT=5";
    let mut q = json!({"action":"importTickTick","body":csv,"parseZone":"Asia/Seoul","now":1.0});
    assert_eq!(run(&mut a, &q).unwrap()["name"], "2");
    assert!(run(&mut a, &q).is_err());
    let v = a.version().unwrap();
    q["body"] = json!(csv.replace("p,,2026", "p,c,2026"));
    assert!(run(&mut a, &q).is_err());
    assert_eq!(a.version().unwrap(), v);
    sync(&mut a, &mut b);
    let rows = b.rows().unwrap();
    assert_eq!(rows.len(), 5, "{rows:?}");
    let parent = rows.iter().find(|r| r["title"] == "Parent").unwrap();
    let child = rows.iter().find(|r| r["title"] == "Child").unwrap();
    assert_eq!(child["parentID"], parent["id"]);
    assert_eq!(child["tagIDs"].as_array().unwrap().len(), 2);
    assert_eq!(parent["recurrence"]["limit"], 5);
    assert_eq!(
        parent["taskDate"]["start"].as_f64().unwrap() - parent["reminder"].as_f64().unwrap(),
        600.0
    );
}

fn step(id: &str, parent: Option<&str>) -> Value {
    let mut row = json!({"id":id,"revision":1,"modified":0,"body":"","title":id,"project":"","trashed":false,"pinned":false});
    if let Some(parent) = parent {
        row["parentID"] = json!(parent);
    }
    row
}

fn change(db: &mut Store, id: &str, command: &str, now: f64) -> String {
    let rev = db.get(id).unwrap()["revision"].clone();
    run(db, &json!({"action":"taskChange","command":command,"now":now,"targets":[{"id":id,"revision":rev}]}))
        .unwrap()["name"].as_str().unwrap().to_owned()
}

#[test]
fn global_parent_completion_overrides_task_flags_and_tracks_preference_changes() {
    let mut db = replica(Domain::Tasks);
    let mut parent = step("p", Some("root"));
    parent["autoFinish"] = json!(true);
    db.create_tasks(&[
        step("root", None),
        parent,
        step("a", Some("p")),
        step("b", Some("p")),
    ])
    .unwrap();
    let complete = |db: &mut Store, id: &str, enabled: bool, now: f64| {
        let revision = db.get(id).unwrap()["revision"].clone();
        run(
            db,
            &json!({
                "action":"taskChange", "command":"complete", "now":now,
                "autoCompleteParent":enabled, "targets":[{"id":id,"revision":revision}]
            }),
        )
        .unwrap()
    };
    complete(&mut db, "a", true, 1.);
    assert!(db.get("p").unwrap()["completed"].is_null());
    complete(&mut db, "b", false, 2.);
    assert!(db.get("p").unwrap()["completed"].is_null());
    change(&mut db, "b", "reopen", 3.);
    let undo = complete(&mut db, "b", true, 4.);
    assert_eq!(db.get("root").unwrap()["completed"], 4.);
    db.reverse_selection(undo["name"].as_str().unwrap(), 5.)
        .unwrap();
    for id in ["root", "p", "b"] {
        assert!(db.get(id).unwrap()["completed"].is_null());
    }
}

#[test]
fn manual_and_automatic_completion_are_separate_and_reversible() {
    let mut db = replica(Domain::Tasks);
    let mut parent = step("p", None);
    let child = step("c", Some("p"));
    db.create_tasks(&[parent.clone(), child.clone()]).unwrap();
    change(&mut db, "c", "complete", 1.);
    assert!(db.get("p").unwrap()["completed"].is_null());
    change(&mut db, "c", "reopen", 2.);
    let undo = change(&mut db, "p", "completeAll", 3.);
    assert_eq!(db.get("c").unwrap()["completed"], 3.);
    let redo = db.reverse_selection(&undo, 4.).unwrap();
    for id in ["c", "p"] {
        assert!(db.get(id).unwrap()["completed"].is_null());
    }
    db.reverse_selection(&redo, 5.).unwrap();
    change(&mut db, "c", "reopen", 6.);
    assert_eq!(db.get("p").unwrap()["completed"], 3.);

    let mut db = replica(Domain::Tasks);
    parent["autoFinish"] = json!(true);
    db.create_tasks(&[parent, child]).unwrap();
    let undo = change(&mut db, "c", "complete", 7.);
    assert_eq!(db.get("p").unwrap()["completed"], 7.);
    let redo = db.reverse_selection(&undo, 8.).unwrap();
    for id in ["c", "p"] {
        assert!(db.get(id).unwrap()["completed"].is_null());
    }
    db.reverse_selection(&redo, 9.).unwrap();
    change(&mut db, "c", "reopen", 10.);
    assert!(db.get("p").unwrap()["completed"].is_null());
    change(&mut db, "c", "trash", 11.);
    assert!(db.get("p").unwrap()["completed"].is_null());
}

#[test]
fn concurrent_task_depth_overflow_is_projected_without_repair_writes() {
    let mut a = replica(Domain::Tasks);
    let mut b = replica(Domain::Tasks);
    a.create_tasks(&[
        step("a", None),
        step("b", Some("a")),
        step("c", Some("b")),
        step("d", Some("c")),
        step("e", Some("d")),
        step("f", Some("e")),
        step("moving", Some("b")),
    ])
    .unwrap();
    sync(&mut a, &mut b);

    // Each replica makes a legal change in isolation. Combined, the new
    // child's raw depth is seven and its own child's raw depth is eight.
    let mut moving = a.get("moving").unwrap();
    moving["parentID"] = json!("f");
    moving["revision"] = json!(2);
    a.save(&moving).unwrap();
    b.create_tasks(&[step("child", Some("moving")), step("leaf", Some("child"))])
        .unwrap();
    sync(&mut a, &mut b);
    sync(&mut b, &mut a);
    let query = json!({"scope":"All", "dayEnd":10});
    for db in [&mut a, &mut b] {
        let version = db.version().unwrap();
        let result = db.local_schedule(version, &query).unwrap();
        let plan = &result["rows"][0];
        assert_eq!(plan["projectionRoots"], json!(["child"]));
        assert_eq!(plan["order"].as_array().unwrap().len(), 9);
        assert_eq!(plan["depth"]["moving"], 6);
        assert_eq!(plan["depth"]["leaf"], 1);
        assert_eq!(db.get("child").unwrap()["parentID"], "moving");
        assert_eq!(db.version().unwrap(), version);
        let grant = haru_api::Grant {
            domain: Domain::Tasks,
            access: haru_api::Access::Write,
            collection: None,
            actor: "projection-test".into(),
        };
        let list = haru_api::Command::parse("list", json!({})).unwrap();
        let public = haru_core::execute(db, &grant, &list, None).unwrap();
        let child = public["rows"]
            .as_array()
            .unwrap()
            .iter()
            .find(|row| row["id"] == "child")
            .unwrap();
        assert!(child["parentID"].is_null());
        assert_eq!(db.get("child").unwrap()["parentID"], "moving");
    }

    // Correct the raw relationship locally, then watch the cut disappear
    // from both projections without losing the descendant.
    let mut child = b.get("child").unwrap();
    child["parentID"] = json!("e");
    child["revision"] = json!(child["revision"].as_u64().unwrap() + 1);
    b.save(&child).unwrap();
    sync(&mut b, &mut a);
    for db in [&mut a, &mut b] {
        let result = db.local_schedule(db.version().unwrap(), &query).unwrap();
        let plan = &result["rows"][0];
        assert!(plan["projectionRoots"].is_null());
        assert_eq!(plan["depth"]["child"], 5);
        assert_eq!(plan["depth"]["leaf"], 6);
    }
}

#[test]
fn concurrent_child_prevents_stale_rollup_on_both_replicas() {
    let mut a = replica(Domain::Tasks);
    let mut b = replica(Domain::Tasks);
    let mut parent = step("p", None);
    parent["autoFinish"] = json!(true);
    a.create_tasks(&[parent, step("c", Some("p"))]).unwrap();
    sync(&mut a, &mut b);
    change(&mut a, "c", "complete", 1.);
    b.create_tasks(&[step("new", Some("p"))]).unwrap();
    sync(&mut a, &mut b);
    sync(&mut b, &mut a);
    for db in [&a, &b] {
        assert!(db.get("p").unwrap()["completed"].is_null());
    }
    change(&mut b, "new", "complete", 2.);
    sync(&mut b, &mut a);
    assert_eq!(a.get("p").unwrap()["completed"], 2.);
    let new = step("later", Some("p"));
    let result = run(
        &mut a,
        &json!({"action":"createTasks","data":json!([new]).to_string()}),
    )
    .unwrap();
    assert!(a.get("p").unwrap()["completed"].is_null());
    a.reverse_selection(result["name"].as_str().unwrap(), 3.)
        .unwrap();
    assert_eq!(a.get("p").unwrap()["completed"], 2.);
}

#[test]
fn repeating_parent_resets_steps_and_undo_restores_occurrence() {
    let mut db = replica(Domain::Tasks);
    let mut parent = step("p", None);
    parent["body"] = json!("- [x] First");
    parent["recurrence"] = json!({"anchor":0,"cursor":0,"zone":"UTC","unit":"day","index":0,"days":21,"after":false,"interval":1,"reset":true});
    db.create_tasks(&[parent, step("c", Some("p"))]).unwrap();
    let undo = change(&mut db, "p", "completeAll", 1.);
    assert_eq!(db.get("p").unwrap()["recurrence"]["index"], 1);
    assert!(db.get("c").unwrap()["completed"].is_null());
    assert_eq!(db.get("p").unwrap()["body"], "- [ ] First");
    let redo = db.reverse_selection(&undo, 2.).unwrap();
    assert_eq!(db.get("p").unwrap()["recurrence"]["index"], 0);
    assert_eq!(db.get("p").unwrap()["body"], "- [x] First");
    db.reverse_selection(&redo, 3.).unwrap();
    assert_eq!(db.get("p").unwrap()["body"], "- [ ] First");
}

#[test]
fn task_connections_reject_reverse_duplicates_self_links_and_cycles() {
    let mut db = replica(Domain::Tasks);
    let other = "A37995F8-F00A-442F-9CF4-933611B27E00";
    db.create_tasks(&[step(ID, None), step(other, None)])
        .unwrap();
    let relate = |source: &str, target: &str| {
        json!({
            "action":"organize", "command":"link", "now":1.,
            "targets":[{"id":source,"revision":1}],
            "data":json!({"domain":"Tasks","id":target}).to_string()
        })
    };
    assert!(run(&mut db, &relate(ID, ID)).is_err());
    run(&mut db, &relate(ID, other)).unwrap();
    assert!(run(&mut db, &relate(other, ID)).is_err());
    let require = |source: &str, rev: i64, target: &str| {
        json!({
            "action":"taskChange","command":"require","now":2.,"value":target,
            "targets":[{"id":source,"revision":rev}]
        })
    };
    run(&mut db, &require(ID, 2, other)).unwrap();
    assert!(run(&mut db, &require(other, 1, ID)).is_err());
    assert!(run(&mut db, &require(other, 1, other)).is_err());
    assert_eq!(db.get(ID).unwrap()["dependencies"], json!([other]));
}

#[test]
fn habit_days_replicate_without_task_occurrences() {
    let mut a = replica(Domain::Tasks);
    let mut b = replica(Domain::Tasks);
    let mut habit = json!({"id":"group:read","kind":"habit","name":"Read","body":"","revision":1,
        "habit":{"details":"","paused":false,"goals":[{"from":"2026-12-28","target":0,
        "schedule":"weekly","weekdays":[],"firstWeekday":2,"unit":"minutes"}]}});
    assert!(a.save(&habit).is_err());
    habit["habit"]["goals"][0]["target"] = json!(150);
    a.save(&habit).unwrap();
    sync(&mut a, &mut b);
    let entry = |day: &str| {
        json!({"id":format!("group:read:{day}"),"kind":"habitDay","name":day,"body":"","revision":1,
        "checkIn":{"habitID":"group:read","day":day,"zone":"Asia/Seoul","amount":30,"recorded":42}})
    };
    assert!(a.save(&entry("2026-12-32")).is_err());
    a.save(&entry("2026-12-28")).unwrap();
    b.save(&entry("2026-12-29")).unwrap();
    sync(&mut a, &mut b);
    sync(&mut b, &mut a);
    for db in [&mut a, &mut b] {
        for day in ["28", "29"] {
            assert_eq!(
                db.get(&format!("group:read:2026-12-{day}")).unwrap()["checkIn"]["amount"],
                30
            );
        }
        let plan = db
            .local_schedule(db.version().unwrap(), &json!({"scope":"All","dayEnd":800}))
            .unwrap();
        assert!(!plan.to_string().contains("group:read"), "{plan}");
    }

    let change = |command: &str, revision: i64| {
        json!({
            "action":"organize","command":command,"now":100.,
            "targets":[{"id":"group:read","revision":revision}]
        })
    };
    run(&mut a, &change("trashCollection", 1)).unwrap();
    run(&mut a, &change("restoreCollection", 2)).unwrap();
    assert_eq!(
        a.get("group:read:2026-12-28").unwrap()["checkIn"]["amount"],
        30
    );
    run(&mut a, &change("trashCollection", 3)).unwrap();
    run(&mut a, &change("purgeCollection", 4)).unwrap();
    sync(&mut a, &mut b);
    for id in [
        "group:read",
        "group:read:2026-12-28",
        "group:read:2026-12-29",
    ] {
        let row = b.get(id).unwrap();
        assert_eq!(row["purged"], true);
        assert!(row["habit"].is_null() && row["checkIn"].is_null());
    }
}

#[test]
fn habit_conversion_preserves_task_and_checks_revisions() {
    let mut db = replica(Domain::Tasks);
    let mut task = step(ID, None);
    let rule = json!({"anchor":0,"cursor":0,"zone":"UTC","unit":"day","days":1,
        "interval":1,"index":1,"after":false,"reset":true});
    task["recurrence"] = rule.clone();
    task["planned"] = json!(0);
    task["history"] = json!([{"scheduled":-86400,"at":-86400,"skipped":false}]);
    db.create_tasks(&[task.clone()]).unwrap();
    let habit = json!({"id":"group:read","kind":"habit","name":"Read","body":"","revision":1,
        "habit":{"sourceTask":ID,"details":"","paused":false,"goals":[{"from":"2026-12-28",
        "target":1,"schedule":"daily","weekdays":[],"firstWeekday":2,"unit":"count"}]}});
    let start = json!({"action":"organize","command":"trackHabit","now":10.,
        "targets":[{"id":ID,"revision":1}],"data":habit.to_string()});
    run(&mut db, &start).unwrap();
    assert!(run(&mut db, &start).is_err());
    let plan = db
        .local_schedule(db.version().unwrap(), &json!({"scope":"All","dayEnd":800}))
        .unwrap();
    assert!(!plan.to_string().contains(ID));
    let stop = json!({"action":"organize","command":"resumeTask","now":20.,
        "targets":[{"id":"group:read","revision":1}],
        "data":json!({"planned":3600,"recurrence":rule}).to_string()});
    run(&mut db, &stop).unwrap();
    let restored = db.get(ID).unwrap();
    assert_eq!(restored["title"], "Read");
    assert_eq!(restored["history"], task["history"]);
    assert!(restored["habitOwner"].is_null());
    assert_eq!(db.get("group:read").unwrap()["habit"]["stopped"], true);
}

#[test]
fn cached_schedule_matches_full_row_schedule_for_muted_tasks() {
    let mut db = Store::open(":memory:", Domain::Tasks).unwrap();
    db.create_tasks(&[
        json!({"id":ID,"revision":1,"modified":0,"body":"","title":"Muted","project":"",
            "trashed":false,"pinned":false,"reminder":300,"alertMinutes":[5],
            "snoozedUntil":320,"subscribed":false,
            "placeAlert":{"latitude":37.5,"longitude":127.0,"leaving":false,"radius":200}}),
        json!({"id":"old","revision":1,"modified":100,"body":"","title":"Old","project":"",
            "trashed":true,"deletedAt":50}),
        json!({"id":"new","revision":1,"modified":10,"body":"","title":"New","project":"",
            "trashed":true,"deletedAt":90}),
    ])
    .unwrap();
    let generation = db.version().unwrap();
    for query in [
        json!({"scope":"All","dayEnd":800}),
        json!({"scope":"Trash","dayEnd":800}),
    ] {
        let cached = db.local_schedule(generation, &query).unwrap();
        let mut full = query.clone();
        full["rows"] = json!(db.rows().unwrap());
        let direct = haru_model::tasks::plan(&full).unwrap();
        for key in ["order", "alerts", "reminders", "places", "matrix"] {
            assert_eq!(cached["rows"][0][key], direct[key], "{key} diverged");
        }
    }
}

#[test]
fn board_worker_reads_only_the_requested_library_generation() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("tasks.sqlite");
    let mut writer = Store::open(path.to_str().unwrap(), Domain::Tasks).unwrap();
    let read = |generation: i64, board: bool| {
        let data = json!({"scope":"All", "dayEnd":800, "boardOnly":board});
        query(
            json!({"domain":"Tasks", "path":path, "action":"localSchedule",
            "version":generation, "data":data.to_string()}),
        )
    };
    let prior = writer.version().unwrap();
    assert_eq!(read(prior, false)["rows"][0]["order"], json!([]));
    writer
        .create_tasks(&[json!({"id":ID,"revision":1,"modified":0,"body":"",
        "project":"","title":"Review","trashed":false,"pinned":true})])
        .unwrap();
    let current = writer.version().unwrap();
    assert_ne!(current, prior);
    let list = read(current, false);
    std::thread::scope(|s| {
        s.spawn(|| {
            assert_eq!(read(prior, true), json!({}));
            let board = read(current, true);
            assert_eq!(board["rows"][0]["order"], json!([ID]));
            assert_eq!(board["rows"][0]["order"], list["rows"][0]["order"]);
            assert!(board["rows"][0].get("matrix").is_none());
        });
    });
}
