use crate::{field, Result};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};

/// Returns whether a project explicitly or implicitly has a workflow scheme enabled.
/// - `planning == null` -> `false` (binary completion)
/// - `workflowEnabled == false` or `workflowScheme == "none"` -> `false`
/// - `workflowEnabled == true` or non-empty `workflowScheme != "none"` -> `true`
/// - Legacy fallback when neither flag is set: `true` iff `planning.stages` is non-empty.
pub fn has_workflow(project: &Value) -> bool {
    let plan = &project["planning"];
    if plan.is_null() {
        return false;
    }
    if let Some(enabled) = plan["workflowEnabled"].as_bool() {
        return enabled;
    }
    if let Some(scheme) = plan["workflowScheme"].as_str() {
        return !scheme.is_empty() && scheme != "none";
    }
    plan["stages"]
        .as_array()
        .is_some_and(|stages| !stages.is_empty())
}

/// Resolves the effective workflow stages for a project, walking `inheritSettings.workflow`.
/// Returns `None` when the effective project has no workflow scheme (binary completion).
pub fn effective_stages<'a>(all: &'a [Value], project_id: Option<&'a str>) -> Option<&'a [Value]> {
    let pid = project_id.filter(|id| !id.is_empty())?;
    let project = crate::organization::effective_project_in_slice(all, pid, "workflow")?;
    if !has_workflow(project) {
        return None;
    }
    project["planning"]["stages"]
        .as_array()
        .filter(|stages| !stages.is_empty())
        .map(|stages| stages.as_slice())
}

/// Returns the default open stage ID for a workflow scheme.
pub fn default_open_stage(stages: &[Value]) -> Option<&str> {
    stages
        .iter()
        .find(|s| s["category"] == "ready")
        .or_else(|| {
            stages
                .iter()
                .find(|s| !matches!(s["category"].as_str(), Some("done" | "canceled")))
        })
        .and_then(|s| s["id"].as_str())
}

/// Returns the default completed stage ID for a workflow scheme.
pub fn default_done_stage(stages: &[Value]) -> Option<&str> {
    stages
        .iter()
        .find(|s| s["category"] == "done")
        .and_then(|s| s["id"].as_str())
}

/// Returns the default canceled stage ID for a workflow scheme.
pub fn default_canceled_stage(stages: &[Value]) -> Option<&str> {
    stages
        .iter()
        .find(|s| s["category"] == "canceled")
        .and_then(|s| s["id"].as_str())
}

/// Converts a task's status fields when moving into a destination workflow scheme
/// (or `None` when moving to a project/Inbox without a workflow scheme).
/// Preserves the existing status when it is compatible with the destination scheme.
pub fn convert_status_for_destination(row: &mut Value, dest_stages: Option<&[Value]>) {
    let Some(stages) = dest_stages else {
        row["status"] = Value::Null;
        row["previousActiveStatus"] = Value::Null;
        return;
    };
    let current = row["status"].as_str().unwrap_or("");
    let find_matching = |want_terminal: Option<&str>| -> Option<&str> {
        stages.iter().find_map(|s| {
            let id = s["id"].as_str()?;
            if id != current {
                return None;
            }
            let cat = s["category"].as_str().unwrap_or("");
            match want_terminal {
                Some(term) if cat == term => Some(id),
                None if !matches!(cat, "done" | "canceled") => Some(id),
                _ => None,
            }
        })
    };
    if row["completed"].is_number() {
        let next = find_matching(Some("done")).or_else(|| default_done_stage(stages));
        row["status"] = next.map(|id| json!(id)).unwrap_or(Value::Null);
    } else if row["canceled"].is_number() {
        let next = find_matching(Some("canceled")).or_else(|| default_canceled_stage(stages));
        row["status"] = next.map(|id| json!(id)).unwrap_or(Value::Null);
    } else {
        let next = find_matching(None).or_else(|| default_open_stage(stages));
        row["status"] = next.map(|id| json!(id)).unwrap_or(Value::Null);
    }
    if let Some(prev) = row["previousActiveStatus"].as_str() {
        let valid_prev = stages.iter().any(|s| {
            s["id"] == prev && !matches!(s["category"].as_str(), Some("done" | "canceled"))
        });
        if !valid_prev {
            row["previousActiveStatus"] = Value::Null;
        }
    }
}

pub fn validate(project: &Value) -> Result<()> {
    let plan = &project["planning"];
    if plan.is_null() {
        return Ok(());
    }
    if project["kind"] != "project" {
        return Err("Expected a project".into());
    }
    crate::stage_rules::validate(plan)?;
    crate::rules::validate(project)?;
    let workflow_active = has_workflow(project);
    let stages = plan["stages"].as_array();
    if workflow_active || stages.is_some_and(|s| !s.is_empty()) {
        let mut ids = HashSet::new();
        let mut names = HashSet::new();
        let mut categories = HashSet::new();
        for s in stages.ok_or("Missing workflow")? {
            let name = field(s, "name")?.trim().to_lowercase();
            let cat = field(s, "category")?;
            let key = field(s, "id")?;
            if key.is_empty()
                || (matches!(key, "backlog" | "ready" | "started" | "done" | "canceled")
                    && key != cat)
            {
                return Err("Invalid workflow stage".into());
            }
            if name.is_empty()
                || !names.insert(name)
                || !ids.insert(field(s, "id")?)
                || !matches!(cat, "backlog" | "ready" | "started" | "done" | "canceled")
            {
                return Err("Choose distinct names for workflow stages".into());
            }
            categories.insert(cat);
        }
        if plan["stages"]
            .as_array()
            .unwrap()
            .iter()
            .all(|s| s["hidden"] == true)
        {
            return Err("Keep a stage visible on the board".into());
        }
        if !["ready", "done", "canceled"]
            .iter()
            .all(|k| categories.contains(k))
        {
            return Err("Keep at least one ready, completed and canceled stage".into());
        }
        for m in plan["milestones"].as_array().ok_or("Missing milestones")? {
            if field(m, "name")?.trim().is_empty() || !ids.insert(field(m, "id")?) {
                return Err("Name each milestone".into());
            }
        }
    } else {
        let mut ids = HashSet::new();
        for m in plan["milestones"].as_array().ok_or("Missing milestones")? {
            if field(m, "name")?.trim().is_empty() || !ids.insert(field(m, "id")?) {
                return Err("Name each milestone".into());
            }
        }
    }
    if let (Some(a), Some(b)) = (plan["start"].as_f64(), plan["target"].as_f64()) {
        if a > b {
            return Err("The project target precedes its start".into());
        }
    }
    Ok(())
}

// Terminal state always comes from the task, including after recurrence, undo,
// cross-app completion and imports. An obsolete custom stage cannot reopen it.
pub fn stage<'a>(row: &'a Value, stages: &'a [Value]) -> &'a str {
    let category = if row["completed"].is_number() {
        "done"
    } else if row["canceled"].is_number() {
        "canceled"
    } else {
        "ready"
    };
    let current = row["status"].as_str().unwrap_or("");
    if let Some(s) = stages
        .iter()
        .find(|s| s["id"] == current || s["name"] == current)
    {
        if s["category"] == category
            || category == "ready" && s["category"] != "done" && s["category"] != "canceled"
        {
            return s["id"].as_str().unwrap_or(category);
        }
    } else if category == "ready"
        && !current.is_empty()
        && !matches!(current, "done" | "canceled")
        && (stages.is_empty()
            || matches!(
                current,
                "backlog" | "ready" | "prepared" | "started" | "waiting" | "review"
            ))
    {
        return current;
    }
    stages
        .iter()
        .find(|s| s["category"] == category)
        .and_then(|s| s["id"].as_str())
        .unwrap_or(category)
}

pub fn remember_active_status(row: &mut Value) {
    if row["completed"].is_null() && row["canceled"].is_null() {
        if let Some(current) = row["status"]
            .as_str()
            .filter(|s| !s.is_empty() && !matches!(*s, "done" | "canceled"))
        {
            row["previousActiveStatus"] = json!(current);
        } else {
            row["previousActiveStatus"] = Value::Null;
        }
    }
}

pub fn restore_active_status(row: &mut Value) {
    let restored = row["previousActiveStatus"]
        .as_str()
        .filter(|s| !s.is_empty() && !matches!(*s, "done" | "canceled"))
        .map(str::to_owned);
    row["status"] = restored.map(Value::String).unwrap_or(Value::Null);
    row["previousActiveStatus"] = Value::Null;
}

pub fn transition(row: &mut Value, value: &Value, now: f64) -> Result<()> {
    let category = field(value, "category")?;
    let id = field(value, "id")?;
    if id.is_empty() {
        return Err("Choose a stage".into());
    }
    let done = row["completed"].is_number();
    let canceled = row["canceled"].is_number();
    let entering_terminal = matches!(category, "done" | "canceled");
    if entering_terminal && !done && !canceled {
        remember_active_status(row);
    }
    if canceled && category != "canceled" {
        row["canceled"] = Value::Null;
        row["duplicateOf"] = Value::Null;
    }
    if done && category != "done" {
        crate::recurrence::toggle(row, now, false)?;
    }
    match category {
        "done" if !done => {
            if let Some(start) = row["focusStart"].as_f64() {
                crate::productivity::record(row, start, now)?;
            }
            row.as_object_mut()
                .ok_or("Invalid task")?
                .remove("snoozedUntil");
            crate::recurrence::toggle(row, now, false)?;
            if row["completed"].is_null() {
                row["status"] = Value::Null;
                row["previousActiveStatus"] = Value::Null;
                return Ok(());
            }
        }
        "canceled" if !canceled => {
            if let Some(start) = row["focusStart"].as_f64() {
                crate::productivity::record(row, start, now)?;
            }
            row.as_object_mut()
                .ok_or("Invalid task")?
                .remove("snoozedUntil");
            row["canceled"] = json!(now);
        }
        "ready" | "started" | "backlog" => {
            row["previousActiveStatus"] = Value::Null;
        }
        "done" | "canceled" => {}
        _ => return Err("Unknown workflow category".into()),
    }
    row["status"] = json!(id);
    Ok(())
}
pub fn record(before: &Value, row: &mut Value, now: f64) {
    if row["completed"] != before["completed"] {
        row.as_object_mut().unwrap().remove("rollupAt");
    }
    let mut changes = vec![];
    for key in [
        "githubState",
        "pinned",
        "subscribed",
        "status",
        "completed",
        "canceled",
        "priority",
        "taskDate",
        "estimate",
        "dependencies",
        "parentID",
        "milestoneID",
        "collectionID",
        "effort",
    ] {
        if before[key] != row[key] {
            changes.push(json!({"key":key,"from":before[key].to_string(),"to":row[key].to_string(),"at":now}));
        }
    }
    if changes.is_empty() {
        return;
    }
    let mut log = before["activity"].as_array().cloned().unwrap_or_default();
    log.extend(changes);
    log.drain(..log.len().saturating_sub(256));
    row["activity"] = json!(log);
}

pub struct Context<'a> {
    pub blocked: HashSet<&'a str>,
    pub blocking: HashSet<&'a str>,
    pub children: HashMap<&'a str, [usize; 2]>,
    pub dates: &'a Value,
}
impl Context<'_> {
    pub fn matches(&self, rule: &Value, row: &Value, status: &str) -> bool {
        let id = row["id"].as_str().unwrap_or_default();
        let test = if let Some(group) = rule["children"].as_array() {
            if rule["op"] == "any" {
                group.iter().any(|r| self.matches(r, row, status))
            } else {
                group.iter().all(|r| self.matches(r, row, status))
            }
        } else {
            let key = rule["field"].as_str().unwrap_or("");
            let arg = &rule["value"];
            let op = rule["op"].as_str().unwrap_or("");
            match key {
                "available" => {
                    row["completed"].is_null()
                        && row["canceled"].is_null()
                        && row["trashed"] != true
                        && !self.blocked.contains(id)
                        && row["someday"] != true
                        && crate::task_date::get(row)
                            .map(|d| d.start)
                            .is_none_or(|s| s < self.dates["1"].as_f64().unwrap_or(0.))
                }
                "blocked" => self.blocked.contains(id),
                "blocking" => self.blocking.contains(id),
                "waiting" => row["waiting"] == true,
                "recurring" => row["recurrence"].is_object(),
                "parent" => self.children.contains_key(id),
                "subtask" => row["parentID"].is_string(),
                "someday" => row["someday"] == true,
                "tag" => row["tagIDs"].as_array().is_some_and(|a| a.contains(arg)),
                "status" => status == arg.as_str().unwrap_or(""),
                "milestoneID" | "collectionID" => row[key] == *arg,
                "effort" | "priority" | "duration" | "estimate" | "reserved" | "planned"
                | "date" | "modified" | "start" => {
                    let number = arg
                        .as_str()
                        .and_then(|a| a.parse::<i64>().ok())
                        .unwrap_or_default();
                    let days = number.clamp(-365, 365);
                    let date = crate::task_date::get(row);
                    let value = match key {
                        "duration" | "estimate" => {
                            crate::task_date::estimate(row).map(|m| m as f64)
                        }
                        "reserved" => date.and_then(|d| d.minutes()).map(|m| m as f64),
                        "planned" | "date" | "start" => date.map(|d| d.due()),
                        _ => row[key].as_f64(),
                    };
                    if op == "empty" {
                        value.is_none()
                    } else if let Some(n) = value {
                        if matches!(key, "planned" | "date" | "modified" | "start") {
                            let a = self.dates[days.to_string()].as_f64().unwrap_or(0.);
                            let b = self.dates[(days + 1).to_string()].as_f64().unwrap_or(a);
                            match op {
                                "before"
                                    if days == 0
                                        && key == "date"
                                        && date.is_some_and(|d| d.timed()) =>
                                {
                                    n < self.dates["now"].as_f64().unwrap_or(a)
                                }
                                "before" => n < a,
                                "through" => n < b,
                                "after" => n >= b,
                                _ if key != "modified" => date.is_some_and(|d| d.overlaps(a, b)),
                                _ => n >= a && n < b,
                            }
                        } else {
                            match op {
                                "min" => n >= number as f64,
                                "max" => n <= number as f64,
                                _ => n == number as f64,
                            }
                        }
                    } else {
                        false
                    }
                }
                _ => false,
            }
        };
        test != (rule["exclude"] == true)
    }
}

/// Only completions produced by a rollup can be invalidated by child edits.
/// Match the timestamp as well as the marker in case independent fields merge.
pub fn rolled_up(row: &Value) -> bool {
    row["completed"].is_number() && row["rollupAt"] == row["completed"]
}

pub fn unfinished(row: &Value) -> bool {
    row.get("kind").is_none()
        && row["trashed"] == false
        && row["completed"].is_null()
        && row["canceled"].is_null()
}

/// Expand an explicit parent action against the same snapshot as the write.
/// A child with its own recurrence advances using its own occurrence policy.
pub fn descendants(all: &[Value], roots: &[Value]) -> Result<Vec<usize>> {
    let mut children = HashMap::<&str, Vec<usize>>::new();
    for (i, task) in all.iter().enumerate() {
        if task.get("kind").is_none() && task["trashed"] == false && task["canceled"].is_null() {
            if let Some(parent) = task["parentID"].as_str() {
                children.entry(parent).or_default().push(i);
            }
        }
    }
    let mut stack = roots
        .iter()
        .map(|r| field(r, "id"))
        .collect::<Result<Vec<_>>>()?;
    let mut seen: HashSet<_> = stack.iter().copied().collect();
    let mut result = Vec::new();
    while let Some(id) = stack.pop() {
        for &i in children.get(id).into_iter().flatten() {
            let child = field(&all[i], "id")?;
            if seen.insert(child) {
                result.push(i);
                stack.push(child);
            }
        }
    }
    Ok(result)
}

pub fn reopen_ancestors(all: &[Value], changes: &mut Vec<Value>, now: f64) -> Result<()> {
    let mut seen: HashSet<_> = changes.iter().map(|r| r["id"].clone()).collect();
    let mut pending: Vec<_> = changes
        .iter()
        .filter(|r| unfinished(r))
        .filter_map(|r| r["parentID"].as_str().map(str::to_owned))
        .collect();
    while let Some(id) = pending.pop() {
        if !seen.insert(json!(id)) {
            continue;
        }
        let Some(old) = all
            .iter()
            .find(|r| r["id"] == id && rolled_up(r) && r["trashed"] == false)
        else {
            continue;
        };
        let mut next = old.clone();
        crate::tasks::change(&mut next, "reopen", now, &Value::Null, 0)?;
        record(old, &mut next, now);
        if let Some(parent) = next["parentID"].as_str() {
            pending.push(parent.to_owned());
        }
        changes.push(next);
    }
    Ok(())
}

/// Reset non-repeating steps for the next occurrence, folding changes to a
/// just-completed step into its original revision and undo patch.
pub fn reset_occurrence(
    all: &[Value],
    changes: &mut Vec<Value>,
    now: f64,
) -> Result<HashSet<usize>> {
    let mut reset = HashSet::new();
    let roots: Vec<_> = changes
        .iter()
        .filter(|r| {
            r["recurrence"]["index"].is_number()
                && r["completed"].is_null()
                && all.iter().any(|old| {
                    old["id"] == r["id"]
                        && old["recurrence"]["index"].as_u64() < r["recurrence"]["index"].as_u64()
                        && old["recurrence"].is_object()
                })
        })
        .cloned()
        .collect();
    if roots.is_empty() {
        return Ok(reset);
    }
    for i in descendants(all, &roots)? {
        let old = &all[i];
        if !old["recurrence"].is_null() {
            continue;
        }
        let slot = changes.iter().position(|r| r["id"] == old["id"]);
        let mut next = slot.map_or(old, |j| &changes[j]).clone();
        if !next["completed"].is_number() {
            continue;
        }
        let before = next.clone();
        crate::tasks::change(&mut next, "reopen", now, &Value::Null, 0)?;
        record(&before, &mut next, now);
        if let Some(j) = slot {
            next["revision"] = before["revision"].clone();
            reset.insert(j);
            changes[j] = next;
        } else {
            changes.push(next);
        }
    }
    Ok(reset)
}

pub fn cascade(
    all: &[Value],
    changes: &mut Vec<Value>,
    now: f64,
    auto_complete_parent: Option<bool>,
    mut log: impl FnMut(&Value, &Value) -> Result<()>,
) -> Result<()> {
    let mut changed: HashSet<String> = changes
        .iter()
        .map(|v| v["id"].as_str().unwrap().to_string())
        .collect();
    let mut done: HashSet<String> = all
        .iter()
        .filter(|r| r["trashed"] == false && !changed.contains(r["id"].as_str().unwrap_or("")))
        .chain(changes.iter())
        .filter(|v| v["completed"].is_number())
        .filter_map(|v| v["id"].as_str().map(str::to_string))
        .collect();
    let previous: HashSet<_> = all
        .iter()
        .filter(|v| v["completed"].is_number())
        .filter_map(|v| v["id"].as_str())
        .collect();
    let mut newly: HashSet<String> = changes
        .iter()
        .filter(|v| v["completed"].is_number())
        .map(|v| v["id"].as_str().unwrap().to_string())
        .collect();
    newly.retain(|id| !previous.contains(id.as_str()));
    let mut pending: Vec<_> = changes
        .iter()
        .filter(|v| newly.contains(v["id"].as_str().unwrap_or("")) && v["trashed"] == false)
        .filter_map(|v| v["parentID"].as_str().map(str::to_string))
        .collect();
    let dag = crate::graph::Dependencies::new(all);
    loop {
        while let Some(key) = pending.pop() {
            if changed.contains(&key) {
                continue;
            }
            let Some(parent) = all.iter().find(|v| {
                v["id"] == key
                    && auto_complete_parent.unwrap_or_else(|| v["autoFinish"] == true)
                    && v["completed"].is_null()
                    && v["canceled"].is_null()
                    && v["trashed"] == false
            }) else {
                continue;
            };
            if all.iter().any(|v| {
                v["parentID"] == key
                    && v["trashed"] == false
                    && v["canceled"].is_null()
                    && !done.contains(v["id"].as_str().unwrap_or(""))
            }) {
                continue;
            }
            let mut next = parent.clone();
            crate::tasks::change(&mut next, "toggle", now, &Value::Null, 0)?;
            record(parent, &mut next, now);
            if next["completed"].is_number() {
                next["rollupAt"] = next["completed"].clone();
            }
            log(parent, &next)?;
            if next["completed"].is_number() {
                newly.insert(key.clone());
                done.insert(key.clone());
                if let Some(p) = parent["parentID"].as_str() {
                    pending.push(p.into())
                }
            }
            changed.insert(key);
            changes.push(next);
        }
        let count = done.len();
        for row in all.iter().filter(|v| {
            v["trashed"] == false
                && v["waiting"] != true
                && v["canceled"].is_null()
                && v["completed"].is_null()
        }) {
            if changed.contains(field(row, "id")?)
                || !dag.effective(row).any(|d| newly.contains(d))
                || !dag.effective(row).all(|d| done.contains(d))
            {
                continue;
            }
            let Some(cid) = row["collectionID"].as_str() else {
                continue;
            };
            let Some(p) = all
                .iter()
                .find(|p| p["id"] == cid && p["kind"] == "project")
            else {
                continue;
            };
            let rules_p =
                crate::organization::effective_project_in_slice(all, cid, "rules").unwrap_or(p);
            let ready_on_unblock = rules_p["planning"]["readyOnUnblock"] == true;
            if !ready_on_unblock && !p["planning"]["automations"].is_array() {
                continue;
            }
            let mut next = row.clone();
            if ready_on_unblock {
                let wf_p = crate::organization::effective_project_in_slice(all, cid, "workflow")
                    .unwrap_or(p);
                let stage = wf_p["planning"]["stages"]
                    .as_array()
                    .and_then(|v| v.iter().find(|s| s["category"] == "ready"))
                    .ok_or("Missing Ready stage")?;
                crate::tasks::change(&mut next, "stage", now, stage, 0)?;
            }
            crate::rules::apply(p, row, &mut next, now, Some("unblocked"))?;
            if next == *row {
                continue;
            }
            next["revision"] = row["revision"]
                .as_i64()
                .and_then(|n| n.checked_add(1))
                .ok_or("Invalid revision")?
                .into();
            next["modified"] = now.into();
            record(row, &mut next, now);
            log(row, &next)?;
            let key = field(row, "id")?.to_string();
            changed.insert(key.clone());
            if next["completed"].is_number() {
                done.insert(key.clone());
                newly.insert(key);
                if let Some(id) = row["parentID"].as_str() {
                    pending.push(id.to_string());
                }
            }
            changes.push(next);
        }
        if count == done.len() {
            break;
        }
    }
    Ok(())
}

pub fn restructure(
    all: Vec<Value>,
    v: &Value,
    mut new_id: impl FnMut() -> String,
) -> Result<(String, Vec<Value>)> {
    let now = v["now"].as_f64().ok_or("Missing timestamp")?;
    let root = all
        .iter()
        .find(|r| r["id"] == v["id"] && r["revision"] == v["revision"] && r["trashed"] == false)
        .ok_or("Task changed. Reopen and try again.")?;
    let mut rows = Vec::new();
    let mut dest = field(root, "id")?.to_string();
    let mut tree = vec![root];
    let mut children = HashMap::<&str, Vec<&Value>>::new();
    for item in all.iter().filter(|r| r["trashed"] == false) {
        if let Some(key) = item["parentID"].as_str() {
            children.entry(key).or_default().push(item);
        }
    }
    let mut seen = HashSet::from([dest.clone()]);
    let mut i = 0;
    while i < tree.len() {
        let parent = tree[i];
        for &r in children.get(field(parent, "id")?).into_iter().flatten() {
            if seen.insert(field(r, "id")?.to_owned()) {
                tree.push(r)
            }
        }
        i += 1;
    }
    match field(v, "command")? {
        "promote" => {
            dest = format!("group:{}", new_id());
            rows.push(
                json!({"kind":"project","created":now,"name":root["title"],"body":"","id":dest,"revision":1}),
            );
            for item in tree {
                let mut next = item.clone();
                crate::tasks::change(&mut next, "project", now, &json!(dest), 0)?;
                if item == root {
                    next["parentID"] = Value::Null;
                }
                record(item, &mut next, now);
                rows.push(next);
            }
        }
        "copyTree" => {
            let ids: HashMap<_, _> = tree
                .iter()
                .map(|r| (r["id"].as_str().unwrap(), new_id()))
                .collect();
            dest = ids[dest.as_str()].clone();
            for item in tree {
                let mut copy = crate::tasks::duplicate(item, &ids[field(item, "id")?], now)?;
                copy["parentID"] = json!(item["parentID"].as_str().and_then(|id| ids.get(id)));
                copy["dependencies"] = json!(item["dependencies"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|d| ids.get(d.as_str()?))
                    .collect::<Vec<_>>());
                for key in [
                    "taskDate",
                    "planned",
                    "date",
                    "reminder",
                    "alertMinutes",
                    "snoozedUntil",
                    "start",
                    "recurrence",
                ] {
                    copy[key] = Value::Null;
                }
                crate::recurrence::reset_document(&mut copy)?;
                rows.push(copy);
            }
        }
        "checklist" => {
            let mut parent = root.clone();
            let mut body = String::new();
            let rich = (matches!(root["richVersion"].as_u64(), Some(2 | 3)))
                .then(|| crate::rich::Fragment::from_row(root))
                .transpose()?;
            let mut remaining = crate::rich::Fragment::default();
            let mut pos = 0;
            let mut fence = false;
            for line in field(root, "body")?.split_inclusive('\n') {
                let start = pos;
                pos += line.encode_utf16().count();
                let text = line.trim();
                let protected = rich.as_ref().is_some_and(|doc| {
                    doc.marks.iter().any(|r| {
                        matches!(r.kind.as_str(), "fence" | "url")
                            && r.start < pos
                            && r.start + r.length > start
                    })
                });
                if text.starts_with("```") || text.starts_with("~~~") {
                    fence = !fence
                }
                let Some(title) = crate::lists::Block::parse(text)
                    .filter(|(b, _)| b.kind == "check" && !b.checked)
                    .map(|(_, n)| &text[n..])
                    .or_else(|| text.strip_prefix("☐ "))
                    .filter(|s| {
                        !protected
                            && !s.contains('\u{fffc}')
                            && !fence
                            && !s.trim().is_empty()
                            && !s.contains("haru-file:")
                    })
                else {
                    if let Some(doc) = &rich {
                        remaining.extend(doc, start, pos, line);
                    }
                    body.push_str(line);
                    continue;
                };
                rows.push(json!({"id":new_id(),"revision":1,"title":title,"body":"","created":now,"modified":now,"project":"","links":[],"pinned":false,"trashed":false,"parentID":root["id"],"collectionID":root["collectionID"],"position":rows.len()}));
            }
            if rows.is_empty() {
                return Err("No unchecked checklist items found.".into());
            }
            if rich.is_some() {
                remaining.write_document(&mut parent)?;
            } else {
                parent["body"] = json!(body);
            }
            parent["modified"] = now.into();
            parent["revision"] = json!(root["revision"].as_i64().unwrap() + 1);
            rows.push(parent);
        }
        "merge" => {
            let target = all
                .iter()
                .find(|r| {
                    r["id"] == v["destination"]
                        && r["trashed"] == false
                        && r["duplicateOf"].is_null()
                        && r["canceled"].is_null()
                })
                .ok_or("Choose an active original task")?;
            if seen.contains(field(target, "id")?)
                || root["completed"].is_number()
                || !root["duplicateOf"].is_null()
            {
                return Err("Choose an independent original task".into());
            }
            if v["targetRevision"].is_number() && v["targetRevision"] != target["revision"] {
                return Err(crate::Error::Conflict("Original changed. Choose it again."));
            }
            let mut original = target.clone();
            if matches!(target["richVersion"].as_u64(), Some(2 | 3))
                || matches!(root["richVersion"].as_u64(), Some(2 | 3))
            {
                let mut combined = crate::rich::Fragment::from_row(target)?;
                combined.push("\n\n", None);
                combined.push(field(root, "title")?, Some(("heading", "3")));
                combined.push("\n", None);
                let source = crate::rich::Fragment::from_row(root)?;
                for (_, id) in &source.embeds {
                    if let Some(file) = root["attachments"].get(id) {
                        if original["attachments"].get(id).is_some_and(|v| v != file) {
                            return Err("Conflicting attachment IDs".into());
                        }
                        original["attachments"][id] = file.clone();
                    }
                }
                combined.append(&source);
                combined.write_document(&mut original)?;
            } else {
                original["body"] = json!(format!(
                    "{}\n\n### {}\n{}",
                    field(target, "body")?,
                    field(root, "title")?,
                    field(root, "body")?
                ));
            }
            original["modified"] = now.into();
            original["revision"] = json!(target["revision"].as_i64().unwrap() + 1);
            let mut duplicate = root.clone();
            crate::tasks::change(&mut duplicate, "cancel", now, &Value::Null, 0)?;
            duplicate["duplicateOf"] = target["id"].clone();
            rows.push(duplicate);
            rows.push(original);
            for r in all.iter().filter(|r| r["trashed"] == false) {
                if r["id"] == root["id"] {
                    continue;
                }
                let deps = r["dependencies"]
                    .as_array()
                    .is_some_and(|d| d.contains(&root["id"]));
                if !deps && r["parentID"] != root["id"] {
                    continue;
                }
                if r == target {
                    return Err("The original depends on this task".into());
                }
                let mut next = r.clone();
                if deps {
                    let mut list = r["dependencies"].as_array().unwrap().clone();
                    list.retain(|d| *d != root["id"]);
                    if !list.contains(&target["id"]) {
                        list.push(target["id"].clone())
                    }
                    next["dependencies"] = json!(list);
                }
                if r["parentID"] == root["id"] {
                    next["parentID"] = target["id"].clone()
                }
                next["modified"] = now.into();
                next["revision"] = json!(r["revision"].as_i64().unwrap() + 1);
                rows.push(next);
            }
            dest = field(target, "id")?.into();
        }
        _ => return Err("Unknown task action".into()),
    }
    Ok((dest, rows))
}

pub fn merge_tag(tag: &Value, all: Vec<Value>) -> Result<Vec<Value>> {
    let from = field(tag, "id")?;
    let to = field(tag, "mergedInto")?;
    if from == to
        || !all.iter().any(|v| {
            v["kind"] == "tag" && v["id"] == to && v["retired"] != true && v["mergedInto"].is_null()
        })
        || all
            .iter()
            .any(|v| v["kind"] == "tag" && v["parentID"] == from)
    {
        return Err("Choose an active tag and move child tags first".into());
    }
    fn redirect(rule: &mut Value, from: &str, to: &str) {
        if rule["field"] == "tag" && rule["value"] == from {
            rule["value"] = json!(to)
        }
        if let Some(children) = rule.get_mut("children").and_then(Value::as_array_mut) {
            for child in children {
                redirect(child, from, to)
            }
        }
    }
    let mut changes = vec![];
    for mut row in all {
        if row["kind"] == "search" {
            let before = row["filter"].clone();
            if row["filter"]["tag"] == from {
                row["filter"]["tag"] = json!(to)
            }
            if let Some(rule) = row["filter"].get_mut("rule") {
                redirect(rule, from, to)
            }
            if row["filter"] == before {
                continue;
            }
        } else if row["tagIDs"]
            .as_array()
            .is_some_and(|v| v.contains(&json!(from)))
        {
            let tags = row["tagIDs"].as_array_mut().unwrap();
            tags.retain(|v| v != from);
            if !tags.contains(&json!(to)) {
                tags.push(json!(to));
            }
        } else {
            continue;
        }
        row["revision"] = json!(row["revision"]
            .as_i64()
            .and_then(|n| n.checked_add(1))
            .ok_or("Invalid revision")?);
        changes.push(row);
    }
    changes.push(tag.clone());
    Ok(changes)
}

pub fn delete_tag(tag: &Value, all: Vec<Value>) -> Result<Vec<Value>> {
    let target = field(tag, "id")?;
    if all
        .iter()
        .any(|v| v["kind"] == "tag" && v["parentID"] == target && v["removed"] != true)
    {
        return Err("Move or remove child tags first".into());
    }
    let mut changes = vec![];
    for mut row in all {
        if row["kind"] == "search" {
            if row["filter"]["tag"] == target {
                if let Some(obj) = row["filter"].as_object_mut() {
                    obj.remove("tag");
                }
            } else {
                continue;
            }
        } else if row["tagIDs"]
            .as_array()
            .is_some_and(|v| v.contains(&json!(target)))
        {
            let tags = row["tagIDs"].as_array_mut().unwrap();
            tags.retain(|v| v != target);
        } else {
            continue;
        }
        row["revision"] = json!(row["revision"]
            .as_i64()
            .and_then(|n| n.checked_add(1))
            .ok_or("Invalid revision")?);
        changes.push(row);
    }
    changes.push(tag.clone());
    Ok(changes)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tasks::{change, plan};
    #[test]
    fn board_transition_is_one_revision_and_stops_timer() {
        let mut row = json!({"id":"a","revision":7,"focusStart":4,"trashed":false});
        let done = json!({"id":"published","category":"done"});
        change(&mut row, "stage", 10., &done, 0).unwrap();
        assert_eq!(row["revision"], 8);
        assert_eq!(row["completed"], 10.);
        assert_eq!(row["sessions"][0]["end"], 10.);
        assert_eq!(stage(&row, std::slice::from_ref(&done)), "published");
        change(
            &mut row,
            "stage",
            11.,
            &json!({"id":"dropped","category":"canceled"}),
            0,
        )
        .unwrap();
        assert!(row["completed"].is_null());
        assert_eq!(row["canceled"], 11.);
        change(
            &mut row,
            "stage",
            12.,
            &json!({"id":"ready","category":"ready"}),
            0,
        )
        .unwrap();
        assert!(row["completed"].is_null() && row["canceled"].is_null());
    }
    #[test]
    fn recurring_board_completion_advances_only_once() {
        let mut r = json!({"id":"a","revision":1,"trashed":false,"recurrence":{"unit":"day","zone":"UTC","anchor":10,"cursor":10,"index":0,"interval":1,"days":1,"after":false,"reset":false}});
        change(
            &mut r,
            "stage",
            10.,
            &json!({"category":"done","id":"done"}),
            0,
        )
        .unwrap();
        assert!(r["completed"].is_null() && r["status"].is_null());
        assert_eq!(r["history"].as_array().unwrap().len(), 1);
        assert_eq!(r["revision"], 2);
    }
    #[test]
    fn nested_filters_calendar_bounds_and_independent_rollups() {
        let mut query = json!({"scope":"Project","dayEnd":86400,"dates":{"0":3600,"1":86400},"includeClosed":true,
            "rule":{"op":"all","children":[{"field":"date","op":"is","value":"0"},{"op":"any","children":[{"field":"priority","value":"3"},{"field":"tag","value":"skip","exclude":true}]}]},
            "rows":[{"id":"a","date":3600,"priority":3,"tagIDs":["skip"],"completed":11,"collectionID":"p","effort":3},
            {"id":"b","date":86399,"collectionID":"p","effort":1},{"id":"c","date":86400,"dependencies":["b"]}]});
        let p = plan(&query).unwrap();
        assert_eq!(p["order"], json!(["a", "b"]));
        assert_eq!(p["effort"]["p"], json!([3, 4]));
        assert_eq!(p["reverse"]["b"], json!(["c"]));
        query["includeClosed"] = json!(false);
        assert_eq!(plan(&query).unwrap()["order"], json!(["b"]));
    }
    #[test]
    fn checklist_preserves_fences_media_and_checked_text() {
        let r = json!({"id":"a","revision":1,"trashed":false,"body":"# Demo\n- [ ] new\n- [x] old\n```\n- [ ] code\n```\n- [ ] [file](haru-file:x)\n"});
        let (_, rows) = restructure(
            vec![r],
            &json!({"id":"a","revision":1,"now":1,"command":"checklist"}),
            || "b".into(),
        )
        .unwrap();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0]["title"], "new");
        assert_eq!(
            rows[1]["body"],
            "# Demo\n- [x] old\n```\n- [ ] code\n```\n- [ ] [file](haru-file:x)\n"
        );
    }
    #[test]
    fn merge_redirects_without_deleting_original_data() {
        let rows = vec![
            json!({"id":"a","revision":1,"title":"Details","body":"Keep","trashed":false}),
            json!({"id":"b","revision":1,"body":"Original","trashed":false}),
            json!({"id":"c","revision":1,"dependencies":["a","b"],"parentID":"a","trashed":false}),
        ];
        let (_, next) = restructure(
            rows,
            &json!({"id":"a","revision":1,"destination":"b","now":2,"command":"merge"}),
            String::new,
        )
        .unwrap();
        assert_eq!(next[0]["duplicateOf"], "b");
        assert!(next[1]["body"].as_str().unwrap().contains("Keep"));
        assert_eq!(next[2]["dependencies"], json!(["b"]));
        assert_eq!(next[2]["parentID"], "b");
    }
    #[test]
    fn tag_color_and_delete_tag_cleanup() {
        let valid_tag = json!({"id":"group:t1","kind":"tag","name":"Backend","body":"","color":"blue","revision":1});
        crate::organization::check(crate::Domain::Tasks, &valid_tag).unwrap();
        let bad_color = json!({"id":"group:t1","kind":"tag","name":"Backend","body":"","color":"","revision":1});
        assert!(crate::organization::check(crate::Domain::Tasks, &bad_color).is_err());

        let deleted = json!({"id":"group:t1","kind":"tag","name":"Backend","body":"","removed":true,"revision":2});
        crate::organization::check(crate::Domain::Tasks, &deleted).unwrap();
        let all = vec![
            json!({"id":"a","revision":1,"tagIDs":["group:t1","group:t2"]}),
            json!({"id":"group:s1","kind":"search","name":"View","body":"","revision":1,"filter":{"text":"","tag":"group:t1"}}),
            valid_tag,
        ];
        let changes = delete_tag(&deleted, all).unwrap();
        assert_eq!(changes.len(), 3);
        assert_eq!(changes[0]["tagIDs"], json!(["group:t2"]));
        assert!(changes[1]["filter"]["tag"].is_null());
        assert_eq!(changes[2]["removed"], json!(true));
    }
    #[test]
    fn optional_workflow_inheritance_and_status_conversion() {
        let stages = json!([
            {"id":"backlog","name":"Backlog","category":"backlog","color":"gray","hidden":false},
            {"id":"ready","name":"Todo","category":"ready","color":"blue","hidden":false},
            {"id":"started","name":"In progress","category":"started","color":"orange","hidden":false},
            {"id":"done","name":"Done","category":"done","color":"mint","hidden":false},
            {"id":"canceled","name":"Canceled","category":"canceled","color":"gray","hidden":false}
        ]);
        let plain = json!({"id":"group:plain","kind":"project","name":"Life"});
        let disabled = json!({
            "id":"group:disabled","kind":"project","name":"Personal",
            "planning":{"workflowEnabled":false,"stages":[],"milestones":[]}
        });
        let enabled = json!({
            "id":"group:dev","kind":"project","name":"Haru Suite",
            "planning":{"workflowEnabled":true,"workflowScheme":"development","stages":stages,"milestones":[]}
        });
        let child = json!({
            "id":"group:tasks","kind":"project","name":"Tasks",
            "parentID":"group:dev",
            "inheritSettings":{"workflow":true}
        });
        assert!(!has_workflow(&plain));
        assert!(!has_workflow(&disabled));
        assert!(has_workflow(&enabled));
        validate(&disabled).unwrap();
        validate(&enabled).unwrap();

        let all = vec![plain, disabled, enabled, child];
        assert!(effective_stages(&all, None).is_none());
        assert!(effective_stages(&all, Some("group:plain")).is_none());
        assert!(effective_stages(&all, Some("group:disabled")).is_none());
        assert_eq!(effective_stages(&all, Some("group:dev")).unwrap().len(), 5);
        assert_eq!(
            effective_stages(&all, Some("group:tasks")).unwrap().len(),
            5
        );

        let dev_stages = effective_stages(&all, Some("group:dev")).unwrap();

        // Regular incomplete -> workflow => default open ("ready")
        let mut row = json!({"id":"t1","completed":null,"canceled":null,"status":null});
        convert_status_for_destination(&mut row, Some(dev_stages));
        assert_eq!(row["status"], "ready");

        // Regular complete -> workflow => default done ("done")
        let mut done_row = json!({"id":"t2","completed":100.0,"canceled":null,"status":null});
        convert_status_for_destination(&mut done_row, Some(dev_stages));
        assert_eq!(done_row["status"], "done");

        // Workflow -> same scheme preserves "started"
        let mut active_row = json!({"id":"t3","completed":null,"canceled":null,"status":"started"});
        convert_status_for_destination(&mut active_row, Some(dev_stages));
        assert_eq!(active_row["status"], "started");

        // Workflow -> no scheme clears status while keeping completed/canceled timestamps
        convert_status_for_destination(&mut active_row, None);
        assert!(active_row["status"].is_null());
        convert_status_for_destination(&mut done_row, None);
        assert!(done_row["status"].is_null());
        assert_eq!(done_row["completed"], 100.0);
    }
}
