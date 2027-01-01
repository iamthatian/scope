//! Verify upgraded materialized documents against the committed Loro heads.
//! The automatic scan never edits a snapshot or sends a repair. Only a
//! user's explicit choice can create a new revision or independent copy.
use crate::{search, Store};
use haru_model::{attachments, rich, Domain, Result};
use haru_replica::Document;
use rusqlite::{params, OptionalExtension, Transaction, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum RecoveryReason {
    UnsupportedLegacyFormat,
    RequiresNewerClient,
    StaleProjection,
    MissingDependencies,
    MissingAttachment,
    DivergentContent,
    InvalidReplica,
    InvalidLocalRecord,
    StorageCorruption,
}

impl RecoveryReason {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::UnsupportedLegacyFormat => "unsupportedLegacyFormat",
            Self::RequiresNewerClient => "requiresNewerClient",
            Self::StaleProjection => "staleProjection",
            Self::MissingDependencies => "missingDependencies",
            Self::MissingAttachment => "missingAttachment",
            Self::DivergentContent => "divergentContent",
            Self::InvalidReplica => "invalidReplica",
            Self::InvalidLocalRecord => "invalidLocalRecord",
            Self::StorageCorruption => "storageCorruption",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum RecoveryState {
    Pending,
    Repairing,
    AwaitingDependency,
    AwaitingUpgrade,
    NeedsReview,
    Resolved,
    Archived,
}

impl RecoveryState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Repairing => "repairing",
            Self::AwaitingDependency => "awaitingDependency",
            Self::AwaitingUpgrade => "awaitingUpgrade",
            Self::NeedsReview => "needsReview",
            Self::Resolved => "resolved",
            Self::Archived => "archived",
        }
    }
}

impl Store {
    /// Run versioned compatibility migrations, verification, index rebuild, and
    /// quarantined packet reprocessing independently of a schema change.
    pub fn reconcile_documents(&mut self) -> Result<usize> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        crate::migrations::migrate_v1_rows(&tx, self.domain, self.table)?;
        let count = rebuild(&tx, self.domain, self.table, self.editor_v3_enabled)?;
        crate::migrations::reprocess_quarantined_packets(
            &tx,
            self.domain,
            self.table,
            self.editor_v3_enabled,
        )?;
        tx.commit()?;
        self.ranked.get_mut().take();
        Ok(count)
    }
}

// Compare document fields only. The local task rollup, for example, can
// legitimately differ from the replicated lifecycle at this frontier.
fn compare(row: &Value, head: &Value) -> std::result::Result<(), &'static str> {
    for key in ["title", "body", "richVersion"] {
        if row[key] != head[key] {
            return Err(key);
        }
    }
    for side in [row, head] {
        attachments::validate(side).map_err(|_| "invalid attachment")?;
    }
    if attachments::embeds(row) != attachments::embeds(head) {
        return Err("embed positions or references");
    }
    if row["richVersion"] == 3 {
        return if row["richDocumentV3"] == head["richDocumentV3"] {
            Ok(())
        } else {
            Err("semantic document")
        };
    }
    // Loro omits empty maps. Missing and empty collections are equivalent.
    for key in ["attachments", "board"] {
        if row[key] != head[key] {
            let empty = |v: &Value| v.is_null() || v.as_object().is_some_and(|m| m.is_empty());
            if !empty(&row[key]) || !empty(&head[key]) {
                return Err(key);
            }
        }
    }
    // Loro coalesces adjacent equivalent marks. Compare canonical ranges
    // separately from block structure, including IDs on empty trailing blocks.
    let marks = rich::runs(row).map_err(|_| "invalid stored document")?;
    if marks != rich::runs(head).map_err(|_| "invalid replica document")? {
        return Err("formatting or object content");
    }
    if let (Some(left), Some(right)) = (row["richBlocks"].as_array(), head["richBlocks"].as_array())
    {
        if left.len() != right.len()
            || left.iter().zip(right).any(|(a, b)| {
                ["id", "kind", "text", "objects"]
                    .iter()
                    .any(|key| a[*key] != b[*key])
            })
        {
            return Err("block or object identity");
        }
    }
    Ok(())
}

pub(super) fn prepare(tx: &Transaction) -> Result<()> {
    tx.execute_batch("CREATE TABLE IF NOT EXISTS document_recovery(
        ticket INTEGER PRIMARY KEY, entity TEXT NOT NULL, revision INTEGER NOT NULL,
        original TEXT, snapshot BLOB, reason TEXT NOT NULL, readable INTEGER NOT NULL,
        pending_revision INTEGER, resolved INTEGER NOT NULL DEFAULT 0,
        reason_code TEXT, state TEXT);
        CREATE UNIQUE INDEX IF NOT EXISTS recovery_active ON document_recovery(entity) WHERE resolved<>1;")?;
    let mut cols = tx.prepare("PRAGMA table_info(document_recovery)")?;
    let existing: Vec<String> = cols
        .query_map([], |r| r.get(1))?
        .collect::<rusqlite::Result<_>>()?;
    drop(cols);
    if !existing.iter().any(|c| c == "reason_code") {
        tx.execute(
            "ALTER TABLE document_recovery ADD COLUMN reason_code TEXT",
            [],
        )?;
    }
    if !existing.iter().any(|c| c == "state") {
        tx.execute("ALTER TABLE document_recovery ADD COLUMN state TEXT", [])?;
    }
    Ok(())
}

pub(super) fn paused(tx: &Transaction, id: &str) -> Result<bool> {
    Ok(tx
        .prepare_cached(
            "SELECT EXISTS(SELECT 1 FROM document_recovery WHERE entity=? AND resolved<>1)",
        )?
        .query_row([id], |r| r.get(0))?)
}

fn project(
    domain: Domain,
    id: &str,
    rev: i64,
    snapshot: Option<&[u8]>,
    allow_v3: bool,
) -> std::result::Result<Value, (RecoveryReason, &'static str)> {
    let bytes = snapshot.ok_or((RecoveryReason::InvalidReplica, "Missing history"))?;
    let doc = Document::restore(Some(bytes))
        .map_err(|_| (RecoveryReason::InvalidReplica, "Unreadable history"))?;
    if doc.rich_version().is_some_and(|v| v > 2) && !allow_v3 {
        return Err((
            RecoveryReason::RequiresNewerClient,
            "Requires newer version of Haru",
        ));
    }
    let head = doc
        .project_with_v3(domain, id, rev, allow_v3)
        .map_err(|_| (RecoveryReason::InvalidReplica, "Unreadable document"))?;
    haru_model::validate(domain, &head)
        .map_err(|_| (RecoveryReason::InvalidReplica, "Invalid history projection"))?;
    Ok(head)
}

fn normalize_original(domain: Domain, original: &str) -> Option<Value> {
    let parsed: Value = serde_json::from_str(original).ok()?;
    let candidate = if rich::compat::is_v1(&parsed) {
        rich::compat::migrate_v1(&parsed).ok()?
    } else {
        parsed
    };
    haru_model::validate(domain, &candidate).ok()?;
    Some(candidate)
}

fn invalidate(tx: &Transaction) -> Result<()> {
    // Leave a gap so incremental consumers replace their entire catalog.
    tx.execute("UPDATE transport SET generation=generation+1", [])?;
    Ok(())
}

// Re-check isolated snapshots on explicit retry or a subsequent format
// upgrade. Auto-resolve tickets when the preserved local record (including
// migrated V1 content) is semantically equivalent to the verified replica head.
fn retry_isolated(tx: &Transaction, domain: Domain, table: &str, allow_v3: bool) -> Result<bool> {
    let mut query = tx.prepare(
        "SELECT r.ticket,r.entity,r.revision,r.pending_revision,r.original,r.readable,d.snapshot
        FROM document_recovery r JOIN documents d ON d.id=r.entity
        WHERE r.resolved=0 AND r.original IS NOT NULL",
    )?;
    let candidates: Vec<(i64, String, i64, Option<i64>, String, bool, Vec<u8>)> = query
        .query_map([], |r| {
            Ok((
                r.get(0)?,
                r.get(1)?,
                r.get(2)?,
                r.get(3)?,
                r.get(4)?,
                r.get(5)?,
                r.get(6)?,
            ))
        })?
        .collect::<rusqlite::Result<_>>()?;
    drop(query);

    let mut changed = false;
    for (ticket, id, rev, pending_rev, original, was_readable, snapshot) in candidates {
        let Ok(head) = project(domain, &id, rev, Some(&snapshot), allow_v3) else {
            continue;
        };
        let normalized = normalize_original(domain, &original);
        let semantically_equivalent = normalized.as_ref().is_some_and(|local| {
            local["id"] == id && local["revision"] == rev && compare(local, &head).is_ok()
        });

        if semantically_equivalent {
            if !was_readable {
                tx.execute(
                    &format!("INSERT OR REPLACE INTO {table}(id,revision,data) VALUES(?,?,?)"),
                    params![id, rev, head.to_string()],
                )?;
                if let Some(pending) = pending_rev {
                    tx.execute(
                        "INSERT OR REPLACE INTO pending VALUES(?,?)",
                        params![id, pending],
                    )?;
                }
            }
            tx.execute(
                "UPDATE document_recovery SET readable=1, resolved=1, state=? WHERE ticket=?",
                params![RecoveryState::Resolved.as_str(), ticket],
            )?;
            let _ = crate::replication::apply_with_v3(tx, domain, table, &id, allow_v3);
            changed = true;
        } else if !was_readable {
            tx.execute(
                &format!("INSERT OR REPLACE INTO {table}(id,revision,data) VALUES(?,?,?)"),
                params![id, rev, head.to_string()],
            )?;
            if let Some(pending) = pending_rev {
                tx.execute(
                    "INSERT OR REPLACE INTO pending VALUES(?,?)",
                    params![id, pending],
                )?;
            }
            tx.execute(
                "UPDATE document_recovery SET readable=1, reason_code=?, state=? WHERE ticket=?",
                params![
                    RecoveryReason::DivergentContent.as_str(),
                    RecoveryState::NeedsReview.as_str(),
                    ticket
                ],
            )?;
            changed = true;
        }
    }
    Ok(changed)
}

pub(super) fn rebuild(
    tx: &Transaction,
    domain: Domain,
    table: &str,
    allow_v3: bool,
) -> Result<usize> {
    // Enumerate IDs first. Repairing a row while scanning its table can
    // otherwise skip a neighbor or encounter the same row twice.
    let ids = tx
        .prepare(&format!(
            "SELECT id FROM {table} UNION SELECT id FROM documents"
        ))?
        .query_map([], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut read = tx.prepare(&format!("SELECT revision,data FROM {table} WHERE id=?"))?;
    let mut changed = retry_isolated(tx, domain, table, allow_v3)?;
    let mut count = 0;
    for id in ids {
        if paused(tx, &id)? {
            continue;
        }
        let stored = read
            .query_row([&id], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))
            .optional()?;
        let snapshot = tx
            .query_row("SELECT snapshot FROM documents WHERE id=?", [&id], |r| {
                r.get::<_, Vec<u8>>(0)
            })
            .optional()?;
        let rev = stored.as_ref().map_or(1, |s| s.0);
        let row = stored
            .as_ref()
            .and_then(|s| serde_json::from_str::<Value>(&s.1).ok());
        let head = project(domain, &id, rev, snapshot.as_deref(), allow_v3);
        let (reason_code, state, reason) = match (&row, &head) {
            (_, Err((code, reason))) => (
                *code,
                if *code == RecoveryReason::RequiresNewerClient {
                    RecoveryState::AwaitingUpgrade
                } else {
                    RecoveryState::NeedsReview
                },
                *reason,
            ),
            (None, _) => (
                RecoveryReason::InvalidLocalRecord,
                RecoveryState::NeedsReview,
                "Missing or unreadable local document",
            ),
            (Some(r), _) if r["id"] != id || r["revision"] != rev => (
                RecoveryReason::InvalidLocalRecord,
                RecoveryState::NeedsReview,
                "Identity or revision mismatch",
            ),
            (Some(r), Ok(_)) if haru_model::validate(domain, r).is_err() => (
                RecoveryReason::InvalidLocalRecord,
                RecoveryState::NeedsReview,
                "Invalid local document",
            ),
            (Some(r), Ok(h)) => match compare(r, h) {
                Ok(()) => {
                    count += 1;
                    continue;
                }
                Err(reason) => (
                    RecoveryReason::DivergentContent,
                    RecoveryState::NeedsReview,
                    reason,
                ),
            },
        };
        // A snapshot with no row has no reliable local revision. Don't
        // resurrect it automatically (it may have been deliberately purged).
        let readable = stored.is_some() && head.is_ok();
        tx.execute("INSERT INTO document_recovery(entity,revision,original,snapshot,reason,readable,pending_revision,reason_code,state)
            VALUES(?1,?2,?3,?4,?5,?6,(SELECT revision FROM pending WHERE id=?1),?7,?8)",
            params![id,rev,stored.as_ref().map(|s| &s.1),snapshot,reason,readable,reason_code.as_str(),state.as_str()])?;
        if readable {
            let mut recovered = head.map_err(|(_, e)| e)?;
            if let Some(local) = &row {
                // Keep the visible task rollup if it was computed locally.
                if domain == Domain::Tasks
                    && haru_model::workflow::rolled_up(&recovered)
                    && local["rollupAt"] == recovered["rollupAt"]
                    && local["completed"].is_null()
                {
                    recovered["completed"] = Value::Null;
                    haru_model::workflow::restore_active_status(&mut recovered);
                }
            }
            tx.execute(
                &format!("UPDATE {table} SET data=? WHERE id=?"),
                params![recovered.to_string(), id],
            )?;
        } else {
            tx.execute("DELETE FROM pending WHERE id=?", [&id])?;
            tx.execute(&format!("DELETE FROM {table} WHERE id=?"), [&id])?;
        }
        changed = true;
    }
    if changed {
        invalidate(tx)?;
    }
    // Recreate derived tables even when a stale or missing FTS table caused
    // the problem. All source rows, recovery copies and indexes commit together.
    tx.execute_batch("DROP TABLE IF EXISTS search_text; DROP TABLE IF EXISTS search_ids;")?;
    search::build(tx, table)?;
    search::migrate(tx)?;
    Ok(count)
}

impl Store {
    pub fn recovery_ids(&self) -> Result<Vec<String>> {
        if self.recovery_only {
            return Ok(Vec::new());
        }
        let mut q = self
            .db
            .prepare("SELECT entity FROM document_recovery WHERE resolved=0")?;
        let ids = q
            .query_map([], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(ids)
    }

    pub fn recovery_count(&self) -> Result<i64> {
        if self.recovery_only {
            return Ok(0);
        }
        Ok(self.db.query_row(
            "SELECT count(*) FROM document_recovery WHERE resolved=0",
            [],
            |r| r.get(0),
        )?)
    }

    pub fn recovery(&mut self, command: &str, ticket: Option<i64>) -> Result<Value> {
        if command == "retry" {
            if self.recovery_only {
                self.retry_upgrade()?;
            } else {
                self.reconcile_documents()?;
            }
        }
        if self.recovery_only {
            return Err("This library is read-only. Retry the upgrade first.".into());
        }
        if command == "copy" {
            self.copy_isolated(ticket.ok_or("Choose a document")?)?;
        } else if matches!(command, "history" | "local") {
            self.resolve_document(ticket.ok_or("Choose a document")?, command == "local")?;
        } else if !matches!(command, "list" | "retry") {
            return Err("Unknown recovery option".into());
        }
        let mut q = self.db.prepare(&format!("SELECT d.ticket,d.entity,d.revision,d.reason,d.original,d.readable,r.data,d.reason_code,d.state
            FROM document_recovery d LEFT JOIN {} r ON r.id=d.entity WHERE d.resolved=0 ORDER BY d.ticket",self.table))?;
        let rows = q
            .query_map([], |r| {
                let original = r.get::<_, Option<String>>(4)?;
                let current = r.get::<_, Option<String>>(6)?;
                let readable = r.get::<_, bool>(5)?;
                let reason = r.get::<_, String>(3)?;
                let reason_code = r.get::<_, Option<String>>(7)?.unwrap_or_else(|| {
                    if readable {
                        RecoveryReason::DivergentContent.as_str().to_owned()
                    } else {
                        RecoveryReason::InvalidReplica.as_str().to_owned()
                    }
                });
                let state = r
                    .get::<_, Option<String>>(8)?
                    .unwrap_or_else(|| RecoveryState::NeedsReview.as_str().to_owned());
                Ok(json!({
                    "ticket": r.get::<_, i64>(0)?,
                    "entity": r.get::<_, String>(1)?,
                    "revision": r.get::<_, i64>(2)?,
                    "reason": reason,
                    "reasonCode": reason_code,
                    "state": state,
                    "original": original,
                    "current": current,
                    "readable": readable,
                    "hasLocalVersion": original.is_some(),
                    "hasHistoryVersion": current.is_some() && readable,
                }))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(json!({"rows":rows}))
    }

    // A damaged replica cannot safely participate in a merge. Only an
    // explicit user choice creates a new independent identity for its content.
    fn copy_isolated(&mut self, ticket: i64) -> Result<()> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let original:String = tx.query_row(
            "SELECT original FROM document_recovery WHERE ticket=? AND resolved=0 AND readable=0 AND original IS NOT NULL",
            [ticket],|r|r.get(0)).optional()?.ok_or("No isolated document to copy.")?;
        let parsed: Value = serde_json::from_str(&original)?;
        let source = if rich::compat::is_v1(&parsed) {
            rich::compat::migrate_v1(&parsed)?
        } else {
            parsed
        };
        if source.get("kind").is_some() || source["purged"] == true {
            return Err("Export this record for manual recovery.".into());
        }
        let id = uuid::Uuid::new_v4().to_string().to_uppercase();
        let now: i64 = tx.query_row("SELECT unixepoch()", [], |r| r.get(0))?;
        let now = now - haru_calendar::APPLE_EPOCH;
        let mut copy = json!({"id":id,"revision":1,"modified":now,"trashed":false,"links":[]});
        match self.domain {
            Domain::Journal => {
                copy["date"] = source["date"].clone();
                if let Some(title) = source.get("title") {
                    copy["title"] = title.clone();
                }
            }
            Domain::Tasks | Domain::Notes => {
                copy["title"] = source["title"].clone();
                copy["pinned"] = json!(false);
                if self.domain == Domain::Tasks {
                    copy["project"] = json!("");
                    copy["created"] = json!(now);
                } else {
                    copy["folder"] = json!("");
                }
            }
        }
        for key in [
            "body",
            "richVersion",
            "richBlocks",
            "attachments",
            "embeds",
            "board",
        ] {
            if let Some(value) = source.get(key) {
                copy[key] = value.clone();
            }
        }
        haru_model::validate(self.domain, &copy)?;
        tx.execute(
            &format!("INSERT INTO {} VALUES(?,1,?)", self.table),
            params![id, copy.to_string()],
        )?;
        crate::replication::local(&tx, self.domain, self.peer, &id, &copy)?;
        tx.execute("INSERT INTO pending VALUES(?,1)", [&id])?;
        search::update(&tx, &copy)?;
        // resolved=2 means copied out. Retain the original and its held
        // packets, and never upload or apply them to the new identity.
        tx.execute(
            "UPDATE document_recovery SET resolved=2 WHERE ticket=?",
            [ticket],
        )?;
        invalidate(&tx)?;
        tx.commit()?;
        Ok(())
    }

    fn resolve_document(&mut self, ticket: i64, local: bool) -> Result<()> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let (id,rev,data):(String,i64,Option<String>) = tx.query_row(
            "SELECT entity,revision,original FROM document_recovery WHERE ticket=? AND resolved=0 AND readable=1",
            [ticket],|r| Ok((r.get(0)?,r.get(1)?,r.get(2)?))).optional()?.ok_or("This document is not ready for review.")?;
        let current: String = tx.query_row(
            &format!("SELECT data FROM {} WHERE id=? AND revision=?", self.table),
            params![id, rev],
            |r| r.get(0),
        )?;
        let mut row: Value = serde_json::from_str(&current)?;
        let snapshot: Vec<u8> =
            tx.query_row("SELECT snapshot FROM documents WHERE id=?", [&id], |r| {
                r.get(0)
            })?;
        let head = project(
            self.domain,
            &id,
            rev,
            Some(&snapshot),
            self.editor_v3_enabled,
        )
        .map_err(|(_, e)| e)?;
        compare(&row, &head)?;
        tx.execute(
            "UPDATE document_recovery SET resolved=1, state=? WHERE ticket=?",
            params![RecoveryState::Resolved.as_str(), ticket],
        )?;
        if local {
            let parsed: Value =
                serde_json::from_str(data.as_deref().ok_or("Missing original document")?)?;
            let original = if rich::compat::is_v1(&parsed) {
                rich::compat::migrate_v1(&parsed)?
            } else {
                parsed
            };
            if original["id"] != id || original["revision"] != rev {
                return Err("The original document has a different identity or revision.".into());
            }
            for key in [
                "title",
                "body",
                "richVersion",
                "richBlocks",
                "richDocumentV3",
                "embeds",
                "attachments",
                "board",
            ] {
                if let Some(value) = original.get(key) {
                    row[key] = value.clone();
                } else {
                    row.as_object_mut().unwrap().remove(key);
                }
            }
            let next = rev.checked_add(1).ok_or("Invalid revision")?;
            row["revision"] = json!(next);
            haru_model::validate(self.domain, &row)?;
            crate::replication::local(&tx, self.domain, self.peer, &id, &row)?;
            tx.execute(
                &format!("UPDATE {} SET data=?,revision=? WHERE id=?", self.table),
                params![row.to_string(), next, id],
            )?;
            tx.execute(
                "INSERT OR REPLACE INTO pending VALUES(?,?)",
                params![id, next],
            )?;
            search::update(&tx, &row)?;
        }
        crate::replication::apply_with_v3(
            &tx,
            self.domain,
            self.table,
            &id,
            self.editor_v3_enabled,
        )?;
        invalidate(&tx)?;
        tx.commit()?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn sample(domain: Domain) -> Result<Store> {
        let mut store = Store::open(":memory:", domain)?;
        store.capture(&json!({"now":1,"data":json!([
            {"id":"plain","title":"Plain","body":"searchable"},
            {"id":"rich","title":"Title","body":"**hello** 🌱\n$x$\n"}
        ]).to_string()}))?;
        let mut row = store.get("rich")?;
        rich::Fragment::from_row(&row)?.write(&mut row);
        row["revision"] = json!(2);
        row["modified"] = json!(2);
        store.save(&row)?;
        Ok(store)
    }

    #[test]
    fn repeated_rebuild_preserves_history_and_pending_edits() -> Result<()> {
        for domain in [Domain::Tasks, Domain::Notes, Domain::Journal] {
            let mut store = sample(domain)?;
            let before = store.rows()?;
            let generation = store.version()?;
            let versions = store.versions(&json!({"id":"rich"}))?;
            store.sync(&json!({"action":"syncBind","account":"a"}))?;
            let pending = json!({"action":"syncPending","account":"a"});
            let packets = store.sync(&pending)?;
            store
                .db
                .execute_batch("DELETE FROM search_text; DELETE FROM search_terms;")?;
            for _ in 0..2 {
                assert_eq!(store.reconcile_documents()?, 2);
                assert_eq!(store.search("searchable")?, ["plain"]);
                assert_eq!(store.search("hello")?, ["rich"]);
                assert_eq!(store.rows()?, before);
                assert_eq!(store.version()?, generation);
                assert_eq!(store.versions(&json!({"id":"rich"}))?, versions);
                assert_eq!(store.sync(&pending)?, packets);
            }
        }
        Ok(())
    }

    #[test]
    fn document_drift_is_distinct_from_local_rollups() -> Result<()> {
        let mut store = sample(Domain::Tasks)?;
        store.db.execute_batch("UPDATE tasks SET data=json_set(data,'$.completed',null,'$.status','open') WHERE id='rich'")?;
        store.reconcile_documents()?;
        let original = store.get("rich")?;
        for (path, value) in [
            ("/richBlocks/0/marks/0/value", "different"),
            ("/richBlocks/1/objects/0/id", "replacement"),
            ("/richBlocks/1/objects/0/source", "y"),
            ("/richBlocks/2/id", "tail"),
        ] {
            let mut changed = original.clone();
            *changed.pointer_mut(path).unwrap() = json!(value);
            assert!(compare(&changed, &original).is_err(), "{path}");
        }
        let mut split = original.clone();
        split["richBlocks"][0]["marks"] = json!([
            {"kind":"bold","start":0,"length":2,"value":"1"},
            {"kind":"bold","start":2,"length":3,"value":"1"}
        ]);
        compare(&split, &original)?;
        let mut media = json!({"body":"\u{fffc}","embeds":[{"offset":0,"id":"one"}]});
        let head = media.clone();
        media["embeds"][0]["id"] = json!("two");
        assert!(compare(&media, &head).is_err());
        Ok(())
    }

    #[test]
    fn delayed_predecessor_still_merges_after_reconciliation() -> Result<()> {
        let mut source = Store::open(":memory:", Domain::Notes)?;
        source.capture(&json!({"now":1,"data":json!([
            {"id":"late","title":"A","body":"first"}
        ]).to_string()}))?;
        let mut row = source.get("late")?;
        row["body"] = json!("first update");
        row["revision"] = json!(2);
        source.save(&row)?;
        let bind = json!({"action":"syncBind","account":"a"});
        let pending = json!({"action":"syncPending","account":"a"});
        source.sync(&bind)?;
        let packets = source.sync(&pending)?;
        let import = |i: usize| {
            let mut packet = packets["records"][i].clone();
            packet["action"] = json!("syncImport");
            packet["account"] = json!("a");
            packet
        };
        let mut target = Store::open(":memory:", Domain::Notes)?;
        target.sync(&bind)?;
        assert_eq!(target.sync(&import(1))?["changed"], false);
        assert_eq!(target.reconcile_documents()?, 0);
        assert_eq!(target.sync(&import(0))?["changed"], true);
        assert_eq!(target.get("late")?["body"], "first update");
        assert_eq!(target.reconcile_documents()?, 1);
        assert_eq!(target.sync(&pending)?["records"], json!([]));
        Ok(())
    }

    #[test]
    fn missing_corrupt_and_unpaired_snapshots_are_isolated() -> Result<()> {
        for sql in [
            "DELETE FROM documents WHERE id='rich'",
            "UPDATE documents SET snapshot=x'00' WHERE id='rich'",
            "INSERT INTO documents SELECT 'orphan',snapshot FROM documents WHERE id='rich'",
            "UPDATE notes SET revision=99 WHERE id='rich'",
        ] {
            let mut store = sample(Domain::Notes)?;
            store.db.execute_batch(sql)?;
            store.reconcile_documents()?;
            assert_eq!(store.recovery_count()?, 1);
            assert_eq!(store.search("searchable")?, ["plain"]);
        }
        Ok(())
    }

    #[test]
    fn mismatch_survives_restart_and_review_releases_held_packets() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let path = tmp.path().join("notes.sqlite");
        let open = || Store::open_encrypted(path.to_str().unwrap(), Domain::Notes, &[15; 32]);
        let mut store = open()?;
        store.capture(&json!({"now":1,"data":json!([
            {"id":"broken","title":"Recovered title","body":"old"},
            {"id":"healthy","title":"Healthy","body":"works"}
        ]).to_string()}))?;
        let snapshot: Vec<u8> = store.db.query_row(
            "SELECT snapshot FROM documents WHERE id='broken'",
            [],
            |r| r.get(0),
        )?;
        let other = Document::restore(Some(&snapshot))?;
        let mut remote = store.get("broken")?;
        remote["body"] = json!("late remote update");
        let change = other.edit(Domain::Notes, &remote, 42)?;
        store.db.execute_batch(
            "PRAGMA user_version=13;
            UPDATE notes SET data=json_set(data,'$.title','Unsynced title') WHERE id='broken';
            DROP TABLE search_text",
        )?;
        drop(store);
        let mut store = open()?;
        assert!(!store.recovery_only());
        assert_eq!(store.get("broken")?["title"], "Recovered title");
        assert_eq!(store.search("works")?, ["healthy"]);
        assert_eq!(store.recovery_count()?, 1);
        let bind = json!({"action":"syncBind","account":"a"});
        store.sync(&bind)?;
        let pending = json!({"action":"syncPending","account":"a"});
        assert_eq!(
            store.sync(&pending)?["records"].as_array().unwrap().len(),
            1
        );
        let packet = json!({"action":"syncImport","account":"a","name":haru_replica::key(&change.payload),
            "payload":haru_replica::encode(&change.payload)});
        assert_eq!(store.sync(&packet)?["changed"], false);
        let mut blocked = store.get("broken")?;
        blocked["revision"] = json!(2);
        assert!(store.save(&blocked).is_err());
        let mut healthy = store.get("healthy")?;
        healthy["revision"] = json!(2);
        healthy["title"] = json!("Edited");
        store.save(&healthy)?;
        drop(store);
        let mut store = open()?;
        let tickets = store.recovery("retry", None)?;
        let entry = &tickets["rows"][0];
        assert!(entry["original"]
            .as_str()
            .unwrap()
            .contains("Unsynced title"));
        store.recovery("local", entry["ticket"].as_i64())?;
        assert_eq!(store.recovery_count()?, 0);
        assert_eq!(store.get("broken")?["title"], "Unsynced title");
        assert_eq!(store.get("broken")?["body"], "late remote update");
        assert_eq!(store.get("healthy")?["title"], "Edited");
        assert_eq!(
            store.sync(&pending)?["records"].as_array().unwrap().len(),
            4
        );
        Ok(())
    }

    #[test]
    fn retry_rechecks_history_and_never_duplicates_a_ticket() -> Result<()> {
        let mut store = sample(Domain::Notes)?;
        let snapshot: Vec<u8> =
            store
                .db
                .query_row("SELECT snapshot FROM documents WHERE id='rich'", [], |r| {
                    r.get(0)
                })?;
        store
            .db
            .execute_batch("UPDATE documents SET snapshot=x'00' WHERE id='rich'")?;
        store.reconcile_documents()?;
        assert_eq!(store.rows()?.len(), 1);
        let before = store.recovery("retry", None)?;
        assert_eq!(before["rows"][0]["readable"], false);
        // Restoring an identical snapshot auto-resolves the ticket under the same identity.
        store.db.execute(
            "UPDATE documents SET snapshot=? WHERE id='rich'",
            [&snapshot],
        )?;
        let after = store.recovery("retry", None)?;
        assert_eq!(after["rows"], json!([]));
        assert_eq!(store.rows()?.len(), 2);
        assert_eq!(store.recovery_count()?, 0);

        // When local content diverges from the restored snapshot, retry marks it readable
        // without duplicating the ticket and waits for manual review.
        store.db.execute_batch(
            "UPDATE notes SET data=json_set(data,'$.title','Unsaved edit') WHERE id='rich';
             UPDATE documents SET snapshot=x'00' WHERE id='rich'",
        )?;
        store.reconcile_documents()?;
        let divergent_before = store.recovery("retry", None)?;
        assert_eq!(divergent_before["rows"][0]["readable"], false);
        store.db.execute(
            "UPDATE documents SET snapshot=? WHERE id='rich'",
            [&snapshot],
        )?;
        let divergent_after = store.recovery("retry", None)?;
        assert_eq!(
            divergent_after["rows"][0]["ticket"],
            divergent_before["rows"][0]["ticket"]
        );
        assert_eq!(divergent_after["rows"][0]["readable"], true);
        assert_eq!(divergent_after["rows"][0]["reasonCode"], "divergentContent");
        store.recovery("history", divergent_after["rows"][0]["ticket"].as_i64())?;
        assert_eq!(store.rows()?.len(), 2);
        assert_eq!(store.recovery_count()?, 0);
        Ok(())
    }

    #[test]
    fn library_failure_opens_read_only_and_retry_can_resume() -> Result<()> {
        let store = sample(Domain::Tasks)?;
        store.db.execute_batch(
            "PRAGMA user_version=13; ALTER TABLE documents RENAME TO saved_documents",
        )?;
        let mut store = Store::from_connection(store.db, Domain::Tasks)?;
        assert!(store.recovery_only());
        assert_eq!(store.rows()?.len(), 2);
        assert!(store.db.execute("DELETE FROM tasks", []).is_err());
        assert!(store
            .sync(&json!({"action":"syncBind","account":"a"}))
            .is_err());
        assert!(store.retry_upgrade().is_err());
        assert!(store.db.execute("DELETE FROM tasks", []).is_err());
        store.db.pragma_update(None, "query_only", false)?;
        store
            .db
            .execute_batch("ALTER TABLE saved_documents RENAME TO documents")?;
        store.db.pragma_update(None, "query_only", true)?;
        store.retry_upgrade()?;
        assert!(!store.recovery_only());
        assert_eq!(store.rows()?.len(), 2);
        Ok(())
    }

    #[test]
    fn isolated_copy_has_a_new_identity_and_does_not_release_the_old_outbox() -> Result<()> {
        for domain in [Domain::Tasks, Domain::Notes, Domain::Journal] {
            let mut store = sample(domain)?;
            store
                .db
                .execute_batch("UPDATE documents SET snapshot=x'00' WHERE id='rich'")?;
            store.reconcile_documents()?;
            let ticket = store.recovery("list", None)?["rows"][0]["ticket"].as_i64();
            store.recovery("copy", ticket)?;
            assert!(store.recovery("copy", ticket).is_err());
            assert_eq!(store.recovery_count()?, 0);
            let rows = store.rows()?;
            assert_eq!(rows.len(), 2);
            assert_ne!(rows[1]["id"], "rich");
            assert_eq!(rows[1]["richBlocks"][1]["objects"][0]["source"], "x");
            store.sync(&json!({"action":"syncBind","account":"a"}))?;
            let pending = store.sync(&json!({"action":"syncPending","account":"a"}))?;
            assert_eq!(pending["records"].as_array().unwrap().len(), 2);
            store.reconcile_documents()?;
            assert_eq!(store.recovery_count()?, 0);
        }
        Ok(())
    }
}
