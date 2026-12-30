use haru_core::{request, run, Store};
use haru_model::Domain;
use serde_json::json;
const ID: &str = "AA70FF4E-F492-4406-AF45-89BDDC8A6D7D";
const SECOND: &str = "5C2BA790-EAC2-4585-B32F-442155D9F6AC";
#[test]
fn retry_and_append() {
    for domain in [Domain::Tasks, Domain::Journal, Domain::Notes] {
        let mut db = Store::open(":memory:", domain).unwrap();
        let mut q = json!({"action":"quickAdd","body":"first","requestID":ID,"now":60.0,"media":{"image.png":"AQID"}});
        let first = run(&mut db, &q).unwrap();
        assert!(first["rows"][0]["body"]
            .as_str()
            .unwrap()
            .contains("haru-file:"));
        q["now"] = json!(75.0);
        assert_eq!(run(&mut db, &q).unwrap()["changed"], false);
        q["body"] = json!("changed");
        assert!(run(&mut db, &q).is_err());
        let mut append = json!({"action":"quickAdd","body":"second","requestID":SECOND,"id":ID,"revision":4,"now":90.0});
        assert!(run(&mut db, &append).is_err());
        append["revision"] = json!(1);
        run(&mut db, &append).unwrap();
        assert_eq!(run(&mut db, &append).unwrap()["changed"], false);
        assert_eq!(db.get(ID).unwrap()["revision"], 2);
        if domain == Domain::Tasks {
            assert_eq!(db.get(ID).unwrap()["created"], 60.0);
        }
    }
}
#[test]
fn draft_isolation_and_conflicts() {
    let mut db = Store::open(":memory:", Domain::Journal).unwrap();
    let mut q = json!({"action":"captureDraft","command":"save","name":"Tasks","id":ID,"revision":0,"data":json!({"id":ID,"body":"secret"}).to_string()});
    assert!(run(&mut db, &q).is_err());
    q["name"] = json!("editing");
    let version = db.version().unwrap();
    run(&mut db, &q).unwrap();
    assert!(run(&mut db, &q).is_err());
    q["revision"] = json!(1);
    q["name"] = json!("inbox");
    run(&mut db, &q).unwrap();
    assert_eq!(db.version().unwrap(), version);
    let list = json!({"action":"captureDraft","command":"list","name":"inbox"});
    assert_eq!(run(&mut db, &list).unwrap()["rows"][0]["preview"], "secret");
    q["command"] = json!("remove");
    assert!(run(&mut db, &q).is_err());
    q["revision"] = json!(2);
    run(&mut db, &q).unwrap();
    assert_eq!(run(&mut db, &list).unwrap()["rows"], json!([]));
}
#[test]
fn plan() {
    for (body, kind) in [
        ("내일 전화 !1\n본문", "Tasks"),
        ("오늘은 기뻤다", "Journal"),
        ("Paper notes", "Notes"),
    ] {
        let p =
            request(&json!({"action":"capturePlan","body":body,"zone":"Asia/Seoul"}).to_string())
                .unwrap();
        assert_eq!(p["rows"][0]["suggestion"], kind);
    }
}
#[test]
fn batch_replays_and_metadata_survives() {
    let mut db = Store::open(":memory:", Domain::Tasks).unwrap();
    let batch = json!({"action":"quickAdd","requestID":ID,"batch":true,"body":"- milk\n- [ ] bread","now":70.0});
    let first = run(&mut db, &batch).unwrap();
    assert_eq!(first["rows"].as_array().unwrap().len(), 2);
    assert_eq!(first["rows"][0]["title"], "milk");
    assert_eq!(first["rows"], run(&mut db, &batch).unwrap()["rows"]);
    let single = json!({"action":"quickAdd","requestID":SECOND,"title":"buy","body":"","priority":3,"planned":123.0,"now":71.0});
    let row = &run(&mut db, &single).unwrap()["rows"][0];
    assert_eq!(row["priority"], 3);
    assert_eq!(row["taskDate"]["start"], 123.0);
}

#[test]
fn encrypted_reopen_and_prepend() {
    let scratch = tempfile::tempdir().unwrap();
    let root = scratch.path();
    let file = root.join("journal.sqlite");
    let path = file.to_str().unwrap();
    let open = || Store::open_encrypted(path, Domain::Journal, &[8; 32]).unwrap();
    let draft = json!({"action":"captureDraft","command":"save","name":"editing","id":ID,"revision":0,
        "data":json!({"id":ID,"body":"hush-private-moment"}).to_string()});
    run(&mut open(), &draft).unwrap();
    let mut read = draft.clone();
    read["revision"] = json!(1);
    read["command"] = json!("read");
    assert_eq!(run(&mut open(), &read).unwrap()["name"], draft["data"]);
    let create =
        json!({"action":"quickAdd","requestID":ID,"body":"hush-private-moment","now":100.0});
    run(&mut open(), &create).unwrap();
    let insert = json!({"action":"quickAdd","requestID":SECOND,"id":ID,"revision":1,"prepend":true,"body":"before","now":110.0});
    run(&mut open(), &insert).unwrap();
    assert_eq!(
        run(&mut open(), &insert).unwrap()["rows"][0]["body"],
        "before\nhush-private-moment"
    );
    assert!(!String::from_utf8_lossy(&std::fs::read(file).unwrap()).contains("hush-private-moment"));
}

#[test]
fn intelligent_capture_replays_without_recomputing_relative_dates() {
    let mut store = Store::open(":memory:", Domain::Tasks).unwrap();
    let mut command = json!({"action":"quickAdd","requestID":ID,"parseZone":"Asia/Seoul","now":820000000.0,
        "body":"Review !1 매주 월요일 오후 3시 for 30min remind me 10min before\nBody #literal"});
    let first = run(&mut store, &command).unwrap();
    let row = &first["rows"][0];
    assert_eq!(row["title"], "Review");
    assert_eq!(row["body"], "Body #literal");
    assert_eq!(row["taskDate"]["kind"], "timeRange");
    assert_eq!(
        row["taskDate"]["end"].as_i64().unwrap() - row["taskDate"]["start"].as_i64().unwrap(),
        1800
    );
    assert!(row["estimate"].is_null());
    assert_eq!(row["priority"], 3);
    assert_eq!(row["recurrence"]["unit"], "week");
    assert_eq!(
        row["taskDate"]["start"].as_f64().unwrap() - row["reminder"].as_f64().unwrap(),
        600.
    );
    command["now"] = json!(830000000.0);
    let second = run(&mut store, &command).unwrap();
    assert_eq!(second["changed"], false);
    assert_eq!(second["rows"][0]["taskDate"], row["taskDate"]);
    for domain in [Domain::Notes, Domain::Journal] {
        assert!(run(&mut Store::open(":memory:", domain).unwrap(), &command).is_err());
    }
}

#[test]
fn localized_recurrence_advances_in_the_existing_task_engine() {
    for row in include_str!("../../haru-input/tests/languages.tsv")
        .lines()
        .filter(|s| !s.starts_with('#'))
    {
        let cols: Vec<_> = row.split('|').collect();
        let mut store = Store::open(":memory:", Domain::Tasks).unwrap();
        let request = json!({"action":"quickAdd","requestID":ID,"parseZone":"Asia/Seoul","locale":cols[0],
            "now":820026000.0,"body":format!("Review {} 15:30 {}",cols[3],cols[2])});
        let mut task = run(&mut store, &request).unwrap()["rows"][0].clone();
        assert_eq!(task["title"], "Review", "{request} {task}");
        let first = task["taskDate"]["start"].as_f64().unwrap();
        assert_eq!(first - task["reminder"].as_f64().unwrap(), 600.);
        haru_model::recurrence::toggle(&mut task, first, false).unwrap();
        let next = task["taskDate"]["start"].as_f64().unwrap();
        assert_eq!(next - first, 7. * 86400., "{request}");
        assert_eq!(next - task["reminder"].as_f64().unwrap(), 600.);
    }
}

#[test]
fn lunar_anniversary_stays_on_lunar_new_year() {
    for body in [
        "Review 매년 음력 1월 1일 15:30 10분 전 알림",
        "Review 매년 설날 15:30 10분 전 알림",
    ] {
        let mut store = Store::open(":memory:", Domain::Tasks).unwrap();
        let request = json!({"action":"quickAdd","requestID":ID,"parseZone":"Asia/Seoul","locale":"ko-KR",
            "now":820026000.0,"body":body});
        let mut task = run(&mut store, &request).unwrap()["rows"][0].clone();
        assert_eq!(task["title"], "Review", "{task}");
        assert_eq!(task["recurrence"]["calendar"], "dangi", "{task}");
        let first = task["taskDate"]["start"].as_f64().unwrap();
        assert_eq!(first, 823651200. + 23400.);
        haru_model::recurrence::toggle(&mut task, first, false).unwrap();
        assert_eq!(
            task["taskDate"]["start"].as_f64(),
            Some(854236800. + 23400.)
        );
        assert_eq!(task["reminder"].as_f64(), Some(854236800. + 22800.));
    }
}
