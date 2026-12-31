use haru_core::{run, Store};
use haru_model::{Domain, Result};
use serde_json::json;

#[test]
fn native_board_edit_is_revision_checked_and_replicates() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    let mut peer = Store::open(":memory:", Domain::Notes)?;
    for store in [&mut db, &mut peer] {
        store.sync(&json!({"action":"syncBind","account":"owner"}))?;
    }
    db.capture(&json!({
        "now": 10, "data": json!([{"id":"n","title":"Sketch","body":"본문"}]).to_string()
    }))?;
    let add = json!({"action":"editBoard","id":"n","revision":1,"now":11,
        "changes":{"put":{"a":{"x":2,"y":3,"text":"card"}},"positions":{},"remove":[]}});
    assert!(run(&mut db, &add)?["name"].is_string());
    assert!(run(&mut db, &add).is_err());
    let moved = json!({"action":"editBoard","id":"n","revision":2,"now":12,
        "changes":{"positions":{"a":[10,11]}}});
    assert!(run(&mut db, &moved)?["name"].is_string());
    transfer(&mut db, &mut peer)?;
    let note = peer.get("n")?;
    assert_eq!(note["body"], "본문");
    assert_eq!(note["board"]["a"]["y"], 11.0);
    Ok(())
}

fn transfer(from: &mut Store, to: &mut Store) -> Result<()> {
    let pending = from.sync(&json!({"action":"syncPending","account":"owner"}))?;
    for packet in pending["records"].as_array().unwrap() {
        to.sync(&json!({"action":"syncImport","account":"owner",
            "name":packet["name"],"payload":packet["payload"]}))?;
    }
    Ok(())
}

#[test]
fn concurrent_move_and_target_deletion_merge_in_both_directions() -> Result<()> {
    let mut left = Store::open(":memory:", Domain::Notes)?;
    let mut right = Store::open(":memory:", Domain::Notes)?;
    for store in [&mut left, &mut right] {
        store.sync(&json!({"action":"syncBind","account":"owner"}))?;
    }
    left.capture(&json!({"now":10,"data":json!([{
        "id":"n","title":"Shared sketch","body":"Keep this text"
    }]).to_string()}))?;
    run(
        &mut left,
        &json!({"action":"editBoard","id":"n","revision":1,"now":11,
        "changes":{"put":{
            "a":{"x":1,"y":2,"text":"from","target":"b","groupID":"pair","rotation":1.2,"scale":1.25},
            "b":{"x":3,"y":4,"text":"to"},
            "c":{"x":5,"y":6,"text":"independent","groupID":"pair","rotation":1.2,"scale":1.25}
        }}}),
    )?;
    transfer(&mut left, &mut right)?;
    let revision = right.get("n")?["revision"].clone();
    run(
        &mut right,
        &json!({"action":"editBoard","id":"n","revision":revision,"now":12,
        "changes":{"remove":["b"]}}),
    )?;
    run(
        &mut left,
        &json!({"action":"editBoard","id":"n","revision":2,"now":13,
        "changes":{"positions":{"c":[42,43]}}}),
    )?;
    transfer(&mut right, &mut left)?;
    transfer(&mut left, &mut right)?;
    let row = left.get("n")?;
    assert_eq!(row["board"], right.get("n")?["board"]);
    for key in ["a", "c"] {
        assert_eq!(row["board"][key]["groupID"], "pair");
        assert_eq!(row["board"][key]["scale"], 1.25);
        assert_eq!(row["board"][key]["rotation"], 1.2);
    }
    assert_eq!(row["board"]["a"]["text"], "from");
    assert!(row["board"]["a"]["target"].is_null());
    assert!(row["board"].get("b").is_none());
    assert_eq!(row["board"]["c"]["x"], 42.0);
    assert_eq!(row["body"], "Keep this text");
    Ok(())
}
