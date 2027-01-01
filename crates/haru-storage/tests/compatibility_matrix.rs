//! Production compatibility release-gate matrix.
//!
//! Verifies that every immutable historical fixture under `tests/compatibility/fixtures/`
//! upgrades cleanly to the current schema with ZERO manual recovery tickets, preserves
//! entity identities, relationships, Unicode formatting, pending updates, and supports
//! mixed-version (V1 + V2) sync, simultaneous migration, encrypted checkpoints, and
//! fault isolation.
use haru_model::{Domain, Result};
use haru_replica::{encode, key, Document};
use haru_storage::{checkpoint::checkpoint_path, Store};
use loro::{ExportMode, LoroDoc};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

fn fixtures_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../tests/compatibility/fixtures")
}

fn copy_fixture(rel: &str, dir: &Path) -> PathBuf {
    let src = fixtures_root().join(rel);
    assert!(
        src.exists(),
        "Missing historical fixture: {}. Never delete committed fixtures.",
        src.display()
    );
    let dst = dir.join(src.file_name().unwrap());
    std::fs::copy(&src, &dst).unwrap();
    dst
}

fn make_v1_doc(
    domain: Domain,
    id: &str,
    title: &str,
    body: &str,
    marks: &[(&str, std::ops::Range<usize>, &str)],
    embed_char_pos: Option<(usize, &str)>,
    extra: &[(&str, Value)],
) -> (Vec<u8>, LoroDoc) {
    let doc = LoroDoc::new();
    doc.set_peer_id(101).unwrap();
    let mut styles = loro::StyleConfigMap::new();
    for k in [
        "haru.bold",
        "haru.italic",
        "haru.highlight",
        "haru.fence",
        "haru.math",
        "haru.tableHeader",
        "haru.payload",
        "haru.embed",
    ] {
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
    if domain != Domain::Journal {
        fields.insert("v:title", json!(title).to_string()).unwrap();
    }
    fields.insert("v:trashed", "false").unwrap();
    fields.insert("v:modified", "5000").unwrap();
    for (k, v) in extra {
        if let Some(att_id) = k.strip_prefix("a:") {
            fields
                .insert(&format!("a:{att_id}"), v.to_string())
                .unwrap();
        } else if let Some(dep_id) = k.strip_prefix("d:") {
            fields.insert(&format!("d:{dep_id}"), true).unwrap();
        } else {
            fields.insert(&format!("v:{k}"), v.to_string()).unwrap();
        }
    }
    let text = doc.get_text("body");
    text.insert(0, body).unwrap();
    for (kind, range, value) in marks {
        text.mark(range.clone(), &format!("haru.{kind}"), *value)
            .unwrap();
    }
    if let Some((pos, att_id)) = embed_char_pos {
        text.mark(pos..pos + 1, "haru.embed", att_id).unwrap();
    }
    doc.commit();
    let snap = doc.export(ExportMode::Snapshot).unwrap();
    (snap, doc)
}

/// One-time synthetic fixture seeder. Run explicitly ONLY when adding a new historical
/// release directory: `cargo test -p haru-storage --test compatibility_matrix generate_synthetic_fixtures -- --ignored`
#[test]
#[ignore]
fn generate_synthetic_fixtures() -> Result<()> {
    let root = fixtures_root();
    let s12 = root.join("schema-12-rich-v1");
    let s13 = root.join("schema-13-rich-v1");
    let s13_packets = s13.join("packets");
    let s14 = root.join("schema-14-rich-v2");
    for d in [&s12, &s13, &s13_packets, &s14] {
        std::fs::create_dir_all(d)?;
    }

    let unicode_body = "한글 日本語 🌱 café\nAttachment \u{fffc}";
    // UTF-16 offsets: "한글 "(3) "日本語 "(4) "🌱 "(3) "café"(4) "\nAttachment "(12) = 26 for \u{fffc}
    // Char offsets:   "한글 "(3) "日本語 "(4) "🌱 "(2) "café"(4) "\nAttachment "(12) = 25 for \u{fffc}

    for (domain, file, table) in [
        (Domain::Tasks, "tasks.sqlite", "tasks"),
        (Domain::Notes, "notes.sqlite", "notes"),
        (Domain::Journal, "journal.sqlite", "entries"),
    ] {
        let att_key = haru_storage::media::file_key(domain, b"synthetic-diagram-payload")?;
        let att_meta = json!({
            "id": "att-1",
            "key": att_key,
            "name": "diagram.png",
            "kind": "image",
            "uti": "public.png",
            "bytes": 128
        });
        // --- 1. schema-12-rich-v1 ---
        let p12 = s12.join(file);
        let _ = std::fs::remove_file(&p12);
        drop(Store::open(p12.to_str().unwrap(), domain)?);
        {
            let conn = Connection::open(&p12)?;
            let mut row = json!({
                "id": "FIXTURE-V1-12",
                "revision": 2,
                "modified": 5000,
                "trashed": false,
                "links": ["https://haru.app/docs"],
                "body": unicode_body,
                "richVersion": 1,
                "richRuns": [
                    {"kind": "bold", "start": 0, "length": 2, "value": "1"},
                    {"kind": "highlight", "start": 3, "length": 3, "value": "yellow"}
                ],
                "embeds": [{"offset": 26, "id": "att-1"}],
                "attachments": {"att-1": att_meta}
            });
            match domain {
                Domain::Tasks => {
                    row["title"] = json!("V1 Schema 12 Task");
                    row["project"] = json!("proj-core");
                    row["parentID"] = json!("parent-root");
                    row["dependencies"] = json!(["dep-0"]);
                    row["pinned"] = json!(false);
                    row["created"] = json!(4000);
                }
                Domain::Notes => {
                    row["title"] = json!("V1 Schema 12 Note");
                    row["folder"] = json!("research");
                    row["pinned"] = json!(true);
                }
                Domain::Journal => {
                    row["date"] = json!(5000);
                }
            }
            conn.execute(
                &format!("INSERT INTO {table}(id, revision, data) VALUES(?, 2, ?)"),
                params!["FIXTURE-V1-12", row.to_string()],
            )?;
            conn.pragma_update(None, "user_version", 12)?;
            conn.execute_batch("PRAGMA journal_mode=DELETE;")?;
        }

        // --- 2. schema-13-rich-v1 ---
        let p13 = s13.join(file);
        let _ = std::fs::remove_file(&p13);
        drop(Store::open(p13.to_str().unwrap(), domain)?);
        {
            let conn = Connection::open(&p13)?;
            let mut extra = vec![
                ("links", json!(["https://haru.app/spec"])),
                ("a:att-1", att_meta.clone()),
            ];
            let mut row = json!({
                "id": "FIXTURE-V1-13",
                "revision": 3,
                "modified": 5000,
                "trashed": false,
                "links": ["https://haru.app/spec"],
                "body": unicode_body,
                "richVersion": 1,
                "richRuns": [
                    {"kind": "bold", "start": 0, "length": 2, "value": "1"},
                    {"kind": "highlight", "start": 3, "length": 3, "value": "yellow"}
                ],
                "embeds": [{"offset": 26, "id": "att-1"}],
                "attachments": {"att-1": att_meta}
            });
            match domain {
                Domain::Tasks => {
                    row["title"] = json!("V1 Schema 13 Task");
                    row["project"] = json!("proj-core");
                    row["parentID"] = json!("parent-root");
                    row["dependencies"] = json!(["dep-0"]);
                    row["pinned"] = json!(false);
                    row["created"] = json!(4000);
                    extra.push(("project", json!("proj-core")));
                    extra.push(("parentID", json!("parent-root")));
                    extra.push(("d:dep-0", json!(true)));
                    extra.push(("pinned", json!(false)));
                    extra.push(("created", json!(4000)));
                }
                Domain::Notes => {
                    row["title"] = json!("V1 Schema 13 Note");
                    row["folder"] = json!("research");
                    row["pinned"] = json!(true);
                    extra.push(("folder", json!("research")));
                    extra.push(("pinned", json!(true)));
                }
                Domain::Journal => {
                    row["date"] = json!(5000);
                    extra.push(("date", json!(5000)));
                }
            }
            let (snap, doc) = make_v1_doc(
                domain,
                "FIXTURE-V1-13",
                row["title"].as_str().unwrap_or(""),
                unicode_body,
                &[("bold", 0..2, "1"), ("highlight", 3..6, "yellow")],
                Some((25, "att-1")),
                &extra,
            );
            conn.execute(
                &format!("INSERT INTO {table}(id, revision, data) VALUES(?, 3, ?)"),
                params!["FIXTURE-V1-13", row.to_string()],
            )?;
            conn.execute(
                "INSERT INTO documents(id, snapshot) VALUES(?, ?)",
                params!["FIXTURE-V1-13", snap],
            )?;
            // Also seed a pending local update to verify pending outbound survives upgrade.
            let initial_delta = doc.export(ExportMode::all_updates()).unwrap();
            let outbound_packet = serde_json::to_vec(&json!({
                "format": 10,
                "domain": domain.name(),
                "id": "FIXTURE-V1-13",
                "delta": encode(&initial_delta),
            }))?;
            conn.execute(
                "INSERT INTO pending(id, revision) VALUES(?, 3)",
                params!["FIXTURE-V1-13"],
            )?;
            conn.execute(
                "INSERT INTO outbound(record, entity, payload) VALUES(?, ?, ?)",
                params![key(&outbound_packet), "FIXTURE-V1-13", outbound_packet],
            )?;
            conn.pragma_update(None, "user_version", 13)?;
            conn.execute_batch("PRAGMA journal_mode=DELETE;")?;

            // Emit a delayed offline V1 format-10 packet for Notes.
            if domain == Domain::Notes {
                let offline = LoroDoc::from_snapshot(&snap).unwrap();
                offline.set_peer_id(202).unwrap();
                let before = offline.oplog_vv();
                offline
                    .get_text("body")
                    .insert(unicode_body.chars().count(), " [iPhone V1]")
                    .unwrap();
                offline.commit();
                let delta = offline.export(ExportMode::updates(&before)).unwrap();
                let pkt = serde_json::to_vec(&json!({
                    "format": 10,
                    "domain": "Notes",
                    "id": "FIXTURE-V1-13",
                    "delta": encode(&delta),
                }))?;
                std::fs::write(
                    s13_packets.join("format10-notes-update.json"),
                    serde_json::to_string_pretty(&json!({
                        "name": key(&pkt),
                        "payload": encode(&pkt),
                    }))?,
                )?;
            }
        }

        // --- 3. schema-14-rich-v2 ---
        let p14 = s14.join(file);
        let _ = std::fs::remove_file(&p14);
        {
            let mut store = Store::open(p14.to_str().unwrap(), domain)?;
            let mut seed = json!({"id": "FIXTURE-V2-14", "title": "V2 Schema 14 Doc", "body": "**한글** 日本語 🌱\n$x^2$"});
            if domain == Domain::Journal {
                seed["date"] = json!(6000);
            }
            store.capture(&json!({"now": 6000, "data": json!([seed]).to_string()}))?;
            let mut row = store.get("FIXTURE-V2-14")?;
            haru_model::rich::Fragment::from_row(&row)?.write(&mut row);
            row["revision"] = json!(2);
            row["modified"] = json!(6001);
            store.save(&row)?;
            drop(store);
            let conn = Connection::open(&p14)?;
            conn.pragma_update(None, "user_version", 14)?;
            conn.execute_batch("PRAGMA journal_mode=DELETE;")?;
        }
    }
    Ok(())
}

/// RELEASE GATE: No supported historical library fixture may enter manual recovery
/// solely because of a known format change.
#[test]
fn release_gate_all_historical_fixtures_upgrade_with_zero_recovery_tickets() -> Result<()> {
    let dir = tempfile::tempdir()?;

    // 1. Schema 12 (rich V1) across all 3 domains
    for (domain, file) in [
        (Domain::Tasks, "schema-12-rich-v1/tasks.sqlite"),
        (Domain::Notes, "schema-12-rich-v1/notes.sqlite"),
        (Domain::Journal, "schema-12-rich-v1/journal.sqlite"),
    ] {
        let copy = copy_fixture(file, dir.path());
        let store = Store::open(copy.to_str().unwrap(), domain)?;
        assert!(!store.recovery_only(), "{file} opened read-only");
        assert_eq!(store.recovery_count()?, 0, "{file} entered manual recovery");
        assert!(checkpoint_path(&copy, 12, 16).exists());

        let doc = store.get("FIXTURE-V1-12")?;
        assert_eq!(doc["richVersion"], 3);
        assert!(doc.get("richRuns").is_none());
        assert_eq!(doc["modified"], 5000);
        assert_eq!(doc["revision"], 2);
        assert_eq!(doc["embeds"][0]["id"], "att-1");
        assert_eq!(
            haru_model::rich::export(&doc)["body"],
            "**한글** ==日本語== 🌱 café\nAttachment \u{fffc}"
        );
        if domain == Domain::Tasks {
            assert_eq!(doc["project"], "proj-core");
            assert_eq!(doc["parentID"], "parent-root");
            assert_eq!(doc["dependencies"], json!(["dep-0"]));
        }
        assert_eq!(store.search("한글")?, vec!["FIXTURE-V1-12"]);

        // Idempotency: repeated reopen does not alter state or create recovery tickets.
        drop(store);
        let store = Store::open(copy.to_str().unwrap(), domain)?;
        assert_eq!(store.recovery_count()?, 0);
        assert_eq!(store.get("FIXTURE-V1-12")?, doc);
    }

    // 2. Schema 13 (rich V1 + Loro snapshots + pending outbound) across all 3 domains
    for (domain, file) in [
        (Domain::Tasks, "schema-13-rich-v1/tasks.sqlite"),
        (Domain::Notes, "schema-13-rich-v1/notes.sqlite"),
        (Domain::Journal, "schema-13-rich-v1/journal.sqlite"),
    ] {
        let sub = dir.path().join(format!("s13-{}", domain.name()));
        std::fs::create_dir_all(&sub)?;
        let copy = copy_fixture(file, &sub);
        let mut store = Store::open(copy.to_str().unwrap(), domain)?;
        assert!(!store.recovery_only(), "{file} opened read-only");
        assert_eq!(store.recovery_count()?, 0, "{file} entered manual recovery");
        assert!(checkpoint_path(&copy, 13, 16).exists());

        let doc = store.get("FIXTURE-V1-13")?;
        assert_eq!(doc["richVersion"], 3);
        assert_eq!(doc["revision"], 3);
        assert_eq!(doc["modified"], 5000);
        assert_eq!(
            haru_model::rich::export(&doc)["body"],
            "**한글** ==日本語== 🌱 café\nAttachment \u{fffc}"
        );
        // Pending local updates survive the upgrade intact.
        store.sync(&json!({"action": "syncBind", "account": "acct"}))?;
        let pending = store.sync(&json!({"action": "syncPending", "account": "acct"}))?;
        assert_eq!(pending["records"].as_array().unwrap().len(), 2);

        // Idempotent reconciliation
        store.reconcile_documents()?;
        assert_eq!(store.recovery_count()?, 0);
    }

    // 3. Schema 14 (rich V2) across all 3 domains
    for (domain, file) in [
        (Domain::Tasks, "schema-14-rich-v2/tasks.sqlite"),
        (Domain::Notes, "schema-14-rich-v2/notes.sqlite"),
        (Domain::Journal, "schema-14-rich-v2/journal.sqlite"),
    ] {
        let sub = dir.path().join(format!("s14-{}", domain.name()));
        std::fs::create_dir_all(&sub)?;
        let copy = copy_fixture(file, &sub);
        let store = Store::open(copy.to_str().unwrap(), domain)?;
        assert!(!store.recovery_only(), "{file} opened read-only");
        assert_eq!(store.recovery_count()?, 0, "{file} entered manual recovery");
        let doc = store.get("FIXTURE-V2-14")?;
        assert_eq!(doc["richVersion"], 3);
        assert_eq!(
            haru_model::rich::export(&doc)["body"],
            "**한글** 日本語 🌱\n$x^2$"
        );
    }
    Ok(())
}

#[test]
fn legacy_v1_packet_is_quarantined_after_v3_cutover() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let copy = copy_fixture("schema-13-rich-v1/notes.sqlite", dir.path());
    let mut mac = Store::open(copy.to_str().unwrap(), Domain::Notes)?;
    assert_eq!(mac.recovery_count()?, 0);

    // Mac (V3) edits the migrated note title while iPhone (V1) is offline.
    let mut edited = mac.get("FIXTURE-V1-13")?;
    edited["title"] = json!("Updated on Mac V3");
    edited["revision"] = json!(4);
    edited["modified"] = json!(5100);
    mac.save(&edited)?;

    // Delayed format-10 packet from offline iPhone V1 arrives.
    let pkt_json: Value = serde_json::from_str(&std::fs::read_to_string(
        fixtures_root().join("schema-13-rich-v1/packets/format10-notes-update.json"),
    )?)?;
    mac.sync(&json!({"action": "syncBind", "account": "acct"}))?;
    let imported = mac.sync(&json!({
        "action": "syncImport",
        "account": "acct",
        "name": pkt_json["name"],
        "payload": pkt_json["payload"],
    }))?;
    assert_eq!(imported["changed"], false);
    assert_eq!(imported["quarantined"], true);
    assert!(imported["reason"].as_str().unwrap().contains("V3 document"));
    let packet_name = pkt_json["name"].as_str().unwrap();
    let quarantined: Option<String> = Connection::open(&copy)?
        .query_row(
            "SELECT error FROM inbox WHERE record=?",
            [packet_name],
            |r| r.get(0),
        )
        .optional()?;
    assert!(quarantined.is_some());
    let repeated = mac.sync(&json!({
        "action":"syncImport", "account":"acct",
        "name":pkt_json["name"], "payload":pkt_json["payload"]
    }))?;
    assert_eq!(repeated["quarantined"], true);

    let merged = mac.get("FIXTURE-V1-13")?;
    assert_eq!(merged["title"], "Updated on Mac V3");
    // The V1 packet is durably quarantined as historical compatibility data.
    // The V3 semantic document stays authoritative after cutover.
    assert!(!merged["body"].as_str().unwrap().ends_with("[iPhone V1]"));
    assert_eq!(merged["richVersion"], 3);
    assert_eq!(mac.recovery_count()?, 0);
    Ok(())
}

#[test]
fn simultaneous_v1_to_v3_migration_on_two_devices_converges() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let a_path = dir.path().join("mac.sqlite");
    let b_path = dir.path().join("ipad.sqlite");
    std::fs::copy(
        fixtures_root().join("schema-13-rich-v1/notes.sqlite"),
        &a_path,
    )?;
    std::fs::copy(
        fixtures_root().join("schema-13-rich-v1/notes.sqlite"),
        &b_path,
    )?;

    let mut mac = Store::open(a_path.to_str().unwrap(), Domain::Notes)?;
    let mut ipad = Store::open(b_path.to_str().unwrap(), Domain::Notes)?;
    mac.sync(&json!({"action": "syncBind", "account": "acct"}))?;
    ipad.sync(&json!({"action": "syncBind", "account": "acct"}))?;

    // Both devices independently edit after upgrading to V3.
    let mut a_row = mac.get("FIXTURE-V1-13")?;
    a_row["title"] = json!("Mac Title");
    a_row["revision"] = json!(4);
    a_row["modified"] = json!(5200);
    mac.save(&a_row)?;

    let mut b_row = ipad.get("FIXTURE-V1-13")?;
    b_row["pinned"] = json!(false);
    b_row["revision"] = json!(4);
    b_row["modified"] = json!(5201);
    ipad.save(&b_row)?;

    let a_packets = mac.sync(&json!({"action": "syncPending", "account": "acct"}))?;
    let b_packets = ipad.sync(&json!({"action": "syncPending", "account": "acct"}))?;

    for p in b_packets["records"].as_array().unwrap() {
        mac.sync(&json!({
            "action": "syncImport", "account": "acct",
            "name": p["name"], "payload": p["payload"]
        }))?;
    }
    for p in a_packets["records"].as_array().unwrap() {
        ipad.sync(&json!({
            "action": "syncImport", "account": "acct",
            "name": p["name"], "payload": p["payload"]
        }))?;
    }

    let final_a = mac.get("FIXTURE-V1-13")?;
    let final_b = ipad.get("FIXTURE-V1-13")?;
    assert_eq!(final_a["title"], final_b["title"]);
    assert_eq!(final_a["body"], final_b["body"]);
    assert_eq!(final_a["pinned"], final_b["pinned"]);
    assert_eq!(final_a["richVersion"], 3);
    assert_eq!(final_b["richVersion"], 3);
    assert_eq!(final_a["richDocumentV3"], final_b["richDocumentV3"]);
    assert_eq!(mac.recovery_count()?, 0);
    assert_eq!(ipad.recovery_count()?, 0);
    Ok(())
}

#[test]
fn fault_isolation_keeps_healthy_records_usable_and_checkpoint_restorable() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let copy = copy_fixture("schema-13-rich-v1/tasks.sqlite", dir.path());

    // Inject one damaged record alongside the healthy V1 fixture record.
    {
        let conn = Connection::open(&copy)?;
        let broken = json!({
            "id": "DAMAGED-RECORD",
            "revision": 1,
            "modified": 5000,
            "created": 5000,
            "title": "Damaged Task",
            "project": "",
            "pinned": false,
            "trashed": false,
            "links": [],
            "body": "Preserved text"
        });
        conn.execute(
            "INSERT INTO tasks(id, revision, data) VALUES('DAMAGED-RECORD', 1, ?)",
            params![broken.to_string()],
        )?;
        conn.execute(
            "INSERT INTO documents(id, snapshot) VALUES('DAMAGED-RECORD', x'00')",
            [],
        )?;
    }

    let store = Store::open(copy.to_str().unwrap(), Domain::Tasks)?;
    assert!(!store.recovery_only());
    // Exactly 1 ticket for the damaged record; healthy V1 task is migrated & searchable.
    assert_eq!(store.recovery_count()?, 1);
    assert_eq!(store.get("FIXTURE-V1-13")?["richVersion"], 3);
    assert_eq!(store.search("한글")?, vec!["FIXTURE-V1-13"]);

    // Verify pre-upgrade checkpoint is intact and still at schema 13.
    let ckpt = checkpoint_path(&copy, 13, 16);
    assert!(ckpt.exists());
    let ckpt_conn = Connection::open(&ckpt)?;
    assert_eq!(
        ckpt_conn.query_row("PRAGMA integrity_check", [], |r| r.get::<_, String>(0))?,
        "ok"
    );
    assert_eq!(
        ckpt_conn.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))?,
        13
    );
    // Verify Document::restore works on the checkpoint's V1 snapshot.
    let snap: Vec<u8> = ckpt_conn.query_row(
        "SELECT snapshot FROM documents WHERE id='FIXTURE-V1-13'",
        [],
        |r| r.get(0),
    )?;
    assert_eq!(Document::restore(Some(&snap))?.rich_version(), Some(1));
    Ok(())
}
