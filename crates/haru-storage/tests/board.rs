use haru_model::{Domain, Result};
use haru_storage::Store;
use serde_json::json;

#[test]
fn board_changes_persist_and_undo_without_replacing_note_text() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    let mut note = db
        .capture(&json!({
            "now": 10, "data": json!([{"id":"test","title":"Title","body":"본문"}]).to_string()
        }))?
        .remove(0);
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
    let mut note = db
        .capture(&json!({
            "now": 10, "data": json!([{"id":"n","title":"Title","body":"unchanged"}]).to_string()
        }))?
        .remove(0);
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
    note["board"]["line"]["ink"] = json!([[1, 2], [3]]);
    assert!(db.save_properties(&note, &json!({})).is_err());
    note["board"]["line"]["ink"] = json!([[1, 2], [3, 4]]);
    note["board"]["photo"]["image"] = json!("bad");
    assert!(db.save_properties(&note, &json!({})).is_err());
    Ok(())
}

#[test]
fn pressure_round_trips_and_rejects_bad_samples() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    let mut note = db
        .capture(&json!({
            "now": 10, "data": json!([{"id":"n","title":"Sketch","body":"ink"}]).to_string()
        }))?
        .remove(0);
    note["revision"] = json!(2);
    note["board"] = json!({"pen":{"x":0,"y":0,"text":"","ink":[[0,0],[2,3],[4,5]],
        "weight":5,"pigment":"ink","pressure":[0,0.45,1]}});
    db.save_properties(&note, &json!({}))?;
    assert_eq!(db.get("n")?["board"], note["board"]);
    note["revision"] = json!(3);
    for bad in [
        json!([0, 1]),
        json!([0, -1, 1]),
        json!([0, 2, 1]),
        json!([0, "x", 1]),
    ] {
        note["board"]["pen"]["pressure"] = bad;
        assert!(db.save_properties(&note, &json!({})).is_err());
    }
    Ok(())
}

#[test]
fn undo_keeps_only_touched_cards_and_replays_a_group_edit() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    let mut note = db
        .capture(&json!({
            "now": 10, "data": json!([{"id":"n","title":"Sketch","body":"body"}]).to_string()
        }))?
        .remove(0);
    note["revision"] = json!(2);
    let initial = json!({
        "a":{"x":1,"y":2,"text":"move","target":"b"},
        "b":{"x":9,"y":2,"text":"remove"},
        "c":{"x":3,"y":2,"text":"untouched"}
    });
    note["board"] = initial.clone();
    db.save_properties(&note, &json!({}))?;
    note["revision"] = json!(3);
    note["board"]["a"] = json!({"x":4,"y":4,"text":"move","target":"d"});
    note["board"].as_object_mut().unwrap().remove("b");
    note["board"]["d"] = json!({"x":20,"y":2,"text":"add"});
    let undo = db.save_properties(&note, &json!({}))?.unwrap();
    assert!(!undo.contains("untouched"));
    let redo = db.reverse_selection(&undo, 12.)?;
    assert_eq!(db.get("n")?["board"], initial);
    assert!(db.reverse_selection(&undo, 13.).is_err());
    assert!(!redo.contains("untouched"));
    db.reverse_selection(&redo, 14.)?;
    assert_eq!(db.get("n")?["board"], note["board"]);
    Ok(())
}

#[test]
fn targeted_board_transactions_are_atomic_and_reversible() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    db.capture(&json!({
        "now": 10, "data": json!([{"id":"n","title":"Title","body":"본문"}]).to_string()
    }))?;
    let add = json!({"put":{
        "a":{"x":0,"y":1,"text":"connected","target":"b"},
        "c":{"x":3,"y":2,"text":"untouched"},
        "b":{"x":2,"y":3,"text":"","ink":[[0,0],[2,3]],"weight":4,"pigment":"blue","pressure":[0,1]}
    }});
    let (before, _) = db.edit_board("n", 1, &add, 11., &json!({}))?;
    let moves = json!({"positions":{"a":[15,25],"b":[20,30]}});
    assert!(db.edit_board("n", 1, &moves, 12., &json!({})).is_err());
    for bad in [
        json!({"positions":{"a":[1,2],"missing":[0,0]}}),
        json!({"positions":{"a":[-1,0]}}),
        json!({"remove":["b"],"positions":{"b":[1,1]}}),
        json!({"put":{"bad":{"x":0,"y":0,"text":"","image":"bad"}}}),
    ] {
        assert!(db.edit_board("n", 2, &bad, 12., &json!({})).is_err());
        assert_eq!(db.get("n")?, *before);
    }
    let (moved, token) = db.edit_board("n", 2, &moves, 13., &json!({}))?;
    assert_eq!(moved["board"]["b"]["pressure"], json!([0, 1]));
    assert_eq!(moved["board"]["a"]["x"], 15.0);
    assert_eq!(moved["revision"], 3);
    assert!(!token.contains("본문") && !token.contains("untouched"));
    let redo = db.reverse_selection(&token, 14.)?;
    assert_eq!(db.get("n")?["board"], before["board"]);
    db.reverse_selection(&redo, 15.)?;
    let row = db.get("n")?;
    assert_eq!(row["board"], moved["board"]);
    let (removed, _) = db.edit_board(
        "n",
        row["revision"].as_i64().unwrap(),
        &json!({"remove":["b"]}),
        16.,
        &json!({}),
    )?;
    assert!(removed["board"]["a"].get("target").is_none());
    assert_eq!(removed["body"], "본문");
    Ok(())
}

#[test]
fn targeted_first_and_last_card_restore_board_presence() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    db.capture(&json!({
        "now": 10, "data": json!([{"id":"n","title":"Sketch","body":"body"}]).to_string()
    }))?;
    let add = json!({"put":{"a":{"x":0,"y":1,"text":"card"}}});
    let (note, undo) = db.edit_board("n", 1, &add, 11., &json!({}))?;
    let redo = db.reverse_selection(&undo, 12.)?;
    assert!(db.get("n")?.get("board").is_none());
    db.reverse_selection(&redo, 13.)?;
    let revision = db.get("n")?["revision"].as_i64().unwrap();
    let (empty, undo) = db.edit_board("n", revision, &json!({"remove":["a"]}), 14., &json!({}))?;
    assert!(empty.get("board").is_none());
    db.reverse_selection(&undo, 15.)?;
    assert_eq!(db.get("n")?["board"], note["board"]);
    Ok(())
}

#[test]
fn drawing_and_preview_travel_together() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    db.capture(&json!({
        "now": 10, "data": json!([{"id":"n","title":"Sketch","body":"body"}]).to_string()
    }))?;
    let source = b"editable ink";
    let preview = b"ink preview";
    let drawing = haru_storage::media::file_key(Domain::Notes, source)?;
    let image = haru_storage::media::file_key(Domain::Notes, preview)?;
    let files = json!({
        image.clone():haru_replica::encode(preview),
        drawing.clone():haru_replica::encode(source)
    });
    let mut edit = json!({"put":{"a":{"x":1,"y":2,"text":"Sketch","drawing":drawing}}});
    assert!(db.edit_board("n", 1, &edit, 11., &json!({})).is_err());
    edit["put"]["a"]["image"] = json!(image);
    let wrong = json!({drawing.clone():haru_replica::encode(preview)});
    assert!(db.edit_board("n", 1, &edit, 11., &wrong).is_err());
    db.edit_board("n", 1, &edit, 11., &files)?;
    let (moved, _) = db.edit_board("n", 2, &json!({"positions":{"a":[3,4]}}), 12., &json!({}))?;
    assert_eq!(
        db.export_files(std::slice::from_ref(moved.as_ref()))?,
        files
    );
    Ok(())
}

#[test]
fn cached_projection_never_overwrites_another_connection_or_a_failed_edit() -> Result<()> {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("notes.sqlite");
    let open = || Store::open(path.to_str().unwrap(), Domain::Notes);
    let mut db = open()?;
    db.capture(&json!({
        "now": 10, "data": json!([{"id":"n","title":"Sketch","body":"body"}]).to_string()
    }))?;
    db.edit_board(
        "n",
        1,
        &json!({"put":{"a":{"x":0,"y":1,"text":"A"}}}),
        11.,
        &json!({}),
    )?;
    let mut other = open()?;
    other.edit_board(
        "n",
        2,
        &json!({"put":{"b":{"x":1,"y":2,"text":"B"}}}),
        12.,
        &json!({}),
    )?;
    db.edit_board("n", 3, &json!({"positions":{"a":[4,5]}}), 13., &json!({}))?;
    let invalid = json!({"positions":{"a":[55,55],"b":[-1,0]}});
    assert!(db.edit_board("n", 4, &invalid, 14., &json!({})).is_err());
    db.edit_board("n", 4, &json!({"positions":{"b":[6,7]}}), 15., &json!({}))?;
    assert_eq!(db.get("n")?["board"]["a"]["x"], 4.0);
    assert_eq!(db.get("n")?["board"]["b"]["text"], "B");
    drop(db);
    drop(other);
    let mut reopened = open()?;
    assert_eq!(reopened.reconcile_documents()?, 1);
    assert_eq!(reopened.get("n")?["board"]["b"]["y"], 7.0);
    Ok(())
}

#[test]
fn board_projection_preserves_rich_content_across_encrypted_reopen() -> Result<()> {
    use haru_model::rich;
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("rich.sqlite");
    let open = || Store::open_encrypted(path.to_str().unwrap(), Domain::Notes, &[37; 32]);
    let mut db = open()?;
    let body = "**한글** 🌱\n[Docs](https://example.com)";
    db.capture(&json!({
        "now": 10, "data": json!([{"id":"n","title":"Sketch","body":body}]).to_string()
    }))?;
    let mut note = db.get("n")?;
    rich::Fragment::from_row(&note)?.write_document(&mut note)?;
    note["revision"] = json!(2);
    note["modified"] = json!(11);
    db.save(&note)?;
    let create = json!({"put":{"a":{"x":1,"y":1,"text":"A"}}});
    db.edit_board("n", 2, &create, 12., &json!({}))?;
    db.edit_board("n", 3, &json!({"positions":{"a":[10,20]}}), 13., &json!({}))?;
    drop(db);
    let mut reopened = open()?;
    assert_eq!(reopened.reconcile_documents()?, 1);
    let row = reopened.get("n")?;
    assert_eq!(row["board"]["a"]["x"], 10.0);
    assert_eq!(row["richBlocks"], note["richBlocks"]);
    assert_eq!(rich::export(&row)["body"], body);
    Ok(())
}

#[test]
fn transform_batch_is_atomic_and_reversible() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Notes)?;
    db.capture(&json!({
        "now":10,"data":json!([{"id":"n","title":"Sketch","body":"body"}]).to_string()
    }))?;
    let base = json!({"a":{"x":1,"y":2,"text":"A"},
        "b":{"x":5,"y":8,"text":"","ink":[[0,0],[2,1]],"weight":2,"pigment":"blue","pressure":[0.1,0.9]}});
    db.edit_board("n", 1, &json!({"put":base}), 11., &json!({}))?;
    let mut transformed = base.clone();
    for key in ["a", "b"] {
        transformed[key]["groupID"] = json!("pair");
        transformed[key]["rotation"] = json!(1.234);
        transformed[key]["scale"] = json!(1.25);
    }
    for (key, bad) in [
        ("scale", json!(0)),
        ("scale", json!("2")),
        ("rotation", json!(90)),
        ("groupID", json!("")),
        ("groupID", json!(12)),
    ] {
        let mut invalid = transformed.clone();
        invalid["b"][key] = bad;
        assert!(db
            .edit_board("n", 2, &json!({"put":invalid}), 12., &json!({}))
            .is_err());
        assert_eq!(db.get("n")?["board"], base);
    }
    let (_, undo) = db.edit_board("n", 2, &json!({"put":transformed}), 12., &json!({}))?;
    let redo = db.reverse_selection(&undo, 13.)?;
    assert_eq!(db.get("n")?["board"], base);
    db.reverse_selection(&redo, 14.)?;
    assert_eq!(db.get("n")?["board"], transformed);
    Ok(())
}
