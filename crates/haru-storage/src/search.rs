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
        update_exact(tx, &serde_json::from_str(&r?)?)?;
    }
    Ok(())
}
// Schema 9 pins analyzer v1. Future analyzer changes must bump the database
// version too so an older writer cannot leave a partially updated index.
pub(crate) fn migrate(tx: &Transaction) -> Result<()> {
    tx.execute_batch(
        "DROP TABLE IF EXISTS search_vocab;
        DROP TABLE IF EXISTS search_terms;
        CREATE VIRTUAL TABLE search_terms USING fts5(t,b,tokenize='ascii',prefix='4 5');
        CREATE VIRTUAL TABLE search_vocab USING fts5vocab(search_terms,'row');",
    )?;
    let mut read = tx.prepare("SELECT rowid,title,body FROM search_text")?;
    let mut rows = read.query([])?;
    while let Some(row) = rows.next()? {
        write_terms(
            tx,
            row.get(0)?,
            &row.get::<_, String>(1)?,
            &row.get::<_, String>(2)?,
        )?;
    }
    Ok(())
}
fn write_terms(tx: &Transaction, id: i64, title: &str, body: &str) -> Result<()> {
    tx.prepare_cached("INSERT OR REPLACE INTO search_terms(rowid,t,b) VALUES(?,?,?)")?
        .execute(params![
            id,
            haru_search::index(title),
            haru_search::index(body)
        ])?;
    Ok(())
}
pub(crate) fn update(tx: &Transaction, row: &Value) -> Result<()> {
    if let Some((id, title, body)) = update_exact(tx, row)? {
        write_terms(tx, id, &title, &body)?;
    }
    Ok(())
}
fn update_exact(tx: &Transaction, row: &Value) -> Result<Option<(i64, String, String)>> {
    if row.get("kind").is_some() {
        return Ok(None);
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
    let n: i64 = tx.query_row(
        "SELECT n FROM search_ids WHERE id=?",
        [row["id"].as_str()],
        |r| r.get(0),
    )?;
    tx.execute(
        "INSERT OR REPLACE INTO search_text(rowid,title,body) VALUES(?,?,?)",
        params![n, title, body],
    )?;
    Ok(Some((n, title, body)))
}
impl Store {
    fn lexical_query(&self, q: &str) -> Result<Option<String>> {
        let Some(key) = haru_search::fuzzy_key(q) else {
            return Ok(haru_search::lexical(q));
        };
        let prefix = &key[..key.char_indices().nth(2).unwrap().0];
        let mut stmt = self
            .db
            .prepare("SELECT term FROM search_vocab WHERE term>=? AND term<? LIMIT 256")?;
        let mut terms = Vec::new();
        for term in stmt.query_map(params![prefix, format!("{prefix}{}", char::MAX)], |r| {
            r.get::<_, String>(0)
        })? {
            let term = term?;
            if haru_search::near(&key, &term) {
                terms.push(format!(r#""{term}""#));
                if terms.len() == 16 {
                    break;
                }
            }
        }
        Ok((!terms.is_empty()).then(|| terms.join(" OR ")))
    }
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
        let raw = filter["text"].as_str().unwrap_or_default();
        let phrase = haru_search::phrase(raw);
        let query = normalize(phrase.unwrap_or(raw));
        let title_only = filter["titleOnly"] == true;
        let mut args: Vec<rusqlite::types::Value> = Vec::new();
        let mut sources = Vec::new();
        if query.is_empty() {
            sources.push("SELECT n,0 FROM search_ids");
        } else {
            if query.chars().count() >= 3 && !query.contains('\0') {
                let scope = if title_only { "title : " } else { "" };
                args.push(format!(r#"{scope}"{}""#, query.replace('"', r#""""#)).into());
                sources.push("SELECT rowid, -1 + rank FROM search_text WHERE search_text MATCH ? AND rank MATCH 'bm25(6.0,1.0)'");
            } else if phrase.is_some() || !haru_search::short_cjk(&query) {
                args.push(query.clone().into());
                if title_only {
                    sources.push("SELECT rowid,-1 FROM search_text WHERE instr(title,?)>0");
                } else {
                    args.push(query.clone().into());
                    sources.push("SELECT rowid,-1 FROM search_text WHERE instr(title,?)>0 OR instr(body,?)>0");
                }
            }
            if let Some(terms) = if phrase.is_none() {
                self.lexical_query(&query)?
            } else {
                None
            } {
                args.push(
                    if title_only {
                        format!("t : ({terms})")
                    } else {
                        terms
                    }
                    .into(),
                );
                sources.push("SELECT rowid,rank FROM search_terms WHERE search_terms MATCH ? AND rank MATCH 'bm25(6.0,1.0)'");
            }
        }
        if sources.is_empty() {
            return Ok(vec![]);
        }
        let mut conditions = vec!["1"];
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
        let text_join = if filter["filesOnly"] == true {
            "JOIN search_text ON search_text.rowid=d.n"
        } else {
            ""
        };
        let mut statement = self.db.prepare(&format!(
            "WITH candidates(n,score) AS ({})
             SELECT d.id FROM candidates c JOIN search_ids d ON d.n=c.n
             {text_join} {join}
             WHERE {} GROUP BY d.n ORDER BY min(c.score),d.n",
            sources.join(" UNION ALL "),
            conditions.join(" AND ")
        ))?;
        let ids = statement
            .query_map(rusqlite::params_from_iter(args), |r| r.get(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(ids)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use haru_model::Domain;
    use serde_json::json;

    #[test]
    fn retry_backfill() -> Result<()> {
        let mut db = Store::open(":memory:", Domain::Notes)?.db;
        db.execute_batch(
            "DROP TABLE search_vocab; DROP TABLE search_terms;
            PRAGMA user_version=8;
            INSERT INTO search_ids VALUES(91,'old');
            INSERT INTO search_text(rowid,title,body) VALUES(91,'서울','학교');",
        )?;
        let tx = db.transaction()?;
        migrate(&tx)?;
        tx.rollback()?;
        let store = Store::from_connection(db, Domain::Notes)?;
        assert_eq!(store.search("ㅅㅇ")?, ["old"]);
        assert_eq!(store.search("학교")?, ["old"]);
        assert!(store.search("서울학교")?.is_empty());
        Ok(())
    }

    #[test]
    fn multilingual_retrieval() -> Result<()> {
        for domain in [Domain::Notes, Domain::Journal, Domain::Tasks] {
            let mut store = Store::open(":memory:", domain)?;
            let tx = store.db.transaction()?;
            update(
                &tx,
                &json!({"id":"a","title":"","body":"서울 대학교에서 Café カタカナ 開発 보고서 résumé"}),
            )?;
            update(
                &tx,
                &json!({"id":"b","title":"보고서","body":"another meeting"}),
            )?;
            tx.commit()?;
            for q in [
                "서울대학교",
                "ㅅㅇㄷ",
                "서울",
                "학",
                "cafe",
                "かた",
                "開",
                "resume",
                "보고 서울",
                "ＣＡＦＥ",
            ] {
                assert_eq!(store.search(q)?, ["a"], "{q}");
            }
            assert_eq!(store.search("보고서")?, ["b", "a"]);
            assert!(store.search(r#""서울대학교""#)?.is_empty());
            assert_eq!(store.search(r#""서울 대학교""#)?, ["a"]);
            assert_eq!(store.search("meetign~")?, ["b"]);
            if domain != Domain::Journal {
                assert_eq!(
                    store.filtered(&json!({"text":"보고","titleOnly":true}))?,
                    ["b"]
                );
            }
            for q in ["*", "\" OR \"", "title:보고", "ㅅㅅ"] {
                assert!(store.search(q)?.is_empty())
            }
            let tx = store.db.transaction()?;
            update(&tx, &json!({"id":"a","title":"","body":"changed"}))?;
            tx.commit()?;
            assert!(store.search("ㅅㅇㄷ")?.is_empty());
            assert_eq!(store.search("changed")?, ["a"]);
        }
        Ok(())
    }

    #[test]
    #[ignore = "synthetic search latency, run explicitly"]
    fn search_latency() -> Result<()> {
        use std::time::Instant;
        let mut store = Store::open(":memory:", Domain::Notes)?;
        let count: usize = std::env::var("HARU_SEARCH_ROWS")
            .ok()
            .and_then(|n| n.parse().ok())
            .unwrap_or(100_000);
        let started = Instant::now();
        let tx = store.db.transaction()?;
        for i in 0..count {
            let topic = if i % 100 == 0 {
                "서울 대학교 Café 카페 カタカナ"
            } else {
                "부산 기록 東京 archive"
            };
            update(
                &tx,
                &json!({"id":i.to_string(),"title":format!("Note {i}"),"body":format!("{topic} meeting {i}")}),
            )?;
        }
        tx.commit()?;
        let bytes: i64 = store.db.query_row(
            "SELECT page_count*page_size FROM pragma_page_count,pragma_page_size",
            [],
            |r| r.get(0),
        )?;
        eprintln!(
            "{count} rows, {bytes} SQLite bytes, build {:?}",
            started.elapsed()
        );
        for q in ["서울", "ㅅㅇㄷ", "cafe", "かた", "meeting"] {
            let size = store.search(q)?.len();
            assert_eq!(
                size,
                if q == "meeting" {
                    count
                } else {
                    count.div_ceil(100)
                }
            );
            let mut times = Vec::new();
            for _ in 0..40 {
                let start = Instant::now();
                assert_eq!(store.search(q)?.len(), size);
                times.push(start.elapsed());
            }
            times.sort();
            eprintln!("{q} hits={size} p95={:?}", times[37]);
        }
        Ok(())
    }
}
