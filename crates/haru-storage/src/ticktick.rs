use crate::Store;
use haru_model::{field, Domain, Result};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

// Stage an entire backup before validating its edges. CSV order need not be topological.
impl Store {
    pub fn import_ticktick(&mut self, text: &str, zone: &str, now: f64) -> Result<usize> {
        if self.domain() != Domain::Tasks {
            return Err("Tasks only".into());
        }
        let version = self.version()?;
        let plan = haru_model::ticktick::parse(text, zone)?;
        let tasks = plan["rows"].as_array().ok_or("Invalid task list")?;
        let ids: Vec<_> = tasks
            .iter()
            .map(|_| uuid::Uuid::new_v4().to_string().to_uppercase())
            .collect();
        let mut batch = Vec::new();
        let mut groups = BTreeMap::new();
        let mut group = |kind: &str, name: &str, parent: Option<&str>| -> Option<String> {
            if name.is_empty() {
                return None;
            }
            let key = (kind.to_owned(), name.to_owned(), parent.map(str::to_owned));
            Some(
                groups
                    .entry(key)
                    .or_insert_with(|| {
                        let id =
                            format!("group:{}", uuid::Uuid::new_v4().to_string().to_uppercase());
                        let mut v = json!({"kind":kind,"created":now,"name":name,"id":id,"revision":1,"body":""});
                        if let Some(p) = parent {
                            v["parentID"] = json!(p);
                        }
                        batch.push(v);
                        id
                    })
                    .clone(),
            )
        };
        let mut items = vec![];
        for (i, input) in tasks.iter().enumerate() {
            let folder = field(input, "folder")?;
            let list = field(input, "list")?;
            let project_name = match (folder, list) {
                ("", l) => l.to_owned(),
                (f, "") => f.to_owned(),
                (f, l) => format!("{f} / {l}"),
            };
            let project = group("project", &project_name, None);
            let tags = field(input, "tags")?
                .trim_matches(['[', ']'])
                .split([',', ';'])
                .filter_map(|s| group("tag", s.trim().trim_matches('"'), None))
                .collect::<BTreeSet<_>>();
            let mut row = json!({"id":ids[i],"title":input["title"],"body":input["body"],"project":"","modified":now,"created":input["created"].as_f64().unwrap_or(now),"revision":1,"links":[],"trashed":false,"pinned":false,"tagIDs":tags});
            if let Some(id) = project {
                row["collectionID"] = json!(id);
            }
            if let Some(p) = input["parent"].as_u64() {
                row["parentID"] = json!(ids.get(p as usize).ok_or("Invalid parent")?);
            }
            for k in [
                "priority",
                "planned",
                "date",
                "completed",
                "reminder",
                "recurrence",
                "section",
            ] {
                if !input[k].is_null() {
                    row[k] = input[k].clone()
                }
            }
            if input["closed"] == true && row["completed"].is_null() {
                row["completed"] = json!(now);
            }
            items.push(row);
        }
        batch.extend(items);
        let key = format!("ticktick:{}", haru_replica::key(text.as_bytes()));
        if self.db.query_row(
            "SELECT EXISTS(SELECT 1 FROM capture_receipts WHERE id=?1)",
            [&key],
            |r| r.get::<_, bool>(0),
        )? {
            return Err("This TickTick backup was already imported".into());
        }
        self.commit_receipted(
            &batch,
            false,
            &Value::Null,
            Some(version),
            Some((&key, &key)),
        )?;
        Ok(tasks.len())
    }
}
