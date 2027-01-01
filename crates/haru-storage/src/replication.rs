use crate::Store;
use haru_model::{field, validate, Domain, Result};
use haru_replica::{decode, encode, key, unpack, Document};
use rusqlite::{params, OptionalExtension, Transaction, TransactionBehavior};
use serde_json::{json, Value};

pub(crate) fn migrate(tx: &Transaction, domain: Domain, table: &str, peer: u64) -> Result<()> {
    tx.execute_batch("CREATE TABLE documents(id TEXT PRIMARY KEY,snapshot BLOB NOT NULL);
      CREATE TABLE outbound(record TEXT PRIMARY KEY,entity TEXT NOT NULL,payload BLOB NOT NULL);
      CREATE INDEX outbound_entity ON outbound(entity);
      CREATE TABLE received(record TEXT PRIMARY KEY);
      CREATE TABLE inbox(record TEXT PRIMARY KEY,payload BLOB NOT NULL,entity TEXT,error TEXT);
      CREATE INDEX inbox_entity ON inbox(entity);
      CREATE TABLE transport(singleton INTEGER PRIMARY KEY CHECK(singleton=1),account TEXT,state TEXT,generation INTEGER NOT NULL);
      INSERT INTO transport VALUES(1,NULL,NULL,0);")?;
    let mut stmt = tx.prepare(&format!("SELECT data FROM {table}"))?;
    let rows = stmt
        .query_map([], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(stmt);
    for row in rows {
        let mut value: Value = serde_json::from_str(&row)?;
        // Before schema 2 there is no existing replica or outbound frontier.
        // Seed the first packet directly with the same document as SQLite.
        if value.get("kind").is_none() && value.get("richVersion").is_none() {
            haru_model::rich::upgrade_document(&mut value)?;
            tx.execute(
                &format!("UPDATE {table} SET data=? WHERE id=?"),
                params![value.to_string(), value["id"].as_str()],
            )?;
        }
        let (id, revision) = validate(domain, &value)?;
        local(tx, domain, peer, id, &value)?;
        tx.execute(
            "INSERT OR REPLACE INTO pending VALUES(?,?)",
            params![id, revision],
        )?;
    }
    Ok(())
}

fn restore(tx: &Transaction, id: &str) -> Result<Document> {
    let bytes: Option<Vec<u8>> = tx
        .query_row("SELECT snapshot FROM documents WHERE id=?", [id], |r| {
            r.get(0)
        })
        .optional()?;
    Document::restore(bytes.as_deref())
}
fn checkpoint(tx: &Transaction, id: &str, bytes: &[u8]) -> Result<()> {
    tx.execute(
        "INSERT OR REPLACE INTO documents VALUES(?,?)",
        params![id, bytes],
    )?;
    tx.execute("UPDATE transport SET generation=generation+1", [])?;
    tx.execute(
        "INSERT INTO recent_changes SELECT generation,? FROM transport",
        [id],
    )?;
    tx.execute(
        "DELETE FROM recent_changes WHERE generation <= (SELECT generation-512 FROM transport)",
        [],
    )?;
    Ok(())
}
pub(crate) fn local(
    tx: &Transaction,
    domain: Domain,
    peer: u64,
    id: &str,
    value: &Value,
) -> Result<()> {
    local_change(tx, domain, peer, id, value, None)
}

pub(crate) fn local_change(
    tx: &Transaction,
    domain: Domain,
    peer: u64,
    id: &str,
    value: &Value,
    board_keys: Option<&[String]>,
) -> Result<()> {
    if crate::reconciliation::paused(tx, id)? {
        return Err("Review this document in Library Recovery before editing it.".into());
    }
    let doc = restore(tx, id)?;
    if value.get("kind").is_none()
        && value["revision"].as_i64().unwrap_or(1) > 1
        && !doc.frontier_is_empty()
    {
        if value["richVersion"] == 2 && !doc.is_rich() {
            tx.execute(
                "INSERT OR IGNORE INTO rich_original VALUES(?,?)",
                params![id, value["revision"].as_i64().unwrap() - 1],
            )?;
        } else if value["richVersion"] == 3 && doc.is_v3() {
            let has_origin: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM rich_original WHERE entity=?)",
                [id],
                |r| r.get(0),
            )?;
            if !has_origin {
                tx.execute(
                    "INSERT INTO rich_original VALUES(?,?)",
                    params![id, value["revision"].as_i64().unwrap() - 1],
                )?;
            }
        }
        crate::history::remember(
            tx,
            id,
            value["revision"].as_i64().unwrap() - 1,
            &doc.frontier(),
        )?;
    }
    let change = match board_keys {
        Some(keys) if !doc.frontier_is_empty() => doc.edit_board(value, keys, peer)?,
        _ => doc.edit(domain, value, peer)?,
    };
    checkpoint(tx, id, &change.snapshot)?;
    let record = key(&change.payload);
    tx.execute(
        "INSERT OR IGNORE INTO outbound VALUES(?,?,?)",
        params![record, id, change.payload],
    )?;
    tx.execute("INSERT OR IGNORE INTO received VALUES(?)", [record])?;
    Ok(())
}

// Deltas whose predecessors haven't arrived stay in the durable inbox. Only
// checkpoint a fully integrated history, so restarting cannot lose dependencies.
pub(crate) fn apply_inbound(
    tx: &Transaction,
    domain: Domain,
    table: &str,
    id: &str,
    peer: u64,
) -> Result<bool> {
    let doc = restore(tx, id)?;
    let was_rich = doc.is_rich();
    let was_v3 = doc.is_v3();
    let materialized_v3: bool = tx
        .query_row(
            &format!(
                "SELECT COALESCE(json_extract(data,'$.richVersion')=3,0) FROM {table} WHERE id=?"
            ),
            [id],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(false);
    let previous = doc.frontier();
    let mut stmt = tx.prepare(
        "SELECT record,payload FROM inbox WHERE entity=? AND error IS NULL ORDER BY rowid",
    )?;
    let mut waiting = stmt
        .query_map([id], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, Vec<u8>>(1)?))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut applied = false;
    let mut v3_latched = was_v3 || materialized_v3;
    loop {
        let mut delayed = vec![];
        let mut progress = false;
        for (record, bytes) in waiting {
            let (_, delta, format) = haru_replica::unpack_with_format(domain, &record, &bytes)?;
            if v3_latched && (10..12).contains(&format) {
                tx.execute(
                    "UPDATE inbox SET error=? WHERE record=?",
                    params![
                        "A V3 document cannot accept legacy rich replica writes",
                        record
                    ],
                )?;
                continue;
            }
            if doc.import(&delta)? {
                if format == 12 {
                    if !doc.is_v3() {
                        return Err("V3 packet did not establish a V3 document".into());
                    }
                    v3_latched = true;
                }
                if materialized_v3 && !doc.is_v3() {
                    return Err("A V3 document cannot accept legacy replica writes".into());
                }
                tx.execute("INSERT OR IGNORE INTO received VALUES(?)", [&record])?;
                tx.execute("DELETE FROM inbox WHERE record=?", [record])?;
                progress = true;
                applied = true;
            } else {
                delayed.push((record, bytes));
            }
        }
        if delayed.is_empty() || !progress {
            break;
        }
        waiting = delayed;
    }
    if applied {
        if was_v3 && !doc.is_v3() {
            return Err("A V3 document cannot accept legacy replica writes".into());
        }
        let rev: i64 = tx
            .query_row(
                &format!("SELECT revision FROM {table} WHERE id=?"),
                [id],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or(0);
        let prior_parent: Option<String> = if domain == Domain::Tasks && rev > 0 {
            tx.query_row(
                "SELECT json_extract(data,'$.parentID') FROM tasks WHERE id=?",
                [id],
                |r| r.get(0),
            )?
        } else {
            None
        };
        let mut row = doc.project(domain, id, rev + 1)?;
        let mut promoted = None;
        if row.get("kind").is_none() && row["richVersion"] != 3 {
            haru_model::rich::upgrade_document(&mut row)?;
            promoted = Some(doc.edit(domain, &row, peer)?);
        }
        validate(domain, &row)?;
        if row.get("kind").is_none() {
            if rev > 0 && !was_rich && row["richVersion"] == 2 {
                tx.execute(
                    "INSERT OR IGNORE INTO rich_original VALUES(?,?)",
                    params![id, rev],
                )?;
            }
            crate::history::remember(tx, id, rev, &previous)?;
        }
        tx.execute(&format!("INSERT INTO {table} VALUES(?1,?2,?3) ON CONFLICT(id) DO UPDATE SET revision=?2,data=?3"),params![id,rev+1,row.to_string()])?;
        crate::search::update(tx, &row)?;
        let snapshot = promoted
            .as_ref()
            .map(|change| change.snapshot.as_slice())
            .map_or_else(|| doc.snapshot(), |snapshot| Ok(snapshot.to_vec()))?;
        checkpoint(tx, id, &snapshot)?;
        if let Some(change) = promoted {
            let record = key(&change.payload);
            tx.execute(
                "INSERT OR IGNORE INTO outbound VALUES(?,?,?)",
                params![record, id, change.payload],
            )?;
            tx.execute("INSERT OR IGNORE INTO received VALUES(?)", [record])?;
        }
        if domain == Domain::Tasks && row.get("kind").is_none() {
            reconcile_rollup(tx, id)?;
            if let Some(parent) = prior_parent.filter(|p| row["parentID"] != *p) {
                reconcile_rollup(tx, &parent)?;
            }
        }
    }
    Ok(applied)
}

// A child and its parent's completion travel in independent Loro packets.
// Recompute the visible state from the original document on either arrival.
// Never send a corrective edit for an intermediate, out-of-order snapshot.
fn reconcile_rollup(tx: &Transaction, start: &str) -> Result<()> {
    let mut cursor = Some(start.to_owned());
    let mut seen = std::collections::HashSet::new();
    while let Some(id) = cursor.take() {
        if !seen.insert(id.clone()) {
            break;
        }
        let Some(data) = tx
            .query_row("SELECT data FROM tasks WHERE id=?", [&id], |r| {
                r.get::<_, String>(0)
            })
            .optional()?
        else {
            break;
        };
        let current: Value = serde_json::from_str(&data)?;
        cursor = current["parentID"].as_str().map(str::to_owned);
        if !current["rollupAt"].is_number() || crate::reconciliation::paused(tx, &id)? {
            continue;
        }
        let revision = current["revision"].as_i64().ok_or("Missing revision")?;
        let doc = restore(tx, &id)?;
        let mut projected = doc.project(Domain::Tasks, &id, revision)?;
        if !haru_model::workflow::rolled_up(&projected) {
            continue;
        }
        let unfinished: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM tasks WHERE json_extract(data,'$.parentID')=?
             AND json_extract(data,'$.kind') IS NULL AND json_extract(data,'$.trashed')=0
             AND json_extract(data,'$.completed') IS NULL AND json_extract(data,'$.canceled') IS NULL)",
            [&id], |r| r.get(0))?;
        if unfinished {
            projected["completed"] = Value::Null;
            haru_model::workflow::restore_active_status(&mut projected);
        }
        if current["completed"] == projected["completed"] {
            continue;
        }
        let next = revision.checked_add(1).ok_or("Invalid revision")?;
        projected["revision"] = next.into();
        validate(Domain::Tasks, &projected)?;
        tx.execute(
            "UPDATE tasks SET revision=?,data=? WHERE id=?",
            params![next, projected.to_string(), id],
        )?;
        crate::search::update(tx, &projected)?;
        checkpoint(tx, &id, &doc.snapshot()?)?;
    }
    Ok(())
}

impl Store {
    pub fn sync(&mut self, v: &Value) -> Result<Value> {
        if self.recovery_only {
            return Err("Sync paused during library recovery.".into());
        }
        let action = field(v, "action")?;
        let account = field(v, "account")?;
        if account.is_empty() {
            return Err("Missing iCloud account".into());
        }
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let bound: Option<String> =
            tx.query_row("SELECT account FROM transport", [], |r| r.get(0))?;
        if action == "syncBind" && bound.is_none() {
            tx.execute("UPDATE transport SET account=?", [account])?;
        } else if bound.as_deref() != Some(account) {
            return Err("Sync paused: this library belongs to another account".into());
        }
        let mut changed = None;
        let mut quarantined = None;
        let result = match action {
            "syncBind" => {
                let state: Option<String> =
                    tx.query_row("SELECT state FROM transport", [], |r| r.get(0))?;
                let quarantined: Option<String> = tx
                    .query_row(
                        "SELECT error FROM inbox WHERE error IS NOT NULL ORDER BY rowid LIMIT 1",
                        [],
                        |r| r.get(0),
                    )
                    .optional()?;
                if let Some(reason) = quarantined {
                    json!({"state":state,"quarantined":true,"reason":reason})
                } else {
                    json!({"state":state})
                }
            }
            "syncPending" => {
                let mut stmt =
                    tx.prepare("SELECT record,payload FROM outbound o WHERE NOT EXISTS (SELECT 1 FROM document_recovery r WHERE r.entity=o.entity AND r.resolved<>1) ORDER BY rowid LIMIT 100")?;
                let mut records = vec![];
                let mut size = 0;
                for result in stmt.query_map([], |r| {
                    Ok((r.get::<_, String>(0)?, r.get::<_, Vec<u8>>(1)?))
                })? {
                    let (name, bytes) = result?;
                    size += bytes.len();
                    if size > 4_000_000 && !records.is_empty() {
                        break;
                    }
                    records.push(json!({"name":name,"payload":encode(&bytes)}));
                }
                json!({"records":records})
            }
            "syncAck" => {
                for record in v["names"].as_array().ok_or("Missing acknowledgements")? {
                    let name = record.as_str().ok_or("Invalid record name")?;
                    let entity: Option<String> = tx
                        .query_row("SELECT entity FROM outbound WHERE record=?", [name], |r| {
                            r.get(0)
                        })
                        .optional()?;
                    if let Some(id) = entity {
                        if crate::reconciliation::paused(&tx, &id)? {
                            continue;
                        }
                        tx.execute("DELETE FROM outbound WHERE record=?", [name])?;
                        tx.execute("DELETE FROM pending WHERE id=?1 AND NOT EXISTS(SELECT 1 FROM outbound WHERE entity=?1)",[id])?;
                    }
                }
                json!({})
            }
            "syncState" => {
                tx.execute("UPDATE transport SET state=?", [field(v, "state")?])?;
                json!({})
            }
            "syncImport" => {
                let name = field(v, "name")?;
                let bytes = decode(field(v, "payload")?)?;
                let seen: bool = tx.query_row(
                    "SELECT EXISTS(SELECT 1 FROM received WHERE record=?)",
                    [name],
                    |r| r.get(0),
                )?;
                if !seen {
                    // Stage the original packet first. A failed import must survive the rollback.
                    tx.execute(
                        "INSERT OR REPLACE INTO inbox(record,payload) VALUES(?,?)",
                        params![name, bytes],
                    )?;
                    tx.execute_batch("SAVEPOINT merge_packet")?;
                    let merge = (|| -> Result<()> {
                        if crate::media::receive(&tx, self.domain, name, &bytes)? {
                            changed = Some(format!("file:{name}"));
                            return Ok(());
                        }
                        let (id, _) = unpack(self.domain, name, &bytes)?;
                        tx.execute(
                            "UPDATE inbox SET entity=? WHERE record=?",
                            params![id, name],
                        )?;
                        if !crate::reconciliation::paused(&tx, &id)?
                            && apply_inbound(&tx, self.domain, self.table, &id, self.peer)?
                        {
                            changed = Some(id)
                        }
                        quarantined = tx
                            .query_row(
                                "SELECT error FROM inbox WHERE record=? AND error IS NOT NULL",
                                [name],
                                |r| r.get::<_, String>(0),
                            )
                            .optional()?;
                        Ok(())
                    })();
                    if let Err(error) = merge {
                        tx.execute_batch("ROLLBACK TO merge_packet; RELEASE merge_packet")?;
                        tx.execute(
                            "UPDATE inbox SET error=? WHERE record=?",
                            params![error.to_string(), name],
                        )?;
                        tx.commit()?;
                        return Err(error);
                    }
                    tx.execute_batch("RELEASE merge_packet")?;
                }
                if let Some(reason) = quarantined {
                    json!({"changed":changed.is_some(),"quarantined":true,"reason":reason})
                } else {
                    json!({"changed":changed.is_some()})
                }
            }
            _ => return Err("Unknown sync operation".into()),
        };
        tx.commit()?;
        if let (Some(id), Some(index)) = (changed, v["index"].as_str()) {
            if !id.starts_with("file:") {
                let _ = self.index(index, Some(&self.get(&id)?));
            }
        }
        Ok(result)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use haru_model::editor_v3::{DocumentV3, Node};
    use serde_json::json;

    #[test]
    fn mixed_v3_then_legacy_rich_batch_is_quarantinable_without_partial_commit() -> Result<()> {
        let mut store = Store::open(":memory:", Domain::Notes)?;
        let mut v3row = json!({"id":"mixed","revision":1,"title":"Mixed","folder":"",
            "pinned":false,"trashed":false,"links":[],"body":"v3","richVersion":3,
            "richDocumentV3":serde_json::to_value(DocumentV3::new(vec![Node::paragraph("p3","v3")]))?});
        let v3 = Document::restore(None)?.edit(Domain::Notes, &v3row, 801)?;
        let mut v2row = json!({"id":"mixed","revision":1,"title":"Mixed","folder":"",
            "pinned":false,"trashed":false,"links":[],"body":"v2","richVersion":2,
            "richBlocks":[{"id":"p2","kind":"paragraph","text":"v2","marks":[],"objects":[]}]});
        let v2 = Document::restore(None)?.edit_historical_fixture(Domain::Notes, &v2row, 802)?;
        v3row["revision"] = json!(1);
        v2row["revision"] = json!(1);
        for change in [&v3, &v2] {
            let record = key(&change.payload);
            store.db.execute(
                "INSERT INTO inbox(record,payload,entity,error) VALUES(?,?,?,NULL)",
                params![record, change.payload, "mixed"],
            )?;
        }
        let tx = store
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        assert!(apply_inbound(&tx, Domain::Notes, "notes", "mixed", 803)?);
        tx.commit()?;
        let docs: i64 = store
            .db
            .query_row("SELECT count(*) FROM documents", [], |r| r.get(0))?;
        let rows: i64 = store
            .db
            .query_row("SELECT count(*) FROM notes", [], |r| r.get(0))?;
        let quarantined: i64 = store.db.query_row(
            "SELECT count(*) FROM inbox WHERE entity='mixed' AND error IS NOT NULL",
            [],
            |r| r.get(0),
        )?;
        assert_eq!((docs, rows, quarantined), (1, 1, 1));
        assert_eq!(store.get("mixed")?["richVersion"], 3);
        Ok(())
    }

    #[test]
    fn sync_bind_reports_durable_quarantine_without_consuming_packet() -> Result<()> {
        let mut store = Store::open(":memory:", Domain::Notes)?;
        let payload = b"retained inbound packet";
        store.db.execute(
            "INSERT INTO inbox(record,payload,error) VALUES('u1-retained',?,'legacy rich edit rejected')",
            [payload],
        )?;

        let reply = store.sync(&json!({"action":"syncBind","account":"account-a"}))?;
        assert_eq!(reply["quarantined"], true);
        assert_eq!(reply["reason"], "legacy rich edit rejected");
        let retained: Vec<u8> = store.db.query_row(
            "SELECT payload FROM inbox WHERE record='u1-retained' AND error IS NOT NULL",
            [],
            |r| r.get(0),
        )?;
        assert_eq!(retained, payload);

        let other_account = store.sync(&json!({"action":"syncBind","account":"account-b"}));
        assert!(other_account.is_err());
        Ok(())
    }
}
