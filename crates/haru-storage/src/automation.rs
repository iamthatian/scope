use crate::Store;
use haru_model::{Domain, Result};
use rusqlite::{params, Transaction};
use serde_json::{json, Value};

pub(crate) struct Origin {
    actor: String,
    operation: String,
    collection: Option<String>,
    destructive: bool,
}
impl Origin {
    // Runs under the same IMMEDIATE lock as the Loro write. Includes indirect
    // effects such as auto-completing a parent in a different project.
    pub fn check(
        &self,
        tx: &Transaction,
        table: &str,
        domain: Domain,
        row: &Value,
        id: &str,
        rev: i64,
    ) -> Result<()> {
        if row.get("kind").is_none() {
            uuid::Uuid::parse_str(id)?;
            if !row["modified"].is_number()
                || !row["trashed"].is_boolean()
                || (domain != Domain::Journal && !row["pinned"].is_boolean())
                || !row["links"].is_array()
            {
                return Err("Incomplete item".into());
            }
            for link in row["links"].as_array().unwrap() {
                uuid::Uuid::parse_str(haru_model::field(link, "id")?)?;
                for side in ["source", "target"] {
                    Domain::parse(haru_model::field(&link[side], "domain")?)?;
                    uuid::Uuid::parse_str(haru_model::field(&link[side], "id")?)?;
                }
                if !matches!(link["relation"].as_str(), Some("related" | "derivedFrom")) {
                    return Err("Invalid relation".into());
                }
            }
        }
        if !self.destructive && (row["trashed"] == true || row["removed"] == true) {
            return Err("Destructive access required".into());
        }
        if let Some(scope) = &self.collection {
            if row["collectionID"] != scope.as_str() {
                return Err(haru_model::Error::Denied("Outside collection grant"));
            }
            if rev > 1 {
                let old: Option<String> = tx.query_row(
                    &format!("SELECT json_extract(data,'$.collectionID') FROM {table} WHERE id=?"),
                    [id],
                    |r| r.get(0),
                )?;
                if old.as_ref() != Some(scope) {
                    return Err(haru_model::Error::Denied("Outside collection grant"));
                }
            }
        }
        crate::wire::check(domain, row)?;
        Ok(())
    }
    pub fn record(&self, tx: &Transaction, id: &str, rev: i64) -> Result<()> {
        tx.execute("INSERT INTO automation_log(at,actor,operation,entity,revision) VALUES(unixepoch(),?,?,?,?)",
          params![self.actor,self.operation,id,rev])?;
        Ok(())
    }
}
impl Store {
    pub fn automated<T>(
        &mut self,
        actor: &str,
        operation: &str,
        collection: Option<String>,
        destructive: bool,
        f: impl FnOnce(&mut Store) -> Result<T>,
    ) -> Result<T> {
        if self.automation.is_some() {
            return Err("Nested automation".into());
        }
        self.automation = Some(Origin {
            actor: actor.into(),
            operation: operation.into(),
            collection,
            destructive,
        });
        let result = f(self);
        self.automation = None;
        result
    }
    pub fn audit(&self, limit: u32) -> Result<Value> {
        let mut q=self.db.prepare("SELECT seq,at,actor,operation,entity,revision FROM automation_log ORDER BY seq DESC LIMIT ?")?;
        let rows=q.query_map([limit.min(1000)],|r|Ok(json!({
            "seq":r.get::<_,i64>(0)?, "unixTime":r.get::<_,i64>(1)?,"actor":r.get::<_,String>(2)?,
            "operation":r.get::<_,String>(3)?,"id":r.get::<_,String>(4)?,"revision":r.get::<_,i64>(5)?
        })))?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(json!({"rows":rows}))
    }
}
