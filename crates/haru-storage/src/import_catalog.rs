//! Rebuild paths and tags in a single capture transaction. Vendor strings
//! never become database identities. Ambiguous wiki links stay literal.
use haru_model::{field, writing::normalize, Domain, Result};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

pub fn decorate(domain: Domain, rows: &mut [Value], existing: &[Value]) -> Result<Vec<Value>> {
    let mut groups = Vec::new();
    let mut catalog = HashMap::new();
    for row in existing
        .iter()
        .filter(|r| matches!(r["kind"].as_str(), Some("folder" | "tag")))
    {
        let key = (
            field(row, "kind")?.to_owned(),
            row["parentID"].clone(),
            normalize(field(row, "name")?),
        );
        catalog.entry(key).or_insert_with(|| row["id"].clone());
    }
    let mut ensure = |kind: &str, parent: &Value, name: &str| -> Result<Value> {
        let name = name.trim();
        if name.is_empty() || name.chars().any(char::is_control) || name.len() > 1024 {
            return Err("Invalid imported collection name".into());
        }
        let key = (kind.to_string(), parent.clone(), normalize(name));
        if let Some(id) = catalog.get(&key) {
            return Ok(id.clone());
        }
        if groups.len() >= 5000 {
            return Err("Too many imported folders or tags".into());
        }
        let id = json!(format!(
            "group:{}",
            Uuid::new_v4().to_string().to_uppercase()
        ));
        groups.push(
            json!({"id":id,"kind":kind,"name":name,"parentID":parent,"revision":1,"body":""}),
        );
        catalog.insert(key, id.clone());
        Ok(id)
    };
    let mut targets: HashMap<String, Option<String>> = HashMap::new();
    for row in rows.iter_mut() {
        let data = row
            .as_object_mut()
            .unwrap()
            .remove("_import")
            .unwrap_or_default();
        if let Some(tags) = data["tags"].as_array() {
            let mut ids = vec![];
            for tag in tags
                .iter()
                .filter_map(|t| {
                    t.as_str()
                        .or_else(|| t["name"].as_str())
                        .or_else(|| t["Name"].as_str())
                })
                .filter(|s| !s.trim().is_empty())
            {
                let id = ensure("tag", &Value::Null, tag)?;
                if !ids.contains(&id) {
                    ids.push(id)
                }
            }
            if !ids.is_empty() {
                row["tagIDs"] = json!(ids)
            }
        }
        if domain != Domain::Notes {
            continue;
        }
        if let Some(relative) = data["relative"].as_str() {
            let mut path = relative.rsplitn(2, '/');
            let leaf = path.next().unwrap_or("");
            let title = leaf.rsplit_once('.').map_or(leaf, |x| x.0);
            if let Some(folder) = path.next() {
                let mut parent = Value::Null;
                for segment in folder.split('/') {
                    if matches!(segment, "." | "..") {
                        return Err("Invalid folder in import".into());
                    }
                    parent = ensure("folder", &parent, segment)?;
                }
                row["collectionID"] = parent;
                row["title"] = json!(title);
            }
            let id = field(row, "id")?;
            for key in [title, relative.rsplit_once('.').map_or(relative, |x| x.0)] {
                targets
                    .entry(normalize(key))
                    .and_modify(|e| {
                        if e.as_deref() != Some(id) {
                            *e = None
                        }
                    })
                    .or_insert_with(|| Some(id.into()));
            }
            row["_wiki"] = json!(relative.to_lowercase().ends_with(".md"));
        }
    }
    for row in rows.iter_mut() {
        if row.as_object_mut().unwrap().remove("_wiki") != Some(json!(true)) {
            continue;
        }
        let id = field(row, "id")?;
        let mut links = vec![];
        let mut seen = HashSet::new();
        let body = field(row, "body")?;
        let out = haru_model::markdown::rewrite(body, |link| {
            if !link.wiki || link.image || link.target.contains('#') {
                return Ok(None);
            }
            let key = link.target.trim().trim_end_matches(".md");
            let Some(Some(dest)) = targets.get(&normalize(key)) else {
                return Ok(None);
            };
            if dest == id {
                return Ok(None);
            }
            let label = body[link.range.clone()]
                .strip_suffix("]]")
                .and_then(|s| s.split_once('|'))
                .map_or(key, |(_, label)| label);
            if seen.insert(dest) {
                links.push(json!({"id":Uuid::new_v4().to_string().to_uppercase(),"relation":"related","source":{"domain":"Notes","id":id},"target":{"domain":"Notes","id":dest}}))
            }
            Ok(Some(format!("[{label}]({})", Domain::Notes.link(dest))))
        })?;
        row["links"] = json!(links);
        row["body"] = json!(out);
    }
    Ok(groups)
}

#[test]
fn imports_preserve_catalog_and_rollback() -> Result<()> {
    let mut db = crate::Store::open(":memory:", Domain::Notes)?;
    let batch = json!({"now":1,"data":json!([
        {"id":"one","title":"Books/One","relative":"Books/One.md","body":"`[[Two]]` [[Two|Next]]\n```\n[[Two]]\n```"},
        {"id":"two","title":"Books/Two","relative":"Books/Two.md","body":"다음"}
    ]).to_string()});
    let rows = db.capture(&batch)?;
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0]["title"], "One");
    assert_eq!(rows[0]["collectionID"], rows[1]["collectionID"]);
    assert!(rows[0]["body"]
        .as_str()
        .unwrap()
        .starts_with("`[[Two]]` [Next](haru-notes://note/two)"));
    assert_eq!(rows[0]["links"][0]["target"]["id"], "two");
    assert!(rows[0]["body"].as_str().unwrap().contains("[[Two]]"));
    assert_eq!(db.rows()?.len(), 3);
    let failed = json!({"now":2,"data":json!([{"id":"one","title":"repeat","relative":"Other/One.md","body":"oops"}]).to_string()});
    assert!(db.capture(&failed).is_err());
    assert_eq!(db.rows()?.len(), 3);
    let mut journal = crate::Store::open(":memory:", Domain::Journal)?;
    let body=json!({"entries":[{"creationDate":"2024-01-01T12:30:00Z","text":"First","tags":["하루","하루"],"location":{"placeName":"서울"}}]}).to_string();
    let entry = journal.capture(
        &json!({"now":1,"data":json!([{"format":"journalJSON","body":body}]).to_string()}),
    )?;
    assert_eq!(entry[0]["tagIDs"].as_array().unwrap().len(), 1);
    assert_eq!(entry[0]["place"], "서울");
    Ok(())
}

#[cfg(test)]
proptest::proptest! {
    #![proptest_config(proptest::test_runner::Config::with_cases(16))]
    #[test]
    fn rollback_and_history(body in "[한🙂a-z]{1,24}", title in "[A-Z]{1,12}") {
        let mut db = crate::Store::open(":memory:", Domain::Notes).unwrap();
        let first = json!({"id":"one","title":title,"body":body});
        let batch = |rows: Value| json!({"now":1,"data":rows.to_string()});
        db.capture(&batch(json!([first]))).unwrap();
        let before = db.rows().unwrap();
        let extra = json!({"id":"two","title":"Folder/Two","relative":"Folder/Two.md","body":body});
        assert!(db.capture(&batch(json!([extra, first]))).is_err());
        assert_eq!(db.rows().unwrap(), before);

        let mut row = db.get("one").unwrap();
        let revision = row["revision"].as_i64().unwrap();
        row["revision"] = json!(revision + 1);
        haru_model::rich::replace_plain_text(&mut row, "new content").unwrap();
        row["modified"] = json!(2);
        row["pinned"] = json!(true);
        db.save(&row).unwrap();
        let request = json!({"id":"one","version":revision,"revision":revision+1,"now":3});
        db.version_content(&request, true).unwrap();
        let restored = db.get("one").unwrap();
        assert_eq!(restored["body"], body);
        assert_eq!(restored["pinned"], true);
        assert!(db.version_content(&request, true).is_err());
    }

    #[test]
    fn private_journal_index(body in "[한🙂a-z]{1,24}") {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("index.sqlite");
        let journal = crate::Store::open(":memory:", Domain::Journal).unwrap();
        journal.index(path.to_str().unwrap(), Some(&json!({"id":"one","body":body}))).unwrap();
        assert!(!path.exists());
    }
}
