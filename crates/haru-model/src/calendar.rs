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
        return Err("Task changed or is no longer open".into());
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
        .or_else(|| row["duration"].as_u64())
        .unwrap_or(30);
    if !(1..=1440).contains(&minutes) {
        return Err("Choose between 1 and 1440 minutes".into());
    }
    let title = field(row, "title")?.trim();
    Ok(
        json!({"title":if title.is_empty(){"Untitled task"}else{title},"start":start,"end":start+(minutes*60) as f64,"url":format!("haru-tasks://task/{id}")}),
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
