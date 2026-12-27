//! Local bookmarks into the durable Loro operation log. They never enter the
//! sync stream. Restoring content uses the ordinary optimistic write path.
use crate::Store;
use haru_model::{field, Result};
use haru_replica::Document;
use rusqlite::{params, Transaction};
use serde_json::{json, Value};

pub(crate) fn remember(tx: &Transaction, id: &str, rev: i64, frontier: &[u8]) -> Result<()> {
    if rev <= 0 {
        return Ok(());
    }
    tx.execute(
        "INSERT INTO history(entity,rev,at,frontier) VALUES(?,?,unixepoch(),?)",
        params![id, rev, frontier],
    )?;
    // Retain recent typing and the last version of each of 48 active hours.
    tx.execute("DELETE FROM history WHERE entity=?1 AND rev<=?2-30 AND rev NOT IN
        (SELECT max(rev) FROM history WHERE entity=?1 GROUP BY at/3600 ORDER BY max(rev) DESC LIMIT 48)",params![id,rev])?;
    Ok(())
}
impl Store {
    pub fn versions(&self, req: &Value) -> Result<Value> {
        let id = field(req, "id")?;
        let current = self.get(id)?;
        if current.get("kind").is_some() {
            return Err("Expected an item".into());
        }
        let mut query = self
            .db
            .prepare("SELECT rev,at FROM history WHERE entity=? ORDER BY rev DESC")?;
        let rows = query
            .query_map([id], |row| {
                Ok(json!({"id":row.get::<_,i64>(0)?,"date":row.get::<_,i64>(1)?-978307200}))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(json!({"rows":rows}))
    }
    pub fn version_content(&mut self, req: &Value, restore: bool) -> Result<Value> {
        let id = field(req, "id")?;
        let rev = req["version"].as_i64().ok_or("Choose a version")?;
        let mut current = self.get(id)?;
        if current.get("kind").is_some() || current["revision"] != req["revision"] {
            return Err("Item changed. Reopen history.".into());
        }
        let (snapshot,frontier):(Vec<u8>,Vec<u8>)=self.db.query_row("SELECT d.snapshot,h.frontier FROM documents d INNER JOIN history h ON d.id=h.entity WHERE h.entity=? AND h.rev=?",params![id,rev],|row|Ok((row.get(0)?,row.get(1)?)))?;
        let past =
            Document::restore(Some(&snapshot))?.project_at(self.domain, id, rev, &frontier)?;
        if !restore {
            return Ok(json!({"rows":[{"title":past["title"],"body":past["body"]}]}));
        }
        if current["trashed"] != false {
            return Err("Restore the item from Trash first".into());
        }
        current["body"] = past["body"].clone();
        if self.domain != haru_model::Domain::Journal {
            current["title"] = past["title"].clone();
        }
        current["modified"] = json!(req["now"].as_f64().ok_or("Missing time")?);
        current["revision"] = json!(current["revision"]
            .as_i64()
            .and_then(|r| r.checked_add(1))
            .ok_or("Invalid revision")?);
        self.save(&current)?;
        Ok(json!({}))
    }
}
