use haru_model::{Domain, Result};
use rusqlite::Connection;
use serde_json::Value;

pub(crate) const SCHEMA_VERSION: i64 = 10;

pub struct Store {
    pub(crate) ranked: std::cell::RefCell<Option<crate::search::Ranking>>,
    pub(crate) task_cache: Option<crate::schedule::Cache>,
    pub(crate) automation: Option<crate::automation::Origin>,
    pub(crate) key_id: Option<String>,
    pub(crate) db: Connection,
    pub(crate) peer: u64,
    pub(crate) table: &'static str,
    pub(crate) domain: Domain,
}
impl Store {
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
        Ok(serde_json::from_str(&data)?)
    }
    pub fn open(path: &str, domain: Domain) -> Result<Self> {
        Self::from_connection(Connection::open(path)?, domain)
    }
    pub(crate) fn from_connection(mut db: Connection, domain: Domain) -> Result<Self> {
        let (table, tag) = match domain {
            Domain::Tasks => ("tasks", 101),
            Domain::Notes => ("notes", 102),
            Domain::Journal => ("entries", 103),
        };
        db.busy_timeout(std::time::Duration::from_millis(800))?;
        db.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;")?;
        let peer: i64 = db.query_row("SELECT abs(random())", [], |r| r.get(0))?;
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let version: i64 = tx.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        let owner: i64 = tx.query_row("PRAGMA application_id", [], |r| r.get(0))?;
        if version > SCHEMA_VERSION || (version != 0 && owner != tag) {
            return Err("Incompatible Haru database".into());
        }
        tx.execute_batch("CREATE TABLE IF NOT EXISTS history(entity TEXT NOT NULL,rev INTEGER NOT NULL,at INTEGER NOT NULL,frontier BLOB NOT NULL,PRIMARY KEY(entity,rev)) WITHOUT ROWID")?;
        tx.execute_batch("CREATE TABLE IF NOT EXISTS recent_changes(generation INTEGER PRIMARY KEY, entity TEXT NOT NULL)")?;
        tx.execute_batch("CREATE TABLE IF NOT EXISTS capture_drafts(id TEXT PRIMARY KEY,queue TEXT NOT NULL,revision INTEGER NOT NULL,preview TEXT NOT NULL,data TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS capture_receipts(id TEXT PRIMARY KEY,digest TEXT NOT NULL,entity TEXT NOT NULL) WITHOUT ROWID;")?;
        if version < 2 {
            tx.execute_batch(&format!("
        CREATE TABLE IF NOT EXISTS {table}(id TEXT PRIMARY KEY, revision INTEGER NOT NULL, data TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS pending(id TEXT PRIMARY KEY REFERENCES {table}(id), revision INTEGER NOT NULL);
        PRAGMA application_id={tag}; PRAGMA user_version=2;"))?;
            crate::replication::migrate(&tx, domain, table, peer as u64)?;
        }
        // Older clients would drop collection references on the next text edit.
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS recognized(file TEXT PRIMARY KEY, content TEXT NOT NULL)",
        )?;
        if version < 4 {
            crate::search::build(&tx, table)?;
            tx.execute_batch("PRAGMA user_version=4;")?;
        }
        if version < 5 {
            tx.execute_batch("CREATE TABLE IF NOT EXISTS media(id TEXT PRIMARY KEY,payload BLOB NOT NULL); PRAGMA user_version=5;")?;
        }
        // Version 5 writers would erase recurrence and search tombstones
        // when encoding a document edited after the upgrade.
        if version < 6 {
            tx.execute_batch("PRAGMA user_version=6;")?;
        }
        if version < 7 {
            // Older clients drop project settings, aliases and properties on save.
            tx.execute_batch("PRAGMA user_version=7;")?;
        }
        if version < 8 {
            // Older writers omit place alerts and journal reflection fields.
            tx.execute_batch("PRAGMA user_version=8;")?;
        }
        if version < 10 {
            crate::search::migrate(&tx)?;
            tx.execute_batch("PRAGMA user_version=10;")?;
        }
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS automation_log(
            seq INTEGER PRIMARY KEY, at INTEGER NOT NULL, actor TEXT NOT NULL,
            operation TEXT NOT NULL, entity TEXT NOT NULL, revision INTEGER NOT NULL)",
        )?;
        tx.commit()?;
        Ok(Self {
            ranked: Default::default(),
            task_cache: None,
            key_id: None,
            automation: None,
            db,
            table,
            domain,
            peer: peer as u64,
        })
    }

    pub fn rows(&self) -> Result<Vec<Value>> {
        let mut q = self
            .db
            .prepare(&format!("SELECT data FROM {} ORDER BY rowid", self.table))?;
        let mut rows = vec![];
        for s in q.query_map([], |r| r.get::<_, String>(0))? {
            rows.push(serde_json::from_str(&s?)?);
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
            let row: Value = serde_json::from_str(&result?)?;
            if row.get("kind").is_some()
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
