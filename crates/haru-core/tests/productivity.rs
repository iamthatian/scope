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
