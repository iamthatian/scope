//! Only explicit stage changes trigger rules. Never run a second time on
//! replay, undo, automatic unblocking, or a repeat advancing its occurrence.
use crate::{field, workflow::stage, Result};
use serde_json::{json, Value};
use std::collections::HashSet;

pub fn validate(plan: &Value) -> Result<()> {
    if plan["rules"].is_null() {
        return Ok(());
    }
    let rules = plan["rules"]
        .as_array()
        .filter(|r| r.len() <= 32)
        .ok_or("Use up to 32 stage rules")?;
    let mut ids = HashSet::new();
    let mut targets = HashSet::new();
    for rule in rules {
        let id = field(rule, "id")?;
        let trigger = field(rule, "stage")?;
        let action = field(rule, "action")?;
        let arg = rule["amount"]
            .as_i64()
            .ok_or("Expected an integer rule value")?;
        if !ids.insert(id) || id.is_empty() || !targets.insert((trigger, action)) {
            return Err("Choose a distinct action for each rule in a stage".into());
        }
        let active = plan["stages"].as_array().is_some_and(|stages| {
            stages.iter().any(|s| {
                s["id"] == trigger
                    && matches!(
                        s["category"].as_str(),
                        Some("backlog" | "ready" | "started")
                    )
            })
        });
        if !active {
            return Err("Choose an open stage for each rule".into());
        }
        match action {
            "priority" if (0..=3).contains(&arg) => (),
            "duration" if (1..=1440).contains(&arg) => (),
            "waiting" | "focus" if (0..=1).contains(&arg) => (),
            _ => return Err("Invalid stage rule action or value".into()),
        }
    }
    Ok(())
}
pub fn apply(plan: &Value, before: &Value, row: &mut Value, now: f64) -> Result<()> {
    let Some(rules) = plan["rules"].as_array() else {
        return Ok(());
    };
    if rules.is_empty() || !row["completed"].is_null() || !row["canceled"].is_null() {
        return Ok(());
    }
    validate(plan)?;
    let stages = plan["stages"].as_array().ok_or("Missing stages")?;
    let next = stage(row, stages).to_string();
    if stage(before, stages) == next || row["status"] != next {
        return Ok(());
    }
    for rule in rules.iter().filter(|r| r["stage"] == next) {
        let arg = &rule["amount"];
        match field(rule, "action")? {
            "priority" => row["priority"] = if arg == 0 { Value::Null } else { arg.clone() },
            "duration" => row["estimate"] = arg.clone(),
            "waiting" => row["waiting"] = json!(arg == 1),
            "focus" if arg == 1 && row["focusStart"].is_null() => row["focusStart"] = json!(now),
            "focus" if arg == 0 && row["focusStart"].is_number() => {
                let rev = row["revision"].clone();
                crate::tasks::change(row, "stop", now, &Value::Null, 0)?;
                row["revision"] = rev;
            }
            _ => (),
        }
    }
    Ok(())
}
#[test]
fn rules_are_bounded_and_only_run_on_entry() {
    let mut plan = json!({"stages":[{"id":"ready","category":"ready"},{"id":"proof","category":"started"}],
        "rules":[{"id":"a","stage":"proof","action":"duration","amount":25},{"id":"b","stage":"proof","action":"focus","amount":1}]});
    let before = json!({"revision":1,"status":"ready","trashed":false});
    let mut after = json!({"revision":2,"status":"proof","trashed":false});
    apply(&plan, &before, &mut after, 50.).unwrap();
    assert_eq!(after["estimate"], 25);
    assert_eq!(after["focusStart"], 50.);
    after["estimate"] = json!(10);
    apply(&plan, &after.clone(), &mut after, 60.).unwrap();
    assert_eq!(after["estimate"], 10);
    assert_eq!(after["revision"], 2);
    plan["rules"][1]["action"] = json!("duration");
    assert!(validate(&plan).is_err());
    plan["rules"][1]["action"] = json!("focus");
    plan["rules"][1]["stage"] = json!("removed");
    assert!(validate(&plan).is_err());
}
