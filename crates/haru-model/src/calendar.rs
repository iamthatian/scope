//! Only the explicit title, interval and stable task link leave Tasks.
//! EventKit identifiers and event contents never enter the task replica.
use crate::{field, Result};
use serde_json::{json, Value};

pub fn block(row: &Value, request: &Value) -> Result<Value> {
    if row["revision"] != request["revision"]
        || row["trashed"] != false
        || row["completed"].is_number()
        || row["canceled"].is_number()
        || row.get("kind").is_some()
    {
        return Err(crate::Error::Conflict("Task changed or is no longer open"));
    }
    let id = field(row, "id")?;
    if id.is_empty() || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
        return Err("Invalid task link".into());
    }
    let start = request["dayStart"]
        .as_f64()
        .filter(|s| s.abs() < 3e11)
        .ok_or("Choose a start time")?;
    let minutes = request["minutes"]
        .as_u64()
        .or_else(|| crate::task_date::get(row)?.minutes())
        .or_else(|| crate::task_date::estimate(row))
        .unwrap_or(30);
    if !(1..=1440).contains(&minutes) {
        return Err("Choose between 1 and 1440 minutes".into());
    }
    let title = field(row, "title")?.trim();
    Ok(
        json!({"title":if title.is_empty(){"Untitled task"}else{title},"start":start,"end":start+(minutes*60) as f64,"url":crate::Domain::Tasks.link(id)}),
    )
}
#[test]
fn calendar_export_is_minimal() {
    let mut row = json!({"id":"abc","title":"Write","body":"Private","revision":3,"duration":45,"trashed":false,"links":["secret"]});
    let req = json!({"revision":3,"dayStart":1});
    assert_eq!(
        block(&row, &req).unwrap(),
        json!({"title":"Write","start":1.0,"end":2701.0,"url":"haru-tasks://task/abc"})
    );
    assert!(block(&row, &json!({"revision":3,"dayStart":1,"minutes":0})).is_err());
    row["revision"] = json!(4);
    assert!(block(&row, &req).is_err());
    row["revision"] = json!(3);
    row["canceled"] = json!(2);
    assert!(block(&row, &req).is_err());
}

// EventKit identities live only in the owning device's encrypted store. A
// confirmed import is a normal, undoable task edit with no event identifiers.
pub fn event_fields(event: &Value) -> Result<Value> {
    let title = field(event, "title")?.trim();
    let start = event["start"]
        .as_f64()
        .filter(|x| x.abs() < 3e11)
        .ok_or("Invalid event date")?;
    let minutes = event["minutes"]
        .as_u64()
        .filter(|n| (1..=1440).contains(n))
        .ok_or("Choose a block of up to one day")?;
    if title.is_empty() || title.len() > 8192 {
        return Err("Choose an event with a valid title".into());
    }
    Ok(json!({"title":title,"start":start,"minutes":minutes}))
}
pub fn apply(row: &mut Value, event: &Value) -> Result<()> {
    if !row["completed"].is_null() || !row["canceled"].is_null() {
        return Err("Reopen the task before scheduling".into());
    }
    let fields = event_fields(event)?;
    row["title"] = fields["title"].clone();
    let start = fields["start"].as_f64().unwrap();
    let end = start + fields["minutes"].as_f64().unwrap() * 60.;
    crate::task_date::set(
        row,
        Some(crate::task_date::TaskDate::new(
            start,
            Some(end),
            true,
            chrono_tz::UTC,
        )?),
    )?;
    row["someday"] = json!(false);
    Ok(())
}
pub fn task_fields(task: &Value) -> Value {
    let date = crate::task_date::get(task);
    json!({"title":task["title"],"start":date.map(|d|d.start),"minutes":date.and_then(|d|d.minutes()),
        "closed": task["trashed"]==true || !task["completed"].is_null() || !task["canceled"].is_null(),
        "occurrence":task["recurrence"]["index"]})
}
pub fn review(base: &Value, task: &Value, event: &Value) -> Result<Value> {
    let current = task_fields(task);
    let original = &base["task"];
    let mut proposed = base["event"].clone();
    for k in ["title", "start", "minutes"] {
        if current[k] != original[k] && !current[k].is_null() {
            proposed[k] = current[k].clone()
        }
    }
    let status = if current["closed"] == true || original["occurrence"] != current["occurrence"] {
        "inactive"
    } else if event.is_null() {
        "missing"
    } else {
        let event = event_fields(event)?;
        match (proposed != base["event"], event != base["event"]) {
            _ if proposed == event => "current",
            (true, true) => "conflict",
            (true, false) => "task",
            _ => "event",
        }
    };
    Ok(json!({"status":status,"proposed":event_fields(&proposed).ok()}))
}

#[test]
fn linked_block_preserves_deadlines_and_detects_concurrent_changes() {
    let mut task =
        json!({"title":"Write","planned":2.0,"date":1234.0,"duration":45,"body":"private"});
    let mut event = json!({"title":"Write","start":100.0,"minutes":30});
    let base = json!({"task":task_fields(&task),"event":event});
    let status = |t: &Value, e: &Value| review(&base, t, e).unwrap()["status"].clone();
    assert_eq!(status(&task, &event), "current");
    task["planned"] = json!(2);
    assert_eq!(status(&task, &event), "current");
    task["title"] = json!("Edit");
    assert_eq!(status(&task, &event), "task");
    assert_eq!(
        review(&base, &task, &event).unwrap()["proposed"]["minutes"],
        30
    );
    event["title"] = json!("Read");
    assert_eq!(status(&task, &event), "conflict");
    task["title"] = json!("Write");
    assert_eq!(status(&task, &event), "event");
    assert_eq!(status(&task, &Value::Null), "missing");
    apply(&mut task, &event).unwrap();
    assert_eq!(task["legacySchedule"]["date"], 1234.0);
    assert_eq!(task["taskDate"]["start"], 100.0);
    assert_eq!(task["body"], "private");
    task["completed"] = json!(99);
    assert_eq!(status(&task, &event), "inactive");
    assert!(apply(&mut task, &event).is_err());
}
