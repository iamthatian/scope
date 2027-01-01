use haru_model::{Domain, Result};
use rusqlite::Connection;
use serde_json::Value;

pub(crate) const SCHEMA_VERSION: i64 = 15;

pub struct Store {
    /// Explicit per-instance opt-in for semantic V3 persistence and projection.
    /// Defaults off, even for libraries that contain V3 replication snapshots.
    pub(crate) editor_v3_enabled: bool,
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
fn stored_row(data: &str, allow_v3: bool) -> Result<Value> {
    let row: Value = serde_json::from_str(data)?;
    if row.get("richRuns").is_some()
        || row
            .get("richVersion")
            .is_some_and(|v| v != 2 && !(allow_v3 && v == 3))
    {
        return Err("Unsupported document version".into());
    }
    Ok(row)
}

fn editor_v3_storage_requested() -> bool {
    matches!(
        std::env::var("HARU_EDITOR_V3_STORAGE").as_deref(),
        Ok("1" | "true" | "TRUE")
    )
}

// Schema 13 is the last pre-production upgrade. Every subsequent upgrade
// runs versioned migrations before reconciliation and packet reprocessing.
fn finish_upgrade(
    tx: &rusqlite::Transaction,
    domain: Domain,
    table: &str,
    previous: i64,
    target: i64,
) -> Result<()> {
    if previous >= target {
        return Ok(());
    }
    let migrated = crate::migrations::migrate_v1_rows(tx, domain, table)?;
    if previous >= 13 {
        crate::reconciliation::rebuild(tx, domain, table, editor_v3_storage_requested())?;
        crate::migrations::reprocess_quarantined_packets(
            tx,
            domain,
            table,
            editor_v3_storage_requested(),
        )?;
    } else {
        if migrated > 0 {
            tx.execute_batch("DROP TABLE IF EXISTS search_text; DROP TABLE IF EXISTS search_ids;")?;
            crate::search::build(tx, table)?;
        }
        crate::search::migrate(tx)?;
    }
    tx.pragma_update(None, "user_version", target)?;
    Ok(())
}

impl Store {
    /// Enables semantic V3 read, write, and replication for this Store instance.
    /// The default remains disabled for compatibility with V2-only clients.
    pub fn set_editor_v3_enabled(&mut self, enabled: bool) {
        self.editor_v3_enabled = enabled;
    }

    pub fn editor_v3_enabled(&self) -> bool {
        self.editor_v3_enabled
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
        stored_row(&data, self.editor_v3_enabled)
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
            editor_v3_enabled: editor_v3_storage_requested(),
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
        finish_upgrade(&tx, domain, table, version, SCHEMA_VERSION)?;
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
            entries.push(stored_row(&data?, self.editor_v3_enabled)?);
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
                if let Ok(row) = stored_row(&data, self.editor_v3_enabled) {
                    if haru_model::validate(self.domain, &row).is_ok() {
                        rows.push(row);
                    }
                }
            } else {
                rows.push(stored_row(&data, self.editor_v3_enabled)?);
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
            let row = stored_row(&result?, self.editor_v3_enabled)?;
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
            finish_upgrade(&tx, Domain::Tasks, "tasks", SCHEMA_VERSION, next)?;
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
        finish_upgrade(&tx, Domain::Tasks, "tasks", SCHEMA_VERSION, next)?;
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
