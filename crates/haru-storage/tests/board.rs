use haru_model::{Domain, Result};
use haru_storage::Store;
use serde_json::json;

#[test]
fn board_changes_persist_and_undo_without_replacing_note_text() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    let mut note = db.capture(&json!({
        "now": 10, "data": json!([{"id":"test","title":"Title","body":"본문"}]).to_string()
    }))?.remove(0);
    note["revision"] = json!(2);
    note["modified"] = json!(11);
    note["board"] = json!({"a":{"x":13.5,"y":14,"text":"안녕"}});
    let undo = db.save_properties(&note, &json!({}))?.unwrap();
    assert_eq!(db.get("test")?["board"], note["board"]);
    let redo = db.reverse_selection(&undo, 12.)?;
    assert!(db.get("test")?.get("board").is_none());
    db.reverse_selection(&redo, 13.)?;
    let restored = db.get("test")?;
    assert_eq!(restored["board"], note["board"]);
    assert_eq!(restored["body"], "본문");
    Ok(())
}

#[test]
fn image_and_ink_round_trip_without_body_links() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    let mut note = db.capture(&json!({
        "now": 10, "data": json!([{"id":"n","title":"Title","body":"unchanged"}]).to_string()
    }))?.remove(0);
    let bytes = b"synthetic image bytes";
    let key = haru_storage::media::file_key(Domain::Notes, bytes)?;
    let files = json!({key.clone():haru_replica::encode(bytes)});
    note["revision"] = json!(2);
    note["board"] = json!({
        "photo":{"x":10,"y":1,"text":"","image":key},
        "line":{"x":9,"y":7,"text":"","ink":[[1,2],[2,3]],"pigment":"ink","weight":3}
    });
    db.save_properties(&note, &files)?;
    let saved = db.get("n")?;
    assert_eq!(saved["body"], "unchanged");
    assert_eq!(saved["board"], note["board"]);
    assert_eq!(db.export_files(&[saved])?, files);
    note["revision"] = json!(3);
    note["board"]["line"]["ink"] = json!([[1,2],[3]]);
    assert!(db.save_properties(&note, &json!({})).is_err());
    note["board"]["line"]["ink"] = json!([[1,2],[3,4]]);
    note["board"]["photo"]["image"] = json!("bad");
    assert!(db.save_properties(&note, &json!({})).is_err());
    Ok(())
}

#[test]
fn pressure_round_trips_and_rejects_bad_samples() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    let mut note = db.capture(&json!({
        "now": 10, "data": json!([{"id":"n","title":"Sketch","body":"ink"}]).to_string()
    }))?.remove(0);
    note["revision"] = json!(2);
    note["board"] = json!({"pen":{"x":0,"y":0,"text":"","ink":[[0,0],[2,3],[4,5]],
        "weight":5,"pigment":"ink","pressure":[0,0.45,1]}});
    db.save_properties(&note,&json!({}))?;
    assert_eq!(db.get("n")?["board"],note["board"]);
    note["revision"] = json!(3);
    for bad in [json!([0,1]),json!([0,-1,1]),json!([0,2,1]),json!([0,"x",1])] {
        note["board"]["pen"]["pressure"] = bad;
        assert!(db.save_properties(&note,&json!({})).is_err());
    }
    Ok(())
}

#[test]
fn undo_keeps_only_touched_cards_and_replays_a_group_edit() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    let mut note = db.capture(&json!({
        "now": 10, "data": json!([{"id":"n","title":"Sketch","body":"body"}]).to_string()
    }))?.remove(0);
    note["revision"] = json!(2);
    let initial = json!({
        "a":{"x":1,"y":2,"text":"move","target":"b"},
        "b":{"x":9,"y":2,"text":"remove"},
        "c":{"x":3,"y":2,"text":"untouched"}
    });
    note["board"] = initial.clone();
    db.save_properties(&note,&json!({}))?;
    note["revision"] = json!(3);
    note["board"]["a"] = json!({"x":4,"y":4,"text":"move","target":"d"});
    note["board"].as_object_mut().unwrap().remove("b");
    note["board"]["d"] = json!({"x":20,"y":2,"text":"add"});
    let undo = db.save_properties(&note,&json!({}))?.unwrap();
    assert!(!undo.contains("untouched"));
    let redo = db.reverse_selection(&undo,12.)?;
    assert_eq!(db.get("n")?["board"],initial);
    assert!(db.reverse_selection(&undo,13.).is_err());
    assert!(!redo.contains("untouched"));
    db.reverse_selection(&redo,14.)?;
    assert_eq!(db.get("n")?["board"],note["board"]);
    Ok(())
}
