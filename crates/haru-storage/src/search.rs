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
// Schema 10 pins analyzer v2. Future analyzer changes must bump the database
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
            return Err("Search changed. Refresh your results.".into());
        }
        let mut ids = self.select_matches(filter, Some((size + 1, offset)))?;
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
            return Err("Search changed. Refresh your results.".into());
        }
        Ok(serde_json::json!({"rows":ids,"version":version,"hasMore":more,"snippets":snippets}))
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
        let mut streams = Vec::new();
        if query.is_empty() {
            sources.push("SELECT n,0 FROM search_ids");
        } else {
            if query.chars().count() >= 3 && !query.contains('\0') {
                let scope = if title_only { "title : " } else { "" };
                args.push(format!(r#"{scope}"{}""#, query.replace('"', r#""""#)).into());
                streams.push("SELECT rowid AS n FROM search_text WHERE search_text MATCH ?");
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
                streams.push("SELECT rowid AS n FROM search_terms WHERE search_terms MATCH ?");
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
        // A merge of rowid-ordered FTS streams can stop at the page boundary.
        // Above 2048 unique candidates, avoid computing BM25 for the whole corpus.
        if let Some((size, offset)) = page.filter(|_| {
            conditions.len() == 1 && sources.len() == streams.len() && !streams.is_empty()
        }) {
            let sql = format!("{} ORDER BY n DESC", streams.join(" UNION "));
            let broad = self.db.query_row(
                &format!("SELECT EXISTS(SELECT 1 FROM ({sql} LIMIT 1 OFFSET 2048))"),
                rusqlite::params_from_iter(&args),
                |r| r.get::<_, bool>(0),
            )?;
            if broad {
                args.push((size as i64).into());
                args.push((offset as i64).into());
                let mut stmt=self.db.prepare(&format!("WITH windowed AS MATERIALIZED ({sql} LIMIT ? OFFSET ?) SELECT d.id FROM windowed w JOIN search_ids d ON d.n=w.n ORDER BY w.n DESC"))?;
                let rows = stmt
                    .query_map(rusqlite::params_from_iter(args), |r| r.get(0))?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                return Ok(rows);
            }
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
        let limit = if let Some((size, offset)) = page {
            args.push((size as i64).into());
            args.push((offset as i64).into());
            "LIMIT ? OFFSET ?"
        } else {
            ""
        };
        let mut statement = self.db.prepare(&format!(
            "WITH candidates(n,score) AS ({})
             SELECT d.id FROM candidates c JOIN search_ids d ON d.n=c.n
             {text_join} {join}
             WHERE {} GROUP BY d.n ORDER BY min(c.score),d.n {limit}",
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
        super::benchmark(|line| eprintln!("{line}"))
    }
}

#[cfg(any(test, feature = "search-bench"))]
fn benchmark(mut output: impl FnMut(String)) -> Result<()> {
    use haru_model::Domain;
    use serde_json::json;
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
        let row = json!({"id":i.to_string(),"title":format!("Note {i}"),"body":format!("{topic} meeting {i}")});
        tx.prepare_cached("INSERT INTO notes(id,revision,data) VALUES(?,1,?)")?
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
        let filter = json!({"text":q,"pageSize":50});
        for _ in 0..20 {
            let start = Instant::now();
            let page = store.search_page(&filter)?;
            assert_eq!(page["rows"].as_array().unwrap().len(), size.min(50));
            assert_eq!(page["snippets"].as_object().unwrap().len(), size.min(50));
            times.push(start.elapsed());
        }
        times.sort();
        output(format!("{q} hits={size} page=50 p95={:?}", times[18]));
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
        assert_eq!(store.select_matches(&q, Some((2, 0)))?, ["2100", "2099"]);
        assert_eq!(store.select_matches(&q, Some((50, 2098)))?, ["2", "1"]);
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
