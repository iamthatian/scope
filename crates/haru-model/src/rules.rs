//! Pure project automation. Each rule observes the same original event. Actions
//! update one proposed row, with no recursive dispatch or additional revisions.
use crate::{field, Result};
use serde_json::{json, Value};
use std::collections::HashSet;

fn stage<'a>(project: &'a Value, id: &str) -> Result<&'a Value> {
    project["planning"]["stages"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|v| v["id"] == id)
        .ok_or_else(|| "A rule refers to a missing workflow stage".into())
}

pub fn validate(project: &Value) -> Result<()> {
    let rules = &project["planning"]["automations"];
    if rules.is_null() {
        return Ok(());
    }
    let mut ids = HashSet::new();
    for rule in rules
        .as_array()
        .filter(|r| r.len() <= 64)
        .ok_or("Use at most 64 rules")?
    {
        if !ids.insert(field(rule, "id")?) || !rule["enabled"].is_boolean() {
            return Err("Invalid automation rule".into());
        }
        let trigger = field(rule, "trigger")?;
        if !rule["stage"].is_null() && !rule["stage"].is_string() {
            return Err("Invalid stage condition".into());
        }
        if field(rule, "id")?.is_empty() {
            return Err("Missing rule identifier".into());
        }
        if !matches!(
            trigger,
            "entered"
                | "priority"
                | "planned"
                | "deadline"
                | "githubMerged"
                | "githubCompleted"
                | "githubReopened"
                | "unblocked"
                | "completed"
        ) {
            return Err("Choose an automation trigger".into());
        }
        if let Some(id) = rule["stage"].as_str() {
            stage(project, id)?;
        }
        if let Some(n) = rule.get("minimumPriority").filter(|v| !v.is_null()) {
            if !n.as_u64().is_some_and(|v| v <= 3) {
                return Err("Invalid priority condition".into());
            }
        }
        let actions = rule["actions"]
            .as_array()
            .filter(|a| !a.is_empty() && a.len() <= 8)
            .ok_or("Choose one to eight actions")?;
        let mut seen = HashSet::new();
        let mut action_ids = HashSet::new();
        for action in actions {
            let key = field(action, "kind")?;
            if !action_ids.insert(field(action, "id")?) {
                return Err("Repeated action identifier".into());
            }
            if !seen.insert(key) {
                return Err("Combine repeated actions in a rule".into());
            }
            match key {
                "move" => {
                    stage(project, field(action, "destination")?)?;
                }
                "priority" if action["priority"].as_u64().is_some_and(|v| v <= 3) => (),
                "duration" | "remindAfter"
                    if action["minutes"]
                        .as_u64()
                        .is_some_and(|v| (1..=1440).contains(&v)) =>
                {
                    ()
                }
                "wait" | "resume" => (),
                "pin" | "unpin" | "focus" | "stop" | "complete" | "clearPlan" | "clearDeadline" => {
                    ()
                }
                _ => return Err("Unknown rule action".into()),
            }
        }
        if (seen.contains("move") && seen.contains("complete"))
            || (seen.contains("pin") && seen.contains("unpin"))
            || (seen.contains("focus") && seen.contains("stop"))
            || (seen.contains("wait") && seen.contains("resume"))
        {
            return Err("Choose one action for each property".into());
        }
    }
    Ok(())
}

pub fn apply(
    project: &Value,
    before: &Value,
    row: &mut Value,
    now: f64,
    event: Option<&str>,
) -> Result<()> {
    let Some(rules) = project["planning"]["automations"].as_array() else {
        return Ok(());
    };
    if rules.is_empty() || row["trashed"] == true || row["canceled"].is_number() {
        return Ok(());
    }
    validate(project)?;
    let stages = project["planning"]["stages"]
        .as_array()
        .ok_or("Missing workflow")?;
    let previous = crate::workflow::stage(before, stages);
    let current = crate::workflow::stage(row, stages).to_owned();
    let priority = row["priority"].as_u64().unwrap_or(0);
    let revision = row["revision"].clone();
    let proposed = row.clone();
    // A recurring task advances at most once per user operation.
    let mut terminal =
        proposed["completed"].is_number() || proposed["history"] != before["history"];
    for rule in rules.iter().filter(|r| r["enabled"] == true) {
        if rule["stage"].as_str().is_some_and(|id| id != current)
            || rule["minimumPriority"]
                .as_u64()
                .is_some_and(|n| priority < n)
        {
            continue;
        }
        let fires = match field(rule, "trigger")? {
            "entered" => event.is_none() && current != previous,
            "completed" => proposed["completed"].is_number() && before["completed"].is_null(),
            "priority" => before["priority"] != proposed["priority"],
            "planned" => {
                before["planned"] != proposed["planned"] && proposed["planned"].is_number()
            }
            "deadline" => before["date"] != proposed["date"] && proposed["date"].is_number(),
            trigger => Some(trigger) == event,
        };
        if !fires {
            continue;
        }
        for action in rule["actions"].as_array().ok_or("Missing rule actions")? {
            match field(action, "kind")? {
                "pin" => row["pinned"] = json!(true),
                "unpin" => row["pinned"] = json!(false),
                "priority" => {
                    row["priority"] = if action["priority"] == 0 {
                        Value::Null
                    } else {
                        action["priority"].clone()
                    }
                }
                "remindAfter" if !terminal => {
                    row["reminder"] =
                        json!(now + action["minutes"].as_f64().ok_or("Invalid minutes")? * 60.)
                }
                "duration" => row["duration"] = action["minutes"].clone(),
                "wait" if !terminal => row["waiting"] = json!(true),
                "resume" => row["waiting"] = json!(false),
                "clearPlan" => row["planned"] = Value::Null,
                "clearDeadline" => row["date"] = Value::Null,
                "focus" if !terminal && row["focusStart"].is_null() => {
                    row["focusStart"] = json!(now)
                }
                "stop" if row["focusStart"].is_number() => {
                    crate::tasks::change(row, "stop", now, &Value::Null, 0)?
                }
                "complete" if !terminal => {
                    crate::tasks::change(row, "toggle", now, &Value::Null, 0)?;
                    terminal = true;
                }
                "move"
                    if !terminal
                        || (event == Some("githubReopened")
                            && proposed["completed"].is_number()
                            && row["completed"].is_number()
                            && row["recurrence"].is_null()) =>
                {
                    let target = stage(project, field(action, "destination")?)?;
                    crate::workflow::transition(row, target, now)?;
                    terminal = matches!(target["category"].as_str(), Some("done" | "canceled"));
                }
                _ => (),
            }
        }
    }
    row["revision"] = revision;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn issue_reopens_only_when_an_explicit_move_rule_matches() {
        let mut p = json!({"planning":{"stages":[{"id":"ready","category":"ready"},{"id":"closed","category":"done"}],"automations":[
            {"id":"r","enabled":false,"trigger":"githubReopened","actions":[{"id":"m","kind":"move","destination":"ready"}]}]}});
        let before = json!({"revision":2,"completed":20,"status":"closed","githubState":"completed","githubWatch":true,"githubURL":"https://github.com/example/project/issues/4","trashed":false});
        for enabled in [false, true] {
            p["planning"]["automations"][0]["enabled"] = json!(enabled);
            let mut row = before.clone();
            let event =
                observe(&mut row, &json!({"url":before["githubURL"],"state":"open"})).unwrap();
            apply(&p, &before, &mut row, 123., event).unwrap();
            assert_eq!(row["completed"].is_null(), enabled);
            assert_eq!(row["status"] == "ready", enabled);
        }
    }
    #[test]
    fn estimate_and_waiting_are_validated_and_applied_together() {
        let mut p = json!({"planning":{"stages":[],"automations":[
            {"id":"r","enabled":true,"trigger":"priority","actions":[
                {"id":"a","kind":"duration","minutes":40},{"id":"b","kind":"wait"},{"id":"c","kind":"remindAfter","minutes":5}]}
        ]}});
        let before = json!({"revision":1,"priority":1});
        let mut row = json!({"revision":2,"priority":3});
        apply(&p, &before, &mut row, 123., None).unwrap();
        assert_eq!(row["duration"], 40);
        assert_eq!(row["reminder"], 423.);
        assert_eq!(row["waiting"], true);
        let effects = &mut p["planning"]["automations"][0]["actions"];
        effects[0]["minutes"] = json!(0);
        assert!(validate(&p).is_err());
        p["planning"]["automations"][0]["actions"] = json!([
            {"id":"a","kind":"wait"},{"id":"b","kind":"resume"}]);
        assert!(validate(&p).is_err());
    }
    #[test]
    fn stage_actions_do_not_start_a_feedback_loop() {
        let p = json!({"planning":{"stages":[{"id":"ready","category":"ready"},{"id":"started","category":"started"}],"automations":[
            {"id":"r1","enabled":true,"trigger":"entered","stage":"started","actions":[{"id":"p","kind":"priority","priority":3},{"id":"f","kind":"focus"}]},
            {"id":"r2","enabled":true,"trigger":"priority","actions":[{"id":"c","kind":"complete"}]}
        ]}});
        validate(&p).unwrap();
        let original = json!({"status":"ready","trashed":false,"revision":1});
        let mut row = json!({"status":"started","trashed":false,"revision":2});
        apply(&p, &original, &mut row, 50., None).unwrap();
        assert_eq!(row["priority"], 3);
        assert_eq!(row["focusStart"], 50.);
        assert!(row["completed"].is_null());
        assert_eq!(row["revision"], 2);
    }
    #[test]
    fn github_actions_respect_minimum_priority_and_ignore_disabled_rules() {
        let p = json!({"planning":{"stages":[],"automations":[
            {"id":"a","enabled":true,"trigger":"githubMerged","minimumPriority":2,"actions":[{"id":"p","kind":"pin"}]},
            {"id":"b","enabled":false,"trigger":"githubMerged","actions":[{"id":"d","kind":"clearDeadline"}]}
        ]}});
        validate(&p).unwrap();
        for prio in 0..4 {
            let mut row =
                json!({"priority":prio,"revision":2,"date":48,"trashed":false,"pinned":false});
            apply(&p, &row.clone(), &mut row, 5., Some("githubMerged")).unwrap();
            assert_eq!(row["pinned"], prio >= 2);
            assert_eq!(row["date"], 48);
        }
    }
}

/// Return the event to feed to apply() for one revision-checked remote observation.
/// A resolved item seen on the first check counts as resolved. Opening a task
/// again locally won't replay an observation already recorded on it.
pub fn observe(row: &mut Value, value: &Value) -> Result<Option<&'static str>> {
    let url = field(value, "url")?;
    let state = field(value, "state")?;
    let pieces: Vec<_> = url
        .strip_prefix("https://github.com/")
        .ok_or("Invalid GitHub link")?
        .split('/')
        .collect();
    if pieces.len() != 4
        || !matches!(pieces[2], "pull" | "issues")
        || !pieces[3].parse::<u64>().is_ok_and(|v| v > 0)
        || pieces[..2].iter().any(|p| {
            matches!(*p, "" | "." | "..")
                || !p
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"-_.".contains(&c))
        })
    {
        return Err("Invalid GitHub link".into());
    }
    if row["githubWatch"] != true
        || row["githubURL"] != url
        || row["trashed"] != false
        || !row["canceled"].is_null()
        || !row["recurrence"].is_null()
    {
        return Err("This GitHub watch is no longer active".into());
    }
    if !matches!(state, "merged" | "completed" | "open" | "closed")
        || (state == "merged" && pieces[2] != "pull")
        || (state == "completed" && pieces[2] != "issues")
    {
        return Err("Unexpected GitHub status".into());
    }
    if row["githubState"] == state {
        return Err("GitHub status has already been applied".into());
    }
    let event = match state {
        "merged" => Some("githubMerged"),
        "completed" => Some("githubCompleted"),
        "open" if matches!(row["githubState"].as_str(), Some("closed" | "completed")) => {
            Some("githubReopened")
        }
        _ => None,
    };
    row["githubState"] = json!(state);
    Ok(event)
}

#[cfg(test)]
mod observations {
    use super::*;
    #[test]
    fn reject_stale_links_and_never_replay_a_merge() {
        let mut row = json!({"githubWatch":true,"githubURL":"https://github.com/example/project/pull/4","trashed":false});
        let event = json!({"url":row["githubURL"],"state":"merged"});
        assert_eq!(observe(&mut row, &event).unwrap(), Some("githubMerged"));
        assert!(observe(&mut row, &event).is_err());
        let before = row.clone();
        assert!(observe(
            &mut row,
            &json!({"url":"https://github.com/example/project/pull/5","state":"open"})
        )
        .is_err());
        assert!(observe(
            &mut row,
            &json!({"url":before["githubURL"],"state":"completed"})
        )
        .is_err());
        assert_eq!(before, row);
    }
}
