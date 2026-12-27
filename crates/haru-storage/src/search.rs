//! Per-domain derived index. No Journal text enters the integration database.
use crate::Store;
use haru_model::writing::normalize;
use haru_model::Result;
use rusqlite::{params, OptionalExtension, Transaction};
use serde_json::Value;
pub(crate) fn build(tx: &Transaction, table: &str) -> Result<()> {
    tx.execute_batch("CREATE TABLE search_ids(n INTEGER PRIMARY KEY,id TEXT UNIQUE NOT NULL); CREATE VIRTUAL TABLE search_text USING fts5(title,body,tokenize='trigram case_sensitive 1');")?;
    let mut q = tx.prepare(&format!("SELECT data FROM {table}"))?;
    for r in q.query_map([], |r| r.get::<_, String>(0))? {
        update(tx, &serde_json::from_str(&r?)?)?;
    }
    Ok(())
}
pub(crate) fn update(tx: &Transaction, row: &Value) -> Result<()> {
    if row.get("kind").is_some() {
        return Ok(());
    }
    let title = haru_model::notes::title_index(row);
    let source = row["body"].as_str().ok_or("Missing body")?;
    let mut body = normalize(source);
    for key in crate::media::references(source).collect::<std::collections::BTreeSet<_>>() {
        if let Some(text) = tx
            .query_row("SELECT content FROM recognized WHERE file=?", [key], |r| {
                r.get::<_, String>(0)
            })
            .optional()?
        {
            body.push('\n');
            body.push_str(&normalize(&text));
        }
    }
    tx.execute(
        "INSERT OR IGNORE INTO search_ids(id) VALUES(?)",
        [row["id"].as_str()],
    )?;
    tx.execute("INSERT OR REPLACE INTO search_text(rowid,title,body) SELECT n,?2,?3 FROM search_ids WHERE id=?1",
        params![row["id"].as_str(),title,body])?;
    Ok(())
}
impl Store {
    pub fn recognized(&self, key: &str) -> Result<Option<String>> {
        Ok(self
            .db
            .query_row("SELECT content FROM recognized WHERE file=?", [key], |r| {
                r.get(0)
            })
            .optional()?)
    }
    pub fn recognize(&mut self, key: &str, content: &str) -> Result<()> {
        if content.len() > 2 * 1024 * 1024 {
            return Err("Recognized text exceeds 2 MiB".into());
        }
        let tx = self
            .db
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if !tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM media WHERE id=?)",
            [key],
            |r| r.get::<_, bool>(0),
        )? {
            return Err("Attachment unavailable".into());
        }
        if content.is_empty() {
            tx.execute("DELETE FROM recognized WHERE file=?", [key])?;
        } else {
            tx.execute(
                "INSERT OR REPLACE INTO recognized VALUES(?,?)",
                params![key, content],
            )?;
        }
        {
            let mut stmt = tx.prepare(&format!(
                "SELECT data FROM {} WHERE instr(json_extract(data,'$.body'),?)>0",
                self.table
            ))?;
            for item in
                stmt.query_map([format!("](haru-file:{key})")], |r| r.get::<_, String>(0))?
            {
                update(&tx, &serde_json::from_str(&item?)?)?;
            }
        }
        if let Some(origin) = &self.automation {
            origin.record(&tx, key, 0)?;
        }
        tx.commit()?;
        Ok(())
    }
    pub fn search(&self, needle: &str) -> Result<Vec<String>> {
        if needle.is_empty() {
            return Ok(Vec::new());
        }
        self.filtered(&serde_json::json!({"text":needle}))
    }
    pub fn filtered(&self, filter: &Value) -> Result<Vec<String>> {
        use haru_model::Domain;
        haru_model::filters::validate(self.domain, filter)?;
        let mut query = normalize(filter["text"].as_str().unwrap_or_default());
        let title_only = filter["titleOnly"] == true;
        let condition = if query.is_empty() {
            "?1=''"
        } else if query.chars().take(3).count() == 3 && !query.contains('\0') {
            query = format!(
                "{}\"{}\"",
                if title_only { "title : " } else { "" },
                query.replace('"', "\"\"")
            );
            "search_text MATCH ?1"
        } else if title_only {
            "instr(title,?1)>0"
        } else {
            "(instr(title,?1)>0 OR instr(body,?1)>0)"
        };
        let mut conditions = vec![condition];
        if filter["starred"] == true {
            conditions.push(if self.domain == Domain::Journal {
                "json_extract(e.data,'$.favorite')=1"
            } else {
                "json_extract(e.data,'$.pinned')=1"
            });
        }
        if filter["filesOnly"] == true {
            conditions.push("instr(body,'](haru-file:u1-')>0")
        }
        let date = if self.domain == Domain::Journal {
            "$.date"
        } else {
            "$.modified"
        };
        let mut args = vec![rusqlite::types::Value::Text(query)];
        if let Some(n) = filter["start"].as_f64() {
            conditions.push("json_extract(e.data,?)>=?");
            args.push(date.to_string().into());
            args.push(n.into());
        }
        if let Some(n) = filter["end"].as_f64() {
            conditions.push("json_extract(e.data,?)<?");
            args.push(date.to_string().into());
            args.push(n.into());
        }
        // UNION deduplicates reachable IDs even if concurrent moves formed a cycle.
        let nested = filter["descendants"] == true;
        let tree=format!("WITH RECURSIVE subtree(id) AS (SELECT ? UNION SELECT g.id FROM {} g JOIN subtree s ON json_extract(g.data,'$.parentID')=s.id WHERE json_extract(g.data,'$.kind') IS NOT NULL) SELECT id FROM subtree",self.table);
        let tag_match =
            format!("EXISTS(SELECT 1 FROM json_each(e.data,'$.tagIDs') WHERE value IN ({tree}))");
        let group_match=format!("coalesce(json_extract(e.data,'$.collectionID'),'legacy:' || json_extract(e.data,?)) IN ({tree})");
        if let Some(tag) = filter["tag"].as_str() {
            conditions.push(if nested {
                &tag_match
            } else {
                "EXISTS(SELECT 1 FROM json_each(e.data,'$.tagIDs') WHERE value=?)"
            });
            args.push(tag.to_owned().into());
        }
        if let Some(id) = filter["collection"].as_str() {
            conditions.push(if nested{&group_match}else{"coalesce(json_extract(e.data,'$.collectionID'),'legacy:' || json_extract(e.data,?))=?"});
            args.push(format!("$.{}", haru_model::organization::primary(self.domain)).into());
            args.push(id.to_owned().into());
        }
        let join = if conditions.len() > 1 {
            format!("JOIN {} e ON e.id=d.id", self.table)
        } else {
            String::new()
        };
        let mut statement=self.db.prepare(&format!("SELECT d.id FROM search_text JOIN search_ids d ON d.n=search_text.rowid {join} WHERE {}",conditions.join(" AND ")))?;
        let ids = statement
            .query_map(rusqlite::params_from_iter(args), |r| r.get(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(ids)
    }
}
