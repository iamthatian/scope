use crate::Store;
use haru_model::graph::Relation;
use haru_model::{
    field,
    graph::{references, Incoming},
    Domain, Result,
};
use rusqlite::{params, Connection, TransactionBehavior};
use serde_json::Value;

fn cache(path: &str) -> Result<Connection> {
    let db = Connection::open(path)?;
    db.busy_timeout(std::time::Duration::from_millis(100))?;
    db.execute_batch("PRAGMA journal_mode=WAL;
      CREATE TABLE IF NOT EXISTS backlinks(owner TEXT,entity TEXT,link TEXT PRIMARY KEY,target_domain TEXT,target_id TEXT,relation TEXT);
      CREATE INDEX IF NOT EXISTS target ON backlinks(target_domain,target_id);
      CREATE INDEX IF NOT EXISTS origin ON backlinks(owner,entity);
      DELETE FROM backlinks WHERE owner='Journal' OR target_domain='Journal';")?;
    Ok(db)
}

impl Store {
    // The shared index contains only identities. Previews stay inside their
    // owning store, and Journal never participates on either end of an edge.
    pub fn index(&self, path: &str, row: Option<&Value>) -> Result<()> {
        if self.domain == Domain::Journal {
            return Ok(());
        }
        let mut db = cache(path)?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let rows;
        let batch = if let Some(row) = row {
            tx.execute(
                "DELETE FROM backlinks WHERE owner=? AND entity=?",
                params![self.domain.name(), row["id"].as_str()],
            )?;
            std::slice::from_ref(row)
        } else {
            tx.execute("DELETE FROM backlinks WHERE owner=?", [self.domain.name()])?;
            rows = self.rows()?;
            &rows
        };
        for row in batch
            .iter()
            .filter(|r| r["trashed"] != true && r.get("kind").is_none())
        {
            let id = field(row, "id")?;
            for r in references(row) {
                if r.domain == Domain::Journal {
                    continue;
                }
                let Ok(target) = uuid::Uuid::parse_str(&r.id) else {
                    continue;
                };
                let target = target.to_string().to_uppercase();
                let kind = match r.kind {
                    Relation::Related => "related",
                    Relation::DerivedFrom => "derivedFrom",
                    _ => "references",
                };
                let link = format!(
                    "{}/{id}/{}/{target}/{kind}",
                    self.domain.name(),
                    r.domain.name()
                );
                tx.execute(
                    "INSERT OR REPLACE INTO backlinks VALUES(?,?,?,?,?,?)",
                    params![self.domain.name(), id, link, r.domain.name(), target, kind],
                )?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    pub fn incoming(&self, path: &str) -> Result<Vec<Incoming>> {
        let peer = match self.domain {
            Domain::Journal => return Ok(vec![]),
            Domain::Tasks => Domain::Notes,
            Domain::Notes => Domain::Tasks,
        };
        let db = cache(path)?;
        let mut stmt = db.prepare(
            "SELECT entity,target_id,relation FROM backlinks WHERE owner=? AND target_domain=?",
        )?;
        let rows = stmt.query_map(params![peer.name(), self.domain.name()], |row| {
            let kind = match row.get::<_, String>(2)?.as_str() {
                "derivedFrom" => Relation::DerivedFrom,
                "related" => Relation::Related,
                _ => Relation::References,
            };
            Ok(Incoming {
                domain: peer,
                source: row.get(0)?,
                target: row.get(1)?,
                kind,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }
}
