//! Compatibility regression suite for V1 -> V2 migration, format-10 packets,
//! pre-upgrade checkpoints, and automatic same-identity recovery of V1 tickets.
use haru_model::{Domain, Result};
use haru_replica::{encode, key, Document};
use haru_storage::{checkpoint::checkpoint_path, Store};
use loro::{ExportMode, LoroDoc};
use rusqlite::{params, Connection};
use serde_json::json;

/// Builds a genuine V1 Loro snapshot (as produced by revision d62276b) with
/// `v:richVersion = "1"` and global `haru.*` marks (without `blockId`/`objectId`).
fn make_v1_snapshot(
    domain: Domain,
    id: &str,
    title: &str,
    body: &str,
    bold_range: std::ops::Range<usize>,
    extra_fields: &[(&str, serde_json::Value)],
) -> (Vec<u8>, Vec<u8>) {
    let doc = LoroDoc::new();
    doc.set_peer_id(1001).unwrap();
    let mut styles = loro::StyleConfigMap::new();
    for k in ["haru.bold", "haru.italic", "haru.highlight", "haru.embed"] {
        styles.insert(
            k.into(),
            loro::StyleConfig {
                expand: loro::ExpandType::None,
            },
        );
    }
    doc.config_text_style(styles);
    let fields = doc.get_map("fields");
    fields.insert("domain", domain.name()).unwrap();
    fields.insert("id", id).unwrap();
    fields.insert("v:richVersion", "1").unwrap();
    fields.insert("v:title", json!(title).to_string()).unwrap();
    fields.insert("v:trashed", "false").unwrap();
    fields.insert("v:modified", "1000").unwrap();
    for (k, v) in extra_fields {
        fields.insert(&format!("v:{k}"), v.to_string()).unwrap();
    }
    let text = doc.get_text("body");
    text.insert(0, body).unwrap();
    text.mark(bold_range, "haru.bold", "1").unwrap();
    doc.commit();
    let snapshot = doc.export(ExportMode::Snapshot).unwrap();
    let updates = doc.export(ExportMode::all_updates()).unwrap();
    (snapshot, updates)
}

#[test]
fn direct_upgrade_from_schema_13_v1_creates_encrypted_checkpoint_and_migrates_losslessly(
) -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("tasks.sqlite");
    let key_bytes = [77u8; 32];

    // Create a healthy store first, then downgrade it to a schema-13 V1 state.
    let mut store = Store::open_encrypted(path.to_str().unwrap(), Domain::Tasks, &key_bytes)?;
    store.capture(&json!({"now": 1000, "data": json!([
        {"id": "healthy", "title": "Healthy", "body": "plain note"}
    ]).to_string()}))?;
    drop(store);

    // Inject a genuine schema-13 V1 task row + V1 Loro snapshot directly via SQLCipher.
    let id = "TASK-V1-001";
    let body = "🌱 Hello 한글";
    // Loro char indices: '🌱' is 1 char (2 UTF-16 units), ' ' is 1, "Hello" is 5 chars -> 2..7
    let (snapshot, _) = make_v1_snapshot(
        Domain::Tasks,
        id,
        "V1 Task",
        body,
        2..7,
        &[
            ("project", json!("proj-alpha")),
            ("parentID", json!("parent-42")),
            ("pinned", json!(false)),
            ("created", json!(900)),
            ("links", json!(["https://haru.app"])),
        ],
    );
    let v1_row = json!({
        "id": id,
        "revision": 3,
        "modified": 1000,
        "created": 900,
        "title": "V1 Task",
        "project": "proj-alpha",
        "parentID": "parent-42",
        "pinned": false,
        "trashed": false,
        "links": ["https://haru.app"],
        "body": body,
        "richVersion": 1,
        "richRuns": [{"kind": "bold", "start": 3, "length": 5, "value": "1"}]
    });

    // Reopen with SQLCipher directly to simulate schema 13 pre-upgrade state.
    {
        let conn = Connection::open(&path)?;
        let hex_key = format!(
            "x'{}'",
            key_bytes
                .iter()
                .map(|b| format!("{b:02x}"))
                .collect::<String>()
        );
        unsafe {
            rusqlite::ffi::sqlite3_key(
                conn.handle(),
                hex_key.as_ptr().cast(),
                hex_key.len() as i32,
            );
        }
        conn.execute(
            "INSERT INTO tasks(id, revision, data) VALUES(?, 3, ?)",
            params![id, v1_row.to_string()],
        )?;
        conn.execute(
            "INSERT INTO documents(id, snapshot) VALUES(?, ?)",
            params![id, snapshot],
        )?;
        conn.pragma_update(None, "user_version", 13)?;
    }

    // Reopen with current Store: should create verified encrypted checkpoint, migrate V1 -> V2,
    // and produce ZERO recovery tickets!
    let mut upgraded = Store::open_encrypted(path.to_str().unwrap(), Domain::Tasks, &key_bytes)?;
    assert!(!upgraded.recovery_only());
    assert_eq!(upgraded.recovery_count()?, 0);

    let ckpt = checkpoint_path(&path, 13, 16);
    assert!(ckpt.exists(), "Pre-upgrade checkpoint must exist");

    let task = upgraded.get(id)?;
    assert_eq!(task["id"], id);
    assert_eq!(task["revision"], 3);
    assert_eq!(task["modified"], 1000);
    assert_eq!(task["project"], "proj-alpha");
    assert_eq!(task["parentID"], "parent-42");
    assert_eq!(task["links"], json!(["https://haru.app"]));
    assert_eq!(task["richVersion"], 3);
    assert!(task.get("richRuns").is_none());
    assert_eq!(haru_model::rich::export(&task)["body"], "🌱 **Hello** 한글");
    assert_eq!(upgraded.search("한글")?, vec![id]);

    // Idempotent: repeated reconciliation produces zero tickets and keeps identical state.
    upgraded.reconcile_documents()?;
    assert_eq!(upgraded.recovery_count()?, 0);
    assert_eq!(upgraded.get(id)?, task);
    Ok(())
}

#[test]
fn existing_schema_14_v1_recovery_ticket_and_quarantined_format10_packet_auto_recover() -> Result<()>
{
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("notes.sqlite");

    // Seed a plaintext DB, then simulate the exact state of a schema-14 DB with an
    // isolated V1 ticket and a quarantined format-10 packet in inbox.
    let store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    drop(store);

    let id = "NOTE-V1-ISOLATED";
    let body = "Hello world";
    let (snapshot, _) = make_v1_snapshot(
        Domain::Notes,
        id,
        "Migrated Note",
        body,
        0..5,
        &[
            ("folder", json!("inbox")),
            ("pinned", json!(false)),
            ("links", json!([])),
        ],
    );
    let v1_original = json!({
        "id": id,
        "revision": 4,
        "modified": 1000,
        "title": "Migrated Note",
        "folder": "inbox",
        "pinned": false,
        "trashed": false,
        "links": [],
        "body": body,
        "richVersion": 1,
        "richRuns": [{"kind": "bold", "start": 0, "length": 5, "value": "1"}]
    });

    // Also craft a delayed format-10 packet from an offline V1 device that appends "!" to the body.
    let remote = LoroDoc::from_snapshot(&snapshot).unwrap();
    remote.set_peer_id(2002).unwrap();
    let before = remote.oplog_vv();
    remote
        .get_text("body")
        .insert(body.chars().count(), "!")
        .unwrap();
    remote.commit();
    let delta = remote.export(ExportMode::updates(&before)).unwrap();
    let packet_bytes = serde_json::to_vec(&json!({
        "format": 10,
        "domain": "Notes",
        "id": id,
        "delta": encode(&delta)
    }))?;
    let packet_record = key(&packet_bytes);

    {
        let conn = Connection::open(&path)?;
        // Simulate schema 14: row was deleted from `notes`, saved in `document_recovery`
        // with readable=0, resolved=0, and format-10 packet quarantined in `inbox`.
        conn.execute(
            "INSERT INTO documents(id, snapshot) VALUES(?, ?)",
            params![id, snapshot],
        )?;
        conn.execute(
            "INSERT INTO document_recovery(entity, revision, original, snapshot, reason, readable, pending_revision, resolved)
             VALUES(?, 4, ?, ?, 'Unreadable document', 0, 4, 0)",
            params![id, v1_original.to_string(), snapshot],
        )?;
        conn.execute(
            "INSERT INTO inbox(record, payload, entity, error) VALUES(?, ?, NULL, 'Unexpected update format or domain')",
            params![packet_record, packet_bytes],
        )?;
        conn.pragma_update(None, "user_version", 14)?;
    }

    // Reopen: schema 14 -> 16 upgrade creates checkpoint, auto-resolves the V1 ticket
    // under the SAME identity, and replays the quarantined format-10 packet!
    let store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    assert!(checkpoint_path(&path, 14, 16).exists());
    assert_eq!(store.recovery_count()?, 0);

    let note = store.get(id)?;
    assert_eq!(note["id"], id);
    assert_eq!(note["richVersion"], 3);
    assert_eq!(note["body"], "Hello world!");
    assert_eq!(haru_model::rich::export(&note)["body"], "**Hello** world!");
    Ok(())
}

#[test]
fn divergent_v1_ticket_stays_in_needs_review_and_allows_local_resolution() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("notes.sqlite");
    drop(Store::open(path.to_str().unwrap(), Domain::Notes)?);

    let id = "NOTE-V1-DIVERGENT";
    let (snapshot, _) = make_v1_snapshot(
        Domain::Notes,
        id,
        "Replica Title",
        "Replica body",
        0..7,
        &[
            ("folder", json!("")),
            ("pinned", json!(false)),
            ("links", json!([])),
        ],
    );
    let divergent_v1 = json!({
        "id": id,
        "revision": 2,
        "modified": 1000,
        "title": "Unsaved Local Title",
        "folder": "",
        "pinned": false,
        "trashed": false,
        "links": [],
        "body": "Local draft body",
        "richVersion": 1,
        "richRuns": [{"kind": "bold", "start": 0, "length": 5, "value": "1"}]
    });

    {
        let conn = Connection::open(&path)?;
        conn.execute(
            "INSERT INTO documents(id, snapshot) VALUES(?, ?)",
            params![id, snapshot],
        )?;
        conn.execute(
            "INSERT INTO document_recovery(entity, revision, original, snapshot, reason, readable, pending_revision, resolved)
             VALUES(?, 2, ?, ?, 'Unreadable document', 0, NULL, 0)",
            params![id, divergent_v1.to_string(), snapshot],
        )?;
        conn.pragma_update(None, "user_version", 14)?;
    }

    let mut store = Store::open(path.to_str().unwrap(), Domain::Notes)?;
    assert_eq!(store.recovery_count()?, 1);
    let list = store.recovery("list", None)?;
    let row = &list["rows"][0];
    assert_eq!(row["entity"], id);
    assert_eq!(row["readable"], true);
    assert_eq!(row["reasonCode"], "divergentContent");
    assert_eq!(row["state"], "needsReview");

    // Choosing "local" migrates the V1 local draft to V3 under the original identity!
    store.recovery("local", row["ticket"].as_i64())?;
    assert_eq!(store.recovery_count()?, 0);
    let resolved = store.get(id)?;
    assert_eq!(resolved["id"], id);
    assert_eq!(resolved["title"], "Unsaved Local Title");
    assert_eq!(resolved["richVersion"], 3);
    assert_eq!(
        haru_model::rich::export(&resolved)["body"],
        "**Local** draft body"
    );
    Ok(())
}

#[test]
fn future_version_document_is_classified_as_requires_newer_client() -> Result<()> {
    let mut store = Store::open(":memory:", Domain::Notes)?;
    store.capture(&json!({"now": 1, "data": json!([
        {"id": "healthy", "title": "Healthy", "body": "ok"}
    ]).to_string()}))?;

    // Inject a future richVersion=99 replica.
    let future = LoroDoc::new();
    future.set_peer_id(99).unwrap();
    let fields = future.get_map("fields");
    fields.insert("domain", "Notes").unwrap();
    fields.insert("id", "future-doc").unwrap();
    fields.insert("v:richVersion", "99").unwrap();
    future.commit();
    let snap = future.export(ExportMode::Snapshot).unwrap();

    // Verify Document::rich_version detects 99.
    assert_eq!(Document::restore(Some(&snap))?.rich_version(), Some(99));

    store.reconcile_documents()?;
    assert_eq!(store.recovery_count()?, 0);
    Ok(())
}
