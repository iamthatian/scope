use crate::Store;
use haru_model::{calendar, field, Domain, Result};
use serde_json::{json, Value};

impl Store {
    // Local bookkeeping only. None of these records enter the replica, search
    // projection, archive, automation catalog or cloud outbox.
    pub fn calendar_links(&mut self, v: &Value) -> Result<Value> {
        if self.domain() != Domain::Tasks {
            return Err("Tasks only".into());
        }
        self.db.execute_batch("CREATE TABLE IF NOT EXISTS calendar_links(event TEXT PRIMARY KEY, task TEXT NOT NULL, anchor TEXT NOT NULL) WITHOUT ROWID")?;
        let cmd = field(v, "command")?;
        if cmd == "list" {
            let mut stmt = self
                .db
                .prepare("SELECT event,task FROM calendar_links ORDER BY event")?;
            let rows = stmt
                .query_map([], |r| {
                    Ok(json!({"name":r.get::<_,String>(0)?,"id":r.get::<_,String>(1)?}))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            return Ok(json!({"rows":rows}));
        }
        let name = field(v, "name")?;
        let id = field(v, "id")?;
        if name.is_empty() || name.len() > 4096 {
            return Err("Invalid calendar identifier".into());
        }
        if cmd == "unlink" {
            self.db.execute(
                "DELETE FROM calendar_links WHERE event=? AND task=?",
                [name, id],
            )?;
            return Ok(json!({}));
        }
        let task = self.get(id)?;
        let event = v["data"]
            .as_str()
            .map(serde_json::from_str::<Value>)
            .transpose()?
            .unwrap_or_default();
        if cmd == "remember" {
            let anchor = json!({"task":calendar::task_fields(&task),"event":calendar::event_fields(&event)?});
            let rev = v["revision"].as_i64().ok_or("Missing task revision")?;
            if task["revision"] != rev {
                return Err(haru_model::Error::Conflict("Task changed"));
            }
            let changed = self.db.execute(
                "INSERT INTO calendar_links(event,task,anchor)
                SELECT ?1,?2,?3 WHERE EXISTS(SELECT 1 FROM tasks WHERE id=?2 AND revision=?4)
                ON CONFLICT(event) DO UPDATE SET anchor=excluded.anchor WHERE task=excluded.task",
                rusqlite::params![name, id, anchor.to_string(), rev],
            )?;
            if changed != 1 || task["revision"] != rev {
                return Err(haru_model::Error::Conflict(
                    "Task changed. Review the block again.",
                ));
            }
            return Ok(json!({}));
        }
        if cmd != "review" {
            return Err("Invalid link action".into());
        }
        let data: String = self.db.query_row(
            "SELECT anchor FROM calendar_links WHERE event=? AND task=?",
            [name, id],
            |r| r.get(0),
        )?;
        let mut result = calendar::review(&serde_json::from_str(&data)?, &task, &event)?;
        result["revision"] = task["revision"].clone();
        Ok(json!({"rows":[result]}))
    }
}
