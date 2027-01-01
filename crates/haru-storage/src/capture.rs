//! Device-only staging. Nothing here is projected into search, backups or Loro.
use crate::Store;
use haru_model::{field, Result};
use rusqlite::{params, OptionalExtension};
use serde_json::{json, Value};

impl Store {
    pub fn drafts(&mut self, v: &Value) -> Result<Value> {
        let queue = field(v, "name")?;
        let private = self.domain == haru_model::Domain::Journal;
        match queue {
            "editing" | "inbox" | "composer" | "habitComposer" => (),
            "Notes" | "Journal" | "Tasks" if !private => (),
            _ => return Err("Invalid capture queue".into()),
        }
        let tx = self
            .db
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let result = match field(v, "command")? {
            "list" => {
                let mut stmt = tx.prepare("SELECT id,revision,preview FROM capture_drafts WHERE queue=? ORDER BY rowid DESC")?;
                let rows = stmt.query_map([queue], |r| Ok(json!({"id":r.get::<_,String>(0)?,"revision":r.get::<_,i64>(1)?,"preview":r.get::<_,String>(2)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
                json!({"rows":rows})
            }
            command => {
                let id = field(v, "id")?;
                uuid::Uuid::parse_str(id)?;
                let rev = v["revision"].as_i64().ok_or("Missing draft revision")?;
                match command {
                    "read" => {
                        let data: String = tx.query_row(
                            "SELECT data FROM capture_drafts WHERE id=? AND queue=? AND revision=?",
                            params![id, queue, rev],
                            |r| r.get(0),
                        )?;
                        json!({"name":data})
                    }
                    "save" => {
                        let data = field(v, "data")?;
                        if data.len() > 48 * 1024 * 1024 {
                            return Err("Draft exceeds the local limit".into());
                        }
                        let draft: Value = serde_json::from_str(data)?;
                        if draft["id"] != id {
                            return Err(haru_model::Error::Conflict("Draft identity changed"));
                        }
                        let preview = field(&draft, "body")?
                            .trim()
                            .chars()
                            .take(90)
                            .collect::<String>();
                        let count = if rev == 0 {
                            tx.execute(
                                "INSERT OR IGNORE INTO capture_drafts VALUES(?,?,1,?,?)",
                                params![id, queue, preview, data],
                            )?
                        } else {
                            tx.execute("UPDATE capture_drafts SET queue=?,revision=revision+1,preview=?,data=? WHERE id=? AND revision=?",params![queue,preview,data,id,rev])?
                        };
                        if count != 1 {
                            return Err(haru_model::Error::Conflict(
                                "Draft changed elsewhere. Reopen it before saving.",
                            ));
                        }
                        json!({"version":rev+1})
                    }
                    "remove" => {
                        if tx.execute(
                            "DELETE FROM capture_drafts WHERE id=? AND queue=? AND revision=?",
                            params![id, queue, rev],
                        )? != 1
                        {
                            return Err(haru_model::Error::Conflict("Draft changed elsewhere"));
                        }
                        json!({})
                    }
                    _ => return Err("Unknown draft operation".into()),
                }
            }
        };
        tx.commit()?;
        Ok(result)
    }

    pub fn quick_add(&mut self, v: &Value) -> Result<Value> {
        let id = field(v, "requestID")?;
        uuid::Uuid::parse_str(id)?;
        let mut input = v.clone();
        for key in ["now", "index", "domain", "path"] {
            input.as_object_mut().unwrap().remove(key);
        }
        let digest = haru_replica::key(input.to_string().as_bytes());
        let prior: Option<(String, String)> = self
            .db
            .query_row(
                "SELECT digest,entity FROM capture_receipts WHERE id=?",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        if let Some((old, entity)) = prior {
            if digest != old {
                return Err("This capture was already saved with different content".into());
            }
            let ids: Vec<String> = serde_json::from_str(&entity)?;
            let rows = ids
                .iter()
                .map(|item| self.get(item))
                .collect::<Result<Vec<_>>>()?;
            return Ok(json!({"rows":rows,"changed":false}));
        }
        // Resolve only after the receipt check. A retry on a different day must return
        // the original task, even if the local catalog or time zone has changed.
        let mut parsed;
        let v = if let Some(zone) = v["parseZone"].as_str() {
            if self.domain != haru_model::Domain::Tasks
                || v["batch"] == true
                || !v["id"].is_null()
                || !v["title"].as_str().unwrap_or("").is_empty()
                || [
                    "planned",
                    "taskDate",
                    "estimate",
                    "priority",
                    "collectionID",
                    "tagIDs",
                ]
                .iter()
                .any(|k| !v[*k].is_null())
            {
                return Err("Interpret only a new task without explicit metadata".into());
            }
            let raw = field(v, "body")?;
            let (first, rest) = raw.split_once('\n').unwrap_or((raw, ""));
            let (items, groups) = haru_model::organization::catalog(self.domain, self.rows()?);
            let instant = chrono::DateTime::from_timestamp(
                (v["now"].as_f64().ok_or("Missing time")? as i64)
                    .checked_add(haru_calendar::APPLE_EPOCH)
                    .ok_or("Invalid time")?,
                0,
            )
            .ok_or("Invalid capture time")?;
            let plan = haru_input::task(
                first,
                zone,
                v["locale"].as_str(),
                &items,
                &groups,
                None,
                instant,
            )?;
            if field(&plan, "title")?.is_empty() {
                return Err("Add a task title or keep the original text".into());
            }
            parsed = v.clone();
            parsed["title"] = plan["title"].clone();
            parsed["body"] = json!(rest);
            for (name, value) in plan["fields"].as_object().ok_or("Invalid task plan")? {
                parsed[name] = value.clone();
            }
            &parsed
        } else {
            v
        };
        let mut body = field(v, "body")?.to_owned();
        if v["batch"] == true {
            if self.domain != haru_model::Domain::Tasks
                || [
                    "id",
                    "media",
                    "planned",
                    "taskDate",
                    "estimate",
                    "priority",
                    "collectionID",
                    "tagIDs",
                ]
                .iter()
                .any(|k| !v[*k].is_null())
                || !v["title"].as_str().unwrap_or("").is_empty()
            {
                return Err("Batch capture accepts task lines and a source only".into());
            }
            let titles = haru_model::tasks::capture_titles(&body);
            if !(1..=500).contains(&titles.len()) {
                return Err("Choose between 1 and 500 tasks".into());
            }
            let sources: Vec<_> = titles
                .into_iter()
                .enumerate()
                .map(|(i, title)| {
                    let entity = if i == 0 {
                        id.to_owned()
                    } else {
                        uuid::Uuid::new_v4().to_string().to_uppercase()
                    };
                    json!({"id":entity,"title":title,"body":"","source":v["url"]})
                })
                .collect();
            let mut payload = v.clone();
            payload["data"] = json!(serde_json::to_string(&sources)?);
            let (mut rows, _) = crate::portable::capture(self.domain, None, &payload)?;
            for row in &mut rows {
                haru_model::rich::upgrade_document(row)?;
            }
            self.commit_receipted(&rows, false, &Value::Null, None, Some((id, &digest)))?;
            return Ok(json!({"rows":rows,"changed":true}));
        }
        if self.domain == haru_model::Domain::Tasks
            && body.trim().is_empty()
            && v["title"].as_str().unwrap_or("").trim().is_empty()
        {
            body = v["media"]
                .as_object()
                .and_then(|files| files.keys().next())
                .ok_or("Enter a task title")?
                .clone();
        }
        let mut files = Value::Null;
        if let Some(media) = v["media"].as_object() {
            for (name, value) in media {
                let key = crate::media::file_key(
                    self.domain,
                    &crate::media::decode_input(value.as_str().ok_or("Invalid attachment")?)?,
                )?;
                body.push_str("\n\n");
                body.push_str(&haru_model::markdown::attachment(name, &key));
                files[key] = value.clone();
            }
        }
        let source = json!({"id":id,"title":v["title"].as_str().unwrap_or(""),"body":body,"source":v["url"]});
        let original = v["id"].as_str().map(|key| self.get(key)).transpose()?;
        let mut payload = v.clone();
        payload["data"] = json!(json!([source]).to_string());
        let (mut rows, _) = crate::portable::capture(self.domain, original, &payload)?;
        if v["id"].is_null() && self.domain == haru_model::Domain::Tasks {
            for key in [
                "planned",
                "priority",
                "tagIDs",
                "collectionID",
                "date",
                "reminder",
                "recurrence",
                "duration",
                "estimate",
                "dependencies",
                "taskDate",
            ] {
                if v["taskDate"].is_object() && matches!(key, "planned" | "date") {
                    continue;
                }
                if key == "duration" && v[key].is_number() {
                    rows[0]["estimate"] = v[key].clone();
                    continue;
                }
                if !v[key].is_null() {
                    rows[0][key] = v[key].clone();
                }
            }
            if rows[0]["planned"].is_number() || rows[0]["date"].is_number() {
                let date = haru_model::task_date::read(&rows[0])?;
                haru_model::task_date::set(&mut rows[0], date)?;
            }
        }
        for row in &mut rows {
            haru_model::rich::upgrade_document(row)?;
        }
        self.commit_receipted(&rows, false, &files, None, Some((id, &digest)))?;
        Ok(json!({"rows":rows,"changed":true}))
    }
}
