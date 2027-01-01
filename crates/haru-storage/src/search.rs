//! Per-domain derived index. No Journal text enters the integration database.
use crate::Store;
use haru_model::writing::normalize;
use haru_model::Result;
use rusqlite::{params, OptionalExtension, Transaction};
use serde_json::Value;
// Keep one ranked window per connection. No document text or excerpts are
// retained. A write through this handle or any other handle invalidates it.
pub(crate) struct Ranking {
    changes: (u64, i64),
    filter: Value,
    ids: Vec<String>,
    offset: u64,
}

pub(crate) fn build(tx: &Transaction, table: &str) -> Result<()> {
    tx.execute_batch("CREATE TABLE search_ids(n INTEGER PRIMARY KEY,id TEXT UNIQUE NOT NULL); CREATE VIRTUAL TABLE search_text USING fts5(title,body,tokenize='trigram case_sensitive 1');")?;
    let mut q = tx.prepare(&format!("SELECT data FROM {table}"))?;
    for r in q.query_map([], |r| r.get::<_, String>(0))? {
        update_exact(tx, &serde_json::from_str(&r?)?)?;
    }
    Ok(())
}
// Schema 11 pins analyzer v3. Future analyzer changes must bump the database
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
pub(crate) fn update_exact(tx: &Transaction, row: &Value) -> Result<Option<(i64, String, String)>> {
    if row.get("kind").is_some() {
        return Ok(None);
    }
    if row["purged"] == true {
        if let Some(n) = tx
            .query_row(
                "SELECT n FROM search_ids WHERE id=?",
                [row["id"].as_str()],
                |r| r.get::<_, i64>(0),
            )
            .optional()?
        {
            tx.execute("DELETE FROM search_text WHERE rowid=?", [n])?;
            tx.execute("DELETE FROM search_terms WHERE rowid=?", [n])?;
        }
        return Ok(None);
    }
    let title = haru_model::notes::title_index(row);
    let source = row["body"].as_str().ok_or("Missing body")?;
    let mut body = normalize(source);
    if let Some(attachments) = row["attachments"].as_object() {
        for att in attachments.values() {
            if let Some(name) = att["name"].as_str() {
                body.push('\n');
                body.push_str(&normalize(name));
            }
            if let Some(transcript) = att["transcript"].as_str().filter(|s| !s.is_empty()) {
                body.push('\n');
                body.push_str(&normalize(transcript));
            }
        }
    }
    for key in crate::media::references(source)
        .chain(haru_model::attachments::blob_keys(row))
        .collect::<std::collections::BTreeSet<_>>()
    {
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
    let inserted = tx.execute(
        "INSERT OR IGNORE INTO search_ids(id) VALUES(?)",
        [row["id"].as_str()],
    )?;
    let n: i64 = tx.query_row(
        "SELECT n FROM search_ids WHERE id=?",
        [row["id"].as_str()],
        |r| r.get(0),
    )?;
    // Completion, ordering and other metadata edits often leave both index
    // inputs untouched. Compare the full normalized projection, including
    // transcripts and OCR, before invoking any language analyzer. During
    // schema creation every ID is new and search_terms does not exist yet.
    if inserted == 0
        && tx
            .prepare_cached(
                "SELECT EXISTS(SELECT 1 FROM search_text
             WHERE rowid=?1 AND title=?2 AND body=?3
             AND EXISTS(SELECT 1 FROM search_terms WHERE rowid=?1))",
            )?
            .query_row(params![n, title, body], |r| r.get::<_, bool>(0))?
    {
        return Ok(None);
    }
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
                "SELECT data FROM {} WHERE instr(json_extract(data,'$.body'),?)>0 OR instr(coalesce(json_extract(data,'$.attachments'),''),?)>0",
                self.table
            ))?;
            for item in stmt.query_map(params![format!("](haru-file:{key})"), key], |r| {
                r.get::<_, String>(0)
            })? {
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
        self.select_matches(filter, None)
    }

    pub fn search_page(&self, filter: &Value) -> Result<Value> {
        let version = self.version()?;
        let offset = filter["pageOffset"].as_u64().unwrap_or(0);
        let size = filter["pageSize"]
            .as_u64()
            .ok_or("Missing search page size")?;
        if !(1..=100).contains(&size)
            || offset > i64::MAX as u64
            || (offset > 0 && filter["pageVersion"].as_i64() != Some(version))
        {
            return Err(haru_model::Error::Conflict(
                "Search changed. Refresh your results.",
            ));
        }
        let mut ids = self.ranked_window(filter, size + 1, offset)?;
        let more = ids.len() > size as usize;
        ids.truncate(size as usize);
        let query = filter["text"].as_str().unwrap_or_default();
        let mut snippets = serde_json::Map::new();
        let mut read=self.db.prepare(&format!("SELECT e.data,s.body FROM {} e JOIN search_ids d ON d.id=e.id JOIN search_text s ON s.rowid=d.n WHERE e.id=?",self.table))?;
        for id in &ids {
            let Some((data, indexed)) = read
                .query_row([id], |r| {
                    Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
                })
                .optional()?
            else {
                continue;
            };
            let row: Value = serde_json::from_str(&data)?;
            let body = row["body"].as_str().unwrap_or_default();
            let title = row["title"].as_str().unwrap_or_default();
            let exact = normalize(body);
            let ocr = indexed.strip_prefix(&exact).unwrap_or_default();
            let fields = if filter["titleOnly"] == true {
                vec![title]
            } else {
                vec![body, title, ocr]
            };
            for field in fields {
                if let Some((text, start, len)) = haru_search::snippet(field, query) {
                    snippets.insert(
                        id.clone(),
                        serde_json::json!({"text":text,"start":start,"length":len}),
                    );
                    break;
                }
            }
        }
        if version != self.version()? {
            return Err(haru_model::Error::Conflict(
                "Search changed. Refresh your results.",
            ));
        }
        Ok(serde_json::json!({"rows":ids,"version":version,"hasMore":more,"snippets":snippets}))
    }

    fn ranked_window(&self, filter: &Value, size: u64, offset: u64) -> Result<Vec<String>> {
        let mut criteria = filter.clone();
        let fields = criteria.as_object_mut().ok_or("Invalid filter")?;
        for key in ["pageOffset", "pageSize", "pageVersion"] {
            fields.remove(key);
        }
        let stamp = || -> Result<(u64, i64)> {
            Ok((
                self.db.total_changes(),
                self.db
                    .query_row("PRAGMA data_version", [], |row| row.get(0))?,
            ))
        };
        let changes = stamp()?;
        const WINDOW: u64 = 1024;
        if let Some(cache) = self.ranked.borrow().as_ref() {
            if cache.changes == changes && cache.filter == criteria && offset >= cache.offset {
                let start = (offset - cache.offset) as usize;
                if start.saturating_add(size as usize) <= cache.ids.len()
                    || cache.ids.len() < WINDOW as usize
                {
                    return Ok(cache
                        .ids
                        .iter()
                        .skip(start)
                        .take(size as usize)
                        .cloned()
                        .collect());
                }
            }
        }
        let ids = self.select_matches(&criteria, Some((WINDOW, offset)))?;
        if stamp()? != changes {
            return Err(haru_model::Error::Conflict(
                "Search changed. Refresh your results.",
            ));
        }
        let page = ids.iter().take(size as usize).cloned().collect();
        *self.ranked.borrow_mut() = Some(Ranking {
            changes,
            filter: criteria,
            ids,
            offset,
        });
        Ok(page)
    }

    // A single ASCII word expands to a word prefix and zero or more stems.
    // If each exact token occurs in at least half the library, the prefix
    // does too. FTS5 floors these IDFs at 1e-6. Each BM25 contribution is
    // bounded by (k1+1)*IDF, so even 32 alternatives cannot beat the
    // literal bonus. Reject any unfamiliar expression or column restriction.
    fn literal_dominates(&self, expression: &str) -> Result<bool> {
        let Some(parts) = expression
            .strip_prefix('(')
            .and_then(|s| s.strip_suffix(')'))
        else {
            return Ok(false);
        };
        // Every indexed row receives a positive search_ids.n. Gaps can
        // overestimate the corpus size, which only disables this shortcut.
        let max_id: i64 =
            self.db
                .query_row("SELECT coalesce(max(n),0) FROM search_ids", [], |r| {
                    r.get(0)
                })?;
        if max_id < 1024 {
            return Ok(false);
        }
        let skip = (max_id - 1) / 2;
        // Stop each posting cursor as soon as the lower bound is proven.
        let mut lookup = self.db.prepare_cached(
            "SELECT 1 FROM search_terms WHERE search_terms MATCH ? LIMIT 1 OFFSET ?",
        )?;
        for (i, part) in parts.split(" OR ").enumerate() {
            let term = part.strip_suffix('*').unwrap_or(part);
            let Some(term) = term.strip_prefix('"').and_then(|s| s.strip_suffix('"')) else {
                return Ok(false);
            };
            if i >= 32 || term.is_empty() || !term.bytes().all(|b| b.is_ascii_alphanumeric()) {
                return Ok(false);
            }
            if !lookup.exists(params![format!(r#""{term}""#), skip])? {
                return Ok(false);
            }
        }
        Ok(true)
    }

    fn select_matches(&self, filter: &Value, page: Option<(u64, u64)>) -> Result<Vec<String>> {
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
        for id in self.reference_matches(&query)? {
            args.push(id.into());
            sources.push("SELECT n,-1000000 FROM search_ids WHERE id=?");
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
            conditions.push("(instr(body,'](haru-file:u1-')>0 OR (json_type(e.data,'$.attachments')='object' AND EXISTS(SELECT 1 FROM json_each(e.data,'$.attachments'))))")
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
        if let Some((size, offset)) = page {
            if conditions.len() == 1
                && !title_only
                && sources.len() == 2
                && query.len() >= 3
                && query.bytes().all(|b| b.is_ascii_alphabetic())
                && matches!(&args[1], rusqlite::types::Value::Text(terms) if self.literal_dominates(terms)?)
            {
                let mut stmt = self.db.prepare(
                    "SELECT d.id FROM (SELECT rowid AS n,-1+rank AS score FROM search_text
                     WHERE search_text MATCH ? AND rank MATCH 'bm25(6.0,1.0)'
                     ORDER BY score,n LIMIT ? OFFSET ?) r JOIN search_ids d ON d.n=r.n
                     ORDER BY r.score,r.n",
                )?;
                let ids = stmt
                    .query_map(params![args[0], size as i64, offset as i64], |r| r.get(0))?
                    .collect::<rusqlite::Result<Vec<String>>>()?;
                if ids.len() == size as usize {
                    return Ok(ids);
                }
                // A short literal page may need extra lexical matches.
            }
        }
        let limit = if let Some((size, offset)) = page {
            args.push((size as i64).into());
            args.push((offset as i64).into());
            "LIMIT ? OFFSET ?"
        } else {
            ""
        };
        // Every source emits at most one score per rowid. A row beyond K
        // within its best source already has K distinct rows ahead of it
        // globally. Prune before joining IDs, but never before SQL filters.
        let candidates = match page {
            Some((size, offset)) if conditions.len() == 1 => {
                let k = offset.saturating_add(size).min(i64::MAX as u64);
                sources
                    .iter()
                    .map(|source| format!("SELECT * FROM ({source} ORDER BY 2,1 LIMIT {k})"))
                    .collect::<Vec<_>>()
                    .join(" UNION ALL ")
            }
            _ => sources.join(" UNION ALL "),
        };
        let mut statement = self.db.prepare(&format!(
            "WITH candidates(n,score) AS ({})
             SELECT d.id FROM candidates c JOIN search_ids d ON d.n=c.n
             {text_join} {join}
             WHERE {} GROUP BY d.n ORDER BY min(c.score),d.n {limit}",
            candidates,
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
    fn completion_reuses_only_an_unchanged_complete_index() -> Result<()> {
        let mut store = Store::open(":memory:", Domain::Tasks)?;
        let tx = store.db.transaction()?;
        let mut task = json!({"id":"task","title":"meeting","body":"책을 읽었습니다."});
        update(&tx, &task)?;
        let writes = tx.total_changes();
        task["completed"] = json!(100);
        update(&tx, &task)?;
        assert_eq!(writes, tx.total_changes());
        tx.execute("DELETE FROM search_terms", [])?;
        update(&tx, &task)?;
        tx.commit()?;
        assert_eq!(store.search("읽다")?, ["task"]);
        let tx = store.db.transaction()?;
        task["body"] = json!("서울에서 공부했습니다.");
        update(&tx, &task)?;
        task["title"] = json!("weekly");
        update(&tx, &task)?;
        task["attachments"] = json!({"voice":{"transcript":"microphone"}});
        update(&tx, &task)?;
        tx.commit()?;
        for term in ["공부하다", "weekly", "microphone"] {
            assert_eq!(store.search(term)?, ["task"]);
        }
        for term in ["읽다", "meeting"] {
            assert!(store.search(term)?.is_empty());
        }
        Ok(())
    }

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
    fn upgrade_v10() -> Result<()> {
        for domain in [Domain::Notes, Domain::Journal, Domain::Tasks] {
            let db = Store::open(":memory:", domain)?.db;
            db.execute_batch(
                "PRAGMA user_version=10;
                INSERT INTO search_ids VALUES(92,'v10');
                INSERT INTO search_text(rowid,title,body) VALUES(92,'Straße','서울 대학교에서');",
            )?;
            let store = Store::from_connection(db, domain)?;
            for query in ["STRASSE", "서울대학교", "ㅅㅇㄷ"] {
                assert_eq!(store.search(query)?, ["v10"], "{domain:?} {query}");
            }
            assert_eq!(
                store
                    .db
                    .pragma_query_value(None, "user_version", |row| row.get::<_, i64>(0))?,
                crate::database::SCHEMA_VERSION
            );
            let reopened = Store::from_connection(store.db, domain)?;
            assert_eq!(reopened.search("ㅅㅇㄷ")?, ["v10"]);
        }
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
        super::benchmark(|line| eprintln!("{line}"))
    }
}

#[cfg(any(test, feature = "search-bench"))]
fn benchmark(mut output: impl FnMut(String)) -> Result<()> {
    use haru_model::Domain;
    use serde_json::json;
    use std::time::Instant;
    for domain in [Domain::Notes, Domain::Tasks, Domain::Journal] {
        let scratch = tempfile::tempdir().unwrap();
        let path = scratch.path();
        let file = path.join("library.sqlite");
        let file = file.to_str().ok_or("Invalid benchmark directory")?;
        let mut key = [0u8; 32];
        key[..16].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
        key[16..].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
        let mut store = Store::open_encrypted(file, domain, &key)?;
        let table = store.table;
        output(format!("{} SQLCipher", domain.name()));
        let count: usize = std::env::var("HARU_SEARCH_ROWS")
            .ok()
            .and_then(|n| n.parse().ok())
            .unwrap_or(100_000);
        let started = Instant::now();
        let tx = store.db.transaction()?;
        let insert = format!("INSERT INTO {table}(id,revision,data) VALUES(?,1,?)");
        for i in 0..count {
            let topic = if i % 100 == 0 {
                "서울 대학교 Café 카페 カタカナ"
            } else {
                "부산 기록 東京 archive"
            };
            let row = json!({"id":i.to_string(),"title":if domain==Domain::Journal {String::new()}else{format!("Item {i}")},"body":format!("{topic} meeting {i}")});
            tx.prepare_cached(&insert)?
                .execute(params![i.to_string(), row.to_string()])?;
            update(&tx, &row)?;
        }
        tx.commit()?;
        let bytes: i64 = store.db.query_row(
            "SELECT page_count*page_size FROM pragma_page_count,pragma_page_size",
            [],
            |r| r.get(0),
        )?;
        output(format!(
            "{count} rows, {bytes} SQLite bytes, build {:?}",
            started.elapsed()
        ));
        drop(store);
        use std::io::Read;
        let mut header = [0; 16];
        std::fs::File::open(file)?.read_exact(&mut header)?;
        assert_ne!(&header, b"SQLite format 3\0");
        let store = Store::open_encrypted(file, domain, &key)?;
        assert!(store.accepts_key(Some(&key)));
        for q in ["서울", "ㅅㅇㄷ", "cafe", "かた", "meeting"] {
            let size = if q == "meeting" {
                count
            } else {
                count.div_ceil(100)
            };
            let mut times = Vec::new();
            let filter = json!({"text":q,"pageSize":50});
            let cold = Instant::now();
            let first = store.search_page(&filter)?;
            let cold = cold.elapsed();
            assert_eq!(first["hasMore"], size > 50);
            for _ in 0..20 {
                let start = Instant::now();
                let page = store.search_page(&filter)?;
                assert_eq!(page["rows"].as_array().unwrap().len(), size.min(50));
                assert_eq!(page["snippets"].as_object().unwrap().len(), size.min(50));
                times.push(start.elapsed());
            }
            times.sort();
            output(format!(
                "{q} hits={size} page=50 first={cold:?} warm_p95={:?}",
                times[18]
            ));
            let expected = store.search(q)?;
            assert_eq!(expected.len(), size);
            assert_eq!(first["rows"], json!(&expected[..size.min(50)]));
        }
        drop(store);
    }
    Ok(())
}

#[cfg(feature = "search-bench")]
#[no_mangle]
pub extern "C" fn haru_search_bench(output: extern "C" fn(*const std::ffi::c_char)) {
    let report = |line: String| {
        if let Ok(s) = std::ffi::CString::new(line) {
            output(s.as_ptr())
        }
    };
    match std::panic::catch_unwind(|| benchmark(report)) {
        Ok(Ok(())) => report("PASS".into()),
        Ok(Err(err)) => report(format!("FAIL {err}")),
        Err(_) => report("FAIL benchmark assertion".into()),
    }
}

#[cfg(test)]
mod advanced_search {
    use super::*;
    use haru_model::Domain;
    use serde_json::json;
    #[test]
    fn dictionary_queries() -> Result<()> {
        let mut store = Store::open(":memory:", Domain::Notes)?;
        let tx = store.db.transaction()?;
        for (id, body) in [
            ("ko", "서울대학교에서 공부했습니다. 책을 읽었습니다."),
            ("ja", "昨日りんごを食べました。"),
            ("zh", "臺灣電腦與漢語"),
            ("lat", "Running quickly. casas maisons Bücher"),
            ("ru", "книгами"),
        ] {
            update(&tx, &json!({"id":id,"title":"","body":body}))?;
        }
        tx.commit()?;
        for (query, id) in [
            ("서울대", "ko"),
            ("공부하다", "ko"),
            ("읽다", "ko"),
            ("食べる", "ja"),
            ("台湾电脑", "zh"),
            ("run", "lat"),
            ("maison", "lat"),
            ("Buch", "lat"),
            ("книга", "ru"),
        ] {
            assert_eq!(
                store.search(query)?,
                [id],
                "query {query}, terms {:?}",
                haru_search::lexical(query)
            );
        }
        Ok(())
    }
    #[test]
    fn broad_search_keeps_tail_and_deduplicates() -> Result<()> {
        let mut store = Store::open(":memory:", Domain::Notes)?;
        let tx = store.db.transaction()?;
        tx.execute_batch(
            "WITH RECURSIVE seq(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM seq WHERE n<2100)
            INSERT INTO search_ids(n,id) SELECT n,CAST(n AS TEXT) FROM seq;
            INSERT INTO search_text(rowid,title,body) SELECT n,'','meeting' FROM search_ids;
            INSERT INTO search_terms(rowid,t,b) SELECT n,'','wmeeting' FROM search_ids;",
        )?;
        tx.commit()?;
        let q = json!({"text":"meeting"});
        assert!(!store.literal_dominates(&haru_search::lexical("meeting").unwrap())?);
        store.db.execute(
            "UPDATE search_terms SET b=?",
            [haru_search::index("meeting")],
        )?;
        assert!(store.literal_dominates(&haru_search::lexical("meeting").unwrap())?);

        assert_eq!(store.ranked_window(&q, 2, 0)?, ["1", "2"]);
        let tx = store.db.transaction()?;
        update(
            &tx,
            &json!({"id":"2057","title":"meeting","body":"meeting"}),
        )?;
        tx.commit()?;
        let reference = store.filtered(&q)?;
        assert_eq!(reference[0], "2057");
        let mut actual = Vec::new();
        for offset in (0..2100).step_by(50) {
            actual.extend(store.ranked_window(&q, 50, offset as u64)?)
        }
        assert_eq!(actual, reference);
        assert_eq!(
            store.ranked_window(&json!({"text":"meeting","titleOnly":true}), 50, 0)?,
            ["2057"]
        );
        Ok(())
    }

    #[test]
    fn ranked_window_observes_other_connections() -> Result<()> {
        let scratch = tempfile::tempdir().unwrap();
        let path = scratch.path();
        let file = path.join("test.sqlite");
        let file = file.to_str().unwrap();
        {
            let key = [7; 32];
            let reader = Store::open_encrypted(file, Domain::Notes, &key)?;
            let mut writer = Store::open_encrypted(file, Domain::Notes, &key)?;
            let filter = json!({"text":"meeting"});
            assert!(reader.ranked_window(&filter, 50, 0)?.is_empty());
            let tx = writer.db.transaction()?;
            update(&tx, &json!({"id":"new","body":"meeting"}))?;
            tx.commit()?;
            assert_eq!(reader.ranked_window(&filter, 50, 0)?, ["new"]);
        }
        Ok(())
    }

    #[test]
    fn paged_search() -> Result<()> {
        let mut store = Store::open(":memory:", Domain::Notes)?;
        let tx = store.db.transaction()?;
        for i in 0..5 {
            let row = json!({"id":format!("n{i}"),"title":"","body":"🙂 서울 대학교 연구실"});
            tx.execute(
                "INSERT INTO notes(id,revision,data) VALUES(?,1,?)",
                params![row["id"].as_str(), row.to_string()],
            )?;
            update(&tx, &row)?;
        }
        tx.commit()?;
        let mut query = json!({"text":"ㅅㅇㄷ","pageSize":2});
        let mut all = Vec::new();
        for offset in [0, 2, 4] {
            query["pageOffset"] = json!(offset);
            let page = store.search_page(&query)?;
            query["pageVersion"] = page["version"].clone();
            assert_eq!(page["hasMore"], offset < 4);
            for id in page["rows"].as_array().unwrap() {
                let hit = &page["snippets"][id.as_str().unwrap()];
                assert_eq!(hit["start"], 3);
                assert_eq!(hit["length"], 4);
                all.push(id.as_str().unwrap().to_string());
            }
        }
        assert_eq!(all, store.search("ㅅㅇㄷ")?);
        query["pageVersion"] = json!(-1);
        assert!(store.search_page(&query).is_err());
        Ok(())
    }
}
