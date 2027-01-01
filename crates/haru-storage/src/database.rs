use haru_model::{Domain, Result};
use rusqlite::Connection;
use serde_json::Value;

pub(crate) const SCHEMA_VERSION: i64 = 16;

pub struct Store {
    pub(crate) recovery_only: bool,
    pub(crate) auto_complete_parent: Option<bool>,
    pub(crate) ranked: std::cell::RefCell<Option<crate::search::Ranking>>,
    // At most one warm Notes projection. Never use it across library generations.
    pub(crate) board_cache: Option<(i64, std::sync::Arc<Value>)>,
    pub(crate) task_cache: Option<crate::schedule::Cache>,
    pub(crate) automation: Option<crate::automation::Origin>,
    pub(crate) key_id: Option<String>,
    pub(crate) db: Connection,
    pub(crate) peer: u64,
    pub(crate) table: &'static str,
    pub(crate) domain: Domain,
}

/// Content-free summary used by the signed app's private V3 dry-run command.
#[derive(Clone, Debug, serde::Serialize)]
pub struct V3DryRunSummary {
    pub schema: i64,
    pub rows: usize,
    pub documents: usize,
    pub typed_rows: usize,
    pub v3: usize,
    pub legacy: usize,
    pub invalid: usize,
    pub recovery_tickets: i64,
    pub recovery_reasons: Vec<String>,
    pub promotion_diagnostics: Vec<String>,
    pub recovery_only: bool,
    pub media_rows: i64,
    pub media_bytes: i64,
    pub revision_sum: i64,
    pub attachment_references: i64,
}

#[derive(Clone, Debug, PartialEq, serde::Serialize)]
pub struct EncryptedContentTotals {
    pub application_id: i64,
    pub schema: i64,
    pub rows: i64,
    pub revision_sum: i64,
    pub attachment_references: i64,
    pub media_rows: i64,
    pub media_bytes: i64,
    pub integrity: String,
}
fn stored_row(data: &str) -> Result<Value> {
    let row: Value = serde_json::from_str(data)?;
    if row.get("richRuns").is_some() || row.get("richVersion").is_some_and(|v| v != 2 && v != 3) {
        return Err("Unsupported document version".into());
    }
    Ok(row)
}

fn logical_attachment_references(db: &rusqlite::Connection, table: &str) -> Result<i64> {
    let mut query = db.prepare(&format!("SELECT data FROM {table}"))?;
    let raw_rows: Vec<String> = query
        .query_map([], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    drop(query);
    let mut total = 0i64;
    for raw in raw_rows {
        let row: Value = serde_json::from_str(&raw)?;
        let unique = crate::media::row_references(&row)
            .map(str::to_owned)
            .collect::<std::collections::BTreeSet<_>>();
        total += unique.len() as i64;
    }
    Ok(total)
}

fn summarize_v3_db(
    db: &rusqlite::Connection,
    domain: Domain,
    table: &str,
    recovery_only: bool,
) -> Result<V3DryRunSummary> {
    let schema: i64 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    let mut query = db.prepare(&format!("SELECT data FROM {table} ORDER BY rowid"))?;
    let raw_rows: Vec<String> = query
        .query_map([], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    drop(query);
    let mut rows = 0usize;
    let mut documents = 0usize;
    let mut typed_rows = 0usize;
    let mut v3 = 0usize;
    let mut legacy = 0usize;
    let mut invalid = 0usize;
    for raw in raw_rows {
        rows += 1;
        let row = stored_row(&raw)?;
        let mut valid = haru_model::validate(domain, &row).is_ok();
        if row.get("kind").is_none() {
            documents += 1;
            if row["richVersion"] == 3 && row["richDocumentV3"].is_object() {
                v3 += 1;
                valid &= haru_model::rich::runs(&row).is_ok();
            } else {
                legacy += 1;
            }
        } else {
            typed_rows += 1;
        }
        if !valid {
            invalid += 1;
        }
    }
    let recovery_tickets: i64 = if db.table_exists(None, "document_recovery")? {
        db.query_row(
            "SELECT count(*) FROM document_recovery WHERE resolved<>1",
            [],
            |r| r.get(0),
        )?
    } else {
        0
    };
    let recovery_reasons = if db.table_exists(None, "document_recovery")? {
        let mut columns = db.prepare("PRAGMA table_info(document_recovery)")?;
        let names = columns
            .query_map([], |r| r.get::<_, String>(1))?
            .collect::<rusqlite::Result<std::collections::HashSet<_>>>()?;
        drop(columns);
        if names.contains("reason_code") && names.contains("state") {
            let mut query = db.prepare(
                "SELECT coalesce(reason_code,'unknown'), coalesce(state,'unknown'), count(*)
                 FROM document_recovery WHERE resolved<>1
                 GROUP BY coalesce(reason_code,'unknown'), coalesce(state,'unknown') ORDER BY 1,2",
            )?;
            let rows = query.query_map([], |r| {
                Ok(format!(
                    "{}/{}={}",
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, i64>(2)?
                ))
            })?;
            rows.collect::<rusqlite::Result<Vec<_>>>()?
        } else if recovery_tickets > 0 {
            vec![format!("legacyReasonCodeUnavailable={recovery_tickets}")]
        } else {
            Vec::new()
        }
    } else {
        Vec::new()
    };
    let promotion_diagnostics = if db.table_exists(None, "document_recovery")? {
        let query = db.prepare(
            "SELECT original FROM document_recovery
             WHERE resolved<>1 AND reason_code='unsupportedLegacyFormat'
               AND original IS NOT NULL",
        );
        match query {
            Ok(mut query) => {
                let originals = query
                    .query_map([], |r| r.get::<_, String>(0))?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                let mut counts = std::collections::BTreeMap::<String, usize>::new();
                for original in originals {
                    for category in
                        crate::migrations::promotion_failure_categories(domain, &original)
                    {
                        *counts.entry(category.to_owned()).or_default() += 1;
                    }
                }
                counts
                    .into_iter()
                    .map(|(category, count)| format!("{category}={count}"))
                    .collect()
            }
            Err(_) => Vec::new(),
        }
    } else {
        Vec::new()
    };
    let (media_rows, media_bytes): (i64, i64) = if db.table_exists(None, "media")? {
        db.query_row(
            "SELECT count(*), coalesce(sum(length(payload)),0) FROM media",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?
    } else {
        (0, 0)
    };
    let revision_sql = format!("SELECT coalesce(sum(revision),0) FROM {table}");
    let revision_sum: i64 = db.query_row(&revision_sql, [], |r| r.get(0))?;
    let attachment_references = logical_attachment_references(db, table)?;
    Ok(V3DryRunSummary {
        schema,
        rows,
        documents,
        typed_rows,
        v3,
        legacy,
        invalid,
        recovery_tickets,
        recovery_reasons,
        promotion_diagnostics,
        recovery_only,
        media_rows,
        media_bytes,
        revision_sum,
        attachment_references,
    })
}

// Schema 13 is the last pre-production upgrade. Every subsequent upgrade
// runs versioned migrations before reconciliation and packet reprocessing.
fn finish_upgrade(
    tx: &rusqlite::Transaction,
    domain: Domain,
    table: &str,
    previous: i64,
    target: i64,
    peer: u64,
) -> Result<()> {
    if previous >= target {
        crate::migrations::retry_awaiting_v2_rows(tx, domain, table, peer)?;
        return Ok(());
    }
    let migrated = crate::migrations::migrate_v1_rows(tx, domain, table)?;
    if previous >= 13 {
        crate::migrations::retry_awaiting_v2_rows(tx, domain, table, peer)?;
        crate::migrations::migrate_v2_rows(tx, domain, table, peer)?;
        let ids_before_rebuild = local_row_ids(tx, table)?;
        crate::reconciliation::rebuild(tx, domain, table, peer)?;
        let materialized_ids = local_row_ids(tx, table)?
            .into_iter()
            .filter(|id| !ids_before_rebuild.contains(id))
            .collect::<Vec<_>>();
        if !materialized_ids.is_empty() {
            crate::migrations::migrate_materialized_v2_rows(
                tx,
                domain,
                table,
                peer,
                &materialized_ids,
            )?;
        }
        crate::migrations::reprocess_quarantined_packets(tx, domain, table, peer)?;
    } else {
        if migrated > 0 {
            tx.execute_batch("DROP TABLE IF EXISTS search_text; DROP TABLE IF EXISTS search_ids;")?;
            crate::search::build(tx, table)?;
        }
        crate::search::migrate(tx)?;
        // The row migration updates the ranked search index, which older
        // databases do not have until search::migrate completes.
        crate::migrations::migrate_v2_rows(tx, domain, table, peer)?;
    }
    tx.pragma_update(None, "user_version", target)?;
    Ok(())
}

fn local_row_ids(tx: &rusqlite::Transaction, table: &str) -> Result<std::collections::HashSet<String>> {
    let mut query = tx.prepare(&format!("SELECT id FROM {table}"))?;
    let ids = query
        .query_map([], |row| row.get::<_, String>(0))?
        .collect::<rusqlite::Result<std::collections::HashSet<_>>>()?;
    Ok(ids)
}

impl Store {
    pub fn copy_encrypted_snapshot(source: &str, target: &str, key: &[u8]) -> Result<()> {
        crate::cipher::copy_encrypted_snapshot(
            std::path::Path::new(source),
            std::path::Path::new(target),
            key,
        )
    }

    /// Read a SQLCipher library without running upgrades or opening it writable.
    pub fn inspect_encrypted_content_totals(
        path: &str,
        domain: Domain,
        key: &[u8],
    ) -> Result<EncryptedContentTotals> {
        let raw_key = crate::cipher::raw_key(key)?;
        let db = crate::cipher::keyed_readonly(std::path::Path::new(path), &raw_key)?;
        let table = match domain {
            Domain::Notes => "notes",
            Domain::Tasks => "tasks",
            Domain::Journal => "entries",
        };
        let application_id: i64 = db.query_row("PRAGMA application_id", [], |r| r.get(0))?;
        let schema: i64 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        let integrity: String = db.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
        let sql = format!("SELECT count(*), coalesce(sum(revision),0) FROM {table}");
        let (rows, revision_sum): (i64, i64) =
            db.query_row(&sql, [], |r| Ok((r.get(0)?, r.get(1)?)))?;
        let attachment_references = logical_attachment_references(&db, table)?;
        let (media_rows, media_bytes): (i64, i64) = if db.table_exists(None, "media")? {
            db.query_row(
                "SELECT count(*), coalesce(sum(length(payload)),0) FROM media",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?
        } else {
            (0, 0)
        };
        Ok(EncryptedContentTotals {
            application_id,
            schema,
            rows,
            revision_sum,
            attachment_references,
            media_rows,
            media_bytes,
            integrity,
        })
    }

    pub fn inspect_encrypted_v3_summary(
        path: &str,
        domain: Domain,
        key: &[u8],
    ) -> Result<V3DryRunSummary> {
        let raw_key = crate::cipher::raw_key(key)?;
        let db = crate::cipher::keyed_readonly(std::path::Path::new(path), &raw_key)?;
        let table = match domain {
            Domain::Notes => "notes",
            Domain::Tasks => "tasks",
            Domain::Journal => "entries",
        };
        summarize_v3_db(&db, domain, table, false)
    }

    pub fn set_auto_complete_parent(&mut self, enabled: Option<bool>) {
        self.auto_complete_parent = enabled;
    }

    pub fn domain(&self) -> Domain {
        self.domain
    }
    pub fn library_status(&self) -> Result<String> {
        let check: String = self
            .db
            .query_row("PRAGMA quick_check", [], |row| row.get(0))?;
        if check != "ok" {
            return Err("Integrity check failed".into());
        }
        let sql = format!(
            "SELECT (SELECT count(*) FROM {}), (SELECT count(*) FROM documents),
             (SELECT count(*) FROM outbound), (SELECT count(*) FROM inbox),
             account IS NOT NULL, state IS NOT NULL FROM transport",
            self.table
        );
        let [rows, docs, outbound, inbox, bound, cursor] = self.db.query_row(&sql, [], |r| {
            Ok([
                r.get::<_, i64>(0)?,
                r.get(1)?,
                r.get(2)?,
                r.get(3)?,
                r.get(4)?,
                r.get(5)?,
            ])
        })?;
        let encrypted = u8::from(self.key_id.is_some());
        Ok(format!("integrity=ok rows={rows} documents={docs} outbound={outbound} inbox={inbox} bound={bound} cursor={cursor} encrypted={encrypted}"))
    }

    /// Summarize a converted copy without returning document data or identifiers.
    pub fn v3_dry_run_summary(&self) -> Result<V3DryRunSummary> {
        summarize_v3_db(&self.db, self.domain, self.table, self.recovery_only)
    }
    pub fn version(&self) -> Result<i64> {
        Ok(self
            .db
            .query_row("SELECT generation FROM transport", [], |r| r.get(0))?)
    }
    pub fn get(&self, id: &str) -> Result<Value> {
        let data: String = self.db.query_row(
            &format!("SELECT data FROM {} WHERE id=?", self.table),
            [id],
            |r| r.get(0),
        )?;
        stored_row(&data)
    }
    pub fn open(path: &str, domain: Domain) -> Result<Self> {
        let checkpoint_ctx = (path != ":memory:").then(|| (std::path::Path::new(path), None));
        Self::from_connection_with_checkpoint(Connection::open(path)?, domain, checkpoint_ctx)
    }
    #[cfg(test)]
    pub(crate) fn from_connection(db: Connection, domain: Domain) -> Result<Self> {
        Self::from_connection_with_checkpoint(db, domain, None)
    }
    pub(crate) fn from_connection_with_checkpoint(
        mut db: Connection,
        domain: Domain,
        checkpoint_ctx: Option<(&std::path::Path, Option<&str>)>,
    ) -> Result<Self> {
        let (table, tag) = match domain {
            Domain::Tasks => ("tasks", 101),
            Domain::Notes => ("notes", 102),
            Domain::Journal => ("entries", 103),
        };
        db.busy_timeout(std::time::Duration::from_millis(800))?;
        db.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;")?;
        let peer: i64 = db.query_row("SELECT abs(random())", [], |r| r.get(0))?;
        let recovery_only = match Self::upgrade(&mut db, domain, table, tag, peer, checkpoint_ctx) {
            Ok(()) => false,
            Err(error) => {
                // Never reinterpret a foreign, newer, unkeyed or empty file.
                let version: i64 = db.pragma_query_value(None, "user_version", |r| r.get(0))?;
                let owner: i64 = db.pragma_query_value(None, "application_id", |r| r.get(0))?;
                if owner != tag
                    || !(13..=SCHEMA_VERSION).contains(&version)
                    || !db.table_exists(None, table)?
                    || !db.is_autocommit()
                {
                    return Err(error);
                }
                db.pragma_update(None, "query_only", true)?;
                true
            }
        };
        Ok(Self {
            recovery_only,
            auto_complete_parent: None,
            ranked: Default::default(),
            board_cache: None,
            task_cache: None,
            key_id: None,
            automation: None,
            db,
            table,
            domain,
            peer: peer as u64,
        })
    }

    fn upgrade(
        db: &mut Connection,
        domain: Domain,
        table: &str,
        tag: i64,
        peer: i64,
        checkpoint_ctx: Option<(&std::path::Path, Option<&str>)>,
    ) -> Result<()> {
        if let Some((path, key)) = checkpoint_ctx {
            let current_version: i64 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
            let current_owner: i64 = db.query_row("PRAGMA application_id", [], |r| r.get(0))?;
            if current_version > 0 && current_version < SCHEMA_VERSION && current_owner == tag {
                crate::checkpoint::create_pre_upgrade_checkpoint(
                    db,
                    path,
                    key,
                    current_version,
                    SCHEMA_VERSION,
                )?;
            }
        }
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let version: i64 = tx.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        let owner: i64 = tx.query_row("PRAGMA application_id", [], |r| r.get(0))?;
        if version > SCHEMA_VERSION || (version != 0 && owner != tag) {
            return Err("Incompatible Haru database".into());
        }
        crate::reconciliation::prepare(&tx)?;
        tx.execute_batch("CREATE TABLE IF NOT EXISTS rich_original(entity TEXT PRIMARY KEY,rev INTEGER NOT NULL) WITHOUT ROWID; CREATE TABLE IF NOT EXISTS history(entity TEXT NOT NULL,rev INTEGER NOT NULL,at INTEGER NOT NULL,frontier BLOB NOT NULL,PRIMARY KEY(entity,rev)) WITHOUT ROWID")?;
        tx.execute_batch("CREATE TABLE IF NOT EXISTS recent_changes(generation INTEGER PRIMARY KEY, entity TEXT NOT NULL)")?;
        tx.execute_batch("CREATE TABLE IF NOT EXISTS capture_drafts(id TEXT PRIMARY KEY,queue TEXT NOT NULL,revision INTEGER NOT NULL,preview TEXT NOT NULL,data TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS capture_receipts(id TEXT PRIMARY KEY,digest TEXT NOT NULL,entity TEXT NOT NULL) WITHOUT ROWID;")?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS recognized(file TEXT PRIMARY KEY, content TEXT NOT NULL)",
        )?;
        if version < 2 {
            tx.execute_batch(&format!("
        CREATE TABLE IF NOT EXISTS {table}(id TEXT PRIMARY KEY, revision INTEGER NOT NULL, data TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS pending(id TEXT PRIMARY KEY REFERENCES {table}(id), revision INTEGER NOT NULL);
        PRAGMA application_id={tag};"))?;
            crate::replication::migrate(&tx, domain, table, peer as u64)?;
        }
        if domain == Domain::Tasks {
            tx.execute_batch(
                "CREATE INDEX IF NOT EXISTS task_parents
                ON tasks(json_extract(data,'$.parentID'), id)
                WHERE json_type(data,'$.kind') IS NULL",
            )?;
            tx.execute_batch("CREATE INDEX IF NOT EXISTS task_reference_numbers
                ON tasks(json_extract(data,'$.taskReference.namespace'), json_extract(data,'$.taskReference.number'))
                WHERE json_extract(data,'$.taskReference.namespace') IS NOT NULL")?;
        }
        if version < 4 {
            crate::search::build(&tx, table)?;
        }
        if version < 5 {
            tx.execute_batch(
                "CREATE TABLE IF NOT EXISTS media(id TEXT PRIMARY KEY,payload BLOB NOT NULL);",
            )?;
        }
        if domain == Domain::Tasks && version >= 2 && version < 12 {
            crate::identifiers::migrate_sequential(&tx, peer as u64)?;
        }
        finish_upgrade(&tx, domain, table, version, SCHEMA_VERSION, peer as u64)?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS automation_log(
            seq INTEGER PRIMARY KEY, at INTEGER NOT NULL, actor TEXT NOT NULL,
            operation TEXT NOT NULL, entity TEXT NOT NULL, revision INTEGER NOT NULL)",
        )?;
        if domain == Domain::Journal {
            tx.execute_batch(
                "CREATE INDEX IF NOT EXISTS journal_entry_date ON entries(json_extract(data,'$.date'))",
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    pub fn recovery_only(&self) -> bool {
        self.recovery_only
    }

    pub fn retry_upgrade(&mut self) -> Result<()> {
        if !self.recovery_only {
            return Ok(());
        }
        let tag = match self.domain {
            Domain::Tasks => 101,
            Domain::Notes => 102,
            Domain::Journal => 103,
        };
        self.db.pragma_update(None, "query_only", false)?;
        if let Err(error) = Self::upgrade(
            &mut self.db,
            self.domain,
            self.table,
            tag,
            self.peer as i64,
            None,
        ) {
            self.db.pragma_update(None, "query_only", true)?;
            return Err(error);
        }
        self.recovery_only = false;
        Ok(())
    }

    /// Keep row order and let the model apply the exact local-day boundaries.
    /// A small margin covers floating-point conversion differences in SQLite.
    pub fn journal_candidates(&self, start: f64, end: f64) -> Result<Vec<Value>> {
        if self.domain != Domain::Journal {
            return Err("Expected a journal".into());
        }
        let mut query = self.db.prepare(
            "SELECT data FROM entries WHERE json_extract(data,'$.date') BETWEEN ? AND ? ORDER BY rowid",
        )?;
        let mut entries = Vec::new();
        for data in query.query_map([start - 1.0, end + 1.0], |r| r.get::<_, String>(0))? {
            entries.push(stored_row(&data?)?);
        }
        Ok(entries)
    }

    pub fn rows(&self) -> Result<Vec<Value>> {
        let mut q = self
            .db
            .prepare(&format!("SELECT data FROM {} ORDER BY rowid", self.table))?;
        let mut rows = vec![];
        for s in q.query_map([], |r| r.get::<_, String>(0))? {
            let data = s?;
            if self.recovery_only {
                if let Ok(row) = stored_row(&data) {
                    if haru_model::validate(self.domain, &row).is_ok() {
                        rows.push(row);
                    }
                }
            } else {
                rows.push(stored_row(&data)?);
            }
        }
        Ok(rows)
    }
}

impl Store {
    /// A gap (older app, media-only update, eviction) means the caller must
    /// refresh the full snapshot. Read the generation and rows under one lock.
    pub fn changed_items(&self, since: i64, version: i64) -> Result<Option<Vec<Value>>> {
        if since < 0 || since >= version || version - since > 512 {
            return Ok(None);
        }
        let tx = self.db.unchecked_transaction()?;
        let count: i64 = tx.query_row(
            "SELECT count(*) FROM recent_changes WHERE generation>? AND generation<=?",
            [since, version],
            |r| r.get(0),
        )?;
        if count != version - since || self.version()? != version {
            return Ok(None);
        }
        let mut q=tx.prepare(&format!("SELECT data FROM {} WHERE id IN (SELECT entity FROM recent_changes WHERE generation>?) ORDER BY rowid",self.table))?;
        let mut rows = vec![];
        for result in q.query_map([since], |r| r.get::<_, String>(0))? {
            let row = stored_row(&result?)?;
            if row.get("kind").is_some()
                || row["purged"] == true
                || row["collectionID"]
                    .as_str()
                    .is_some_and(|s| s.starts_with("legacy:"))
                || row[haru_model::organization::primary(self.domain)]
                    .as_str()
                    .is_some_and(|s| !s.is_empty())
            {
                return Ok(None);
            }
            rows.push(row);
        }
        Ok(Some(rows))
    }
}

#[cfg(test)]
mod journal_range_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn indexed_review_matches_full_scan_at_day_boundaries_and_after_edits() {
        let store = Store::open(":memory:", Domain::Journal).unwrap();
        let request = json!({"boundaries":[0.0, 82800.0, 172800.0]});
        let verify = || {
            let candidates = store.journal_candidates(0.0, 172800.0).unwrap();
            let all = store.rows().unwrap();
            assert!(candidates.len() < all.len());
            assert_eq!(
                haru_model::journal::review(&candidates, &request).unwrap(),
                haru_model::journal::review(&all, &request).unwrap()
            );
        };
        for (id, date) in [172800.0, 82800.0, 0.0, -0.01, 82799.99, 500000.0, -100.0]
            .into_iter()
            .enumerate()
        {
            let entry = json!({"id":id.to_string(),"date":date,"trashed":false,"body":"test"});
            store
                .db
                .execute(
                    "INSERT INTO entries VALUES(?,1,?)",
                    [id.to_string(), entry.to_string()],
                )
                .unwrap();
        }
        verify();
        store
            .db
            .execute(
                "UPDATE entries SET data=json_set(data,'$.date',1.0) WHERE id='5'",
                [],
            )
            .unwrap();
        verify();
    }
}

#[cfg(test)]
mod upgrade_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn future_upgrade_is_atomic_and_can_be_retried() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("tasks.sqlite");
        let mut store = Store::open(path.to_str().unwrap(), Domain::Tasks)?;
        store.capture(&json!({"now":1,"data":json!([
            {"id":"first","title":"First","body":"original"},
            {"id":"second","title":"Second","body":"preserved"}
        ]).to_string()}))?;
        let next = SCHEMA_VERSION + 1;
        {
            let tx = store
                .db
                .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            tx.execute_batch(
                "UPDATE tasks SET data=json_set(data,'$.body','private draft') WHERE id='second'",
            )?;
            finish_upgrade(&tx, Domain::Tasks, "tasks", SCHEMA_VERSION, next, 1)?;
            assert!(tx
                .query_row(
                    "SELECT original FROM document_recovery WHERE entity='second'",
                    [],
                    |r| r.get::<_, String>(0)
                )?
                .contains("private draft"));
            // Simulate interruption after the version write but before commit.
            assert_eq!(
                tx.pragma_query_value(None, "user_version", |r| r.get::<_, i64>(0))?,
                next
            );
        }
        drop(store);
        let mut store = Store::open(path.to_str().unwrap(), Domain::Tasks)?;
        assert_eq!(store.get("second")?["body"], "preserved");
        assert_eq!(store.search("original")?, ["first"]);
        let tx = store
            .db
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        finish_upgrade(&tx, Domain::Tasks, "tasks", SCHEMA_VERSION, next, 1)?;
        tx.commit()?;
        assert_eq!(
            store
                .db
                .pragma_query_value(None, "user_version", |r| r.get::<_, i64>(0))?,
            next
        );
        Ok(())
    }
}
