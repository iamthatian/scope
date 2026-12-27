use crate::{field, organization::schedule, Result};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashSet};

// Closed records stay out of ordinary lists. A saved view can explicitly
// request a completed/canceled stage, including a custom project stage.
fn requested_stages<'a>(
    rule: &'a Value,
    inverted: bool,
    out: &mut std::collections::BTreeSet<&'a str>,
) {
    let inverted = inverted != (rule["exclude"] == true);
    if let Some(children) = rule["children"].as_array() {
        for r in children {
            requested_stages(r, inverted, out);
        }
    } else if !inverted && rule["field"] == "status" {
        if let Some(id) = rule["value"].as_str() {
            out.insert(id);
        }
    }
}

pub(crate) type SequentialHeads<'a> = BTreeMap<(&'a str, Option<&'a str>), (u64, &'a str)>;

pub(crate) fn sequential_heads<'a>(
    rows: &'a [Value],
    sequential: &HashSet<&str>,
) -> Result<SequentialHeads<'a>> {
    let mut first = BTreeMap::new();
    for row in rows {
        if row["trashed"] == true || row["completed"].is_number() || row["canceled"].is_number() {
            continue;
        }
        if let Some(project) = row["collectionID"]
            .as_str()
            .filter(|id| sequential.contains(*id))
        {
            let key = (project, row["parentID"].as_str());
            let candidate = (
                row["position"].as_u64().unwrap_or(u64::MAX),
                field(row, "id")?,
            );
            let best = first.entry(key).or_insert(candidate);
            *best = (*best).min(candidate);
        }
    }
    Ok(first)
}

// The platform supplies the calendar boundary. All scope and tree rules are
// shared, including when a filtered-out or late-arriving parent is absent.
pub fn plan(request: &Value) -> Result<Value> {
    let rows = request["rows"].as_array().ok_or("Missing tasks")?;
    plan_rows(request, rows, false)
}

// The native list can omit default depth and stage. Public clients receive
// complete maps, including zero depth and ready.
pub fn plan_rows(request: &Value, rows: &[Value], compact: bool) -> Result<Value> {
    let end = request["dayEnd"]
        .as_f64()
        .ok_or("Missing calendar boundary")?;
    let scope = field(request, "scope")?;
    let mut requested = std::collections::BTreeSet::new();
    requested_stages(&request["rule"], false, &mut requested);
    let mut visible = BTreeMap::new();
    let mut counts = BTreeMap::<&str, [usize; 2]>::new();
    let finished: HashSet<_> = rows
        .iter()
        .filter(|r| r["completed"].is_number() && r["trashed"] != true)
        .filter_map(|r| r["id"].as_str())
        .collect();
    let sequential: HashSet<_> = request["sequential"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .collect();
    let first = sequential_heads(rows, &sequential)?;
    let dag = crate::graph::Dependencies::new(rows);
    let mut blocked = Vec::new();
    let mut matrix: [Vec<&str>; 4] = Default::default();
    let mut alerts = BTreeMap::new();
    let mut reminders = BTreeMap::new();
    let mut places = BTreeMap::new();
    for row in rows {
        let id = field(row, "id")?;
        let done = row["completed"].is_number();
        let trash = row["trashed"] == true;
        let date = schedule(row, end);
        let canceled = row["canceled"].is_number();
        let deferred = row["collectionID"]
            .as_str()
            .and_then(|p| first.get(&(p, row["parentID"].as_str())))
            .is_some_and(|(_, current)| *current != id);
        let waiting =
            deferred || row["waiting"] == true || dag.effective(row).any(|d| !finished.contains(d));
        if !trash && !done && !canceled {
            matrix[crate::productivity::quadrant(row, end)].push(id);
            let mut dates = Vec::new();
            if let Some(at) = row["reminder"].as_f64() {
                dates.push(at);
                for minutes in alert_minutes(row)? {
                    dates.push(at - 60. * minutes as f64);
                }
            }
            if let Some(at) = row["snoozedUntil"].as_f64() {
                dates.push(at);
            }
            if !dates.is_empty() {
                dates.sort_by(f64::total_cmp);
                dates.dedup();
                alerts.insert(id, dates);
            }
        }
        if !trash && !done && !canceled && row["reminder"].is_number() {
            reminders.insert(id, &row["reminder"]);
        }
        if !trash && !done && !canceled && row["placeAlert"].is_object() {
            places.insert(id, &row["placeAlert"]);
        }
        if waiting && !trash && !done && !canceled {
            blocked.push(id);
        }
        let later = row["someday"] == true;
        if !trash && !canceled {
            if let Some(group) = row["collectionID"].as_str() {
                let count = counts.entry(group).or_default();
                count[0] += usize::from(done);
                count[1] += 1;
            }
        }
        let explicitly_closed =
            (done || canceled) && matches!(scope, "All" | "Project") && !requested.is_empty() && {
                let defs = &request["workflows"];
                let stages = defs[row["collectionID"].as_str().unwrap_or("")]
                    .as_array()
                    .or_else(|| defs[""].as_array())
                    .map(Vec::as_slice)
                    .unwrap_or_default();
                requested.contains(crate::workflow::stage(row, stages))
            };
        if trash != (scope == "Trash")
            || (!trash
                && !explicitly_closed
                && request["includeClosed"] != true
                && (canceled != (scope == "Canceled") || !canceled && done != (scope == "Done")))
        {
            continue;
        }
        let include = match scope {
            "Inbox" => row["collectionID"].is_null(),
            "Waiting" => waiting,
            "Someday" => later,
            "Today" => {
                let deadline_end = row["collectionID"]
                    .as_str()
                    .and_then(|project| request["deadlineEnds"][project].as_f64())
                    .unwrap_or(end);
                !later
                    && (date.is_some_and(|d| d < end)
                        || row["date"].as_f64().is_some_and(|d| d < deadline_end))
            }
            "Upcoming" => !later && date.is_some_and(|d| d >= end),
            "Anytime" => !later && !waiting && row["start"].as_f64().is_none_or(|d| d < end),
            "Done" | "Canceled" | "Trash" | "All" | "Project" => true,
            _ => return Err("Unknown task scope".into()),
        };
        if include {
            visible.insert(id, (row, date));
        }
    }
    let mut context = crate::workflow::Context {
        blocked: blocked.iter().copied().collect(),
        blocking: HashSet::new(),
        children: Default::default(),
        dates: &request["dates"],
    };
    let mut stages = BTreeMap::new();
    let mut milestones = std::collections::HashMap::<&str, [usize; 2]>::new();
    let mut effort = BTreeMap::<&str, [u64; 2]>::new();
    let mut reverse = BTreeMap::<&str, Vec<&str>>::new();
    for row in rows {
        if row["trashed"] == true {
            continue;
        }
        let id = field(row, "id")?;
        let project = row["collectionID"].as_str().unwrap_or("");
        let defs = request["workflows"][project]
            .as_array()
            .or_else(|| request["workflows"][""].as_array())
            .map(Vec::as_slice)
            .unwrap_or_default();
        let stage = crate::workflow::stage(row, defs);
        if !compact || stage != "ready" {
            stages.insert(id, stage);
        }
        if row["canceled"].is_number() {
            continue;
        }
        let done = usize::from(row["completed"].is_number());
        for (key, map) in [
            ("parentID", &mut context.children),
            ("milestoneID", &mut milestones),
        ] {
            if let Some(p) = row[key].as_str() {
                let count = map.entry(p).or_default();
                count[0] += done;
                count[1] += 1;
            }
        }
        let weight = row["effort"].as_u64().unwrap_or(1);
        let sum = effort.entry(project).or_default();
        sum[0] += weight * done as u64;
        sum[1] += weight;
        for dep in dag.effective(row) {
            reverse.entry(dep).or_default().push(id);
            if done == 0 && !finished.contains(dep) {
                context.blocking.insert(dep);
            }
        }
    }
    if let Some(rule) = request.get("rule").filter(|rule| !rule.is_null()) {
        visible.retain(|id, (row, _)| {
            context.matches(rule, row, stages.get(id).copied().unwrap_or("ready"))
        });
    }
    let mut by_parent = BTreeMap::<Option<&str>, Vec<&str>>::new();
    if visible.values().any(|(row, _)| row["parentID"].is_string()) {
        let mut parents = BTreeMap::new();
        for (&id, (row, _)) in &visible {
            let parent = row["parentID"].as_str().filter(|p| visible.contains_key(p));
            parents.insert(id, parent);
        }
        // Concurrent, individually legal moves may form a cycle. Resolve only in
        // the view, retaining the original operations for subsequent edits.
        let mut visited = HashSet::new();
        for &id in visible.keys() {
            let mut path = Vec::new();
            let mut offsets = BTreeMap::new();
            let mut cur = Some(id);
            while let Some(at) = cur {
                if let Some(&offset) = offsets.get(at) {
                    if let Some(&root) = path[offset..].iter().min() {
                        parents.insert(root, None);
                    }
                    break;
                }
                if !visited.insert(at) {
                    break;
                }
                offsets.insert(at, path.len());
                path.push(at);
                cur = parents[at];
            }
        }
        for (id, parent) in parents {
            by_parent.entry(parent).or_default().push(id)
        }
    } else {
        by_parent.insert(None, visible.keys().copied().collect());
    }
    for children in by_parent.values_mut() {
        children.sort_by(|a, b| {
            let (x, dx) = visible[a];
            let (y, dy) = visible[b];
            if let Some(key) = request["sort"].as_str().filter(|k| {
                matches!(
                    *k,
                    "priority" | "planned" | "date" | "duration" | "effort" | "modified"
                )
            }) {
                let rank = |r: &Value| {
                    r[key]
                        .as_f64()
                        .map(|n| {
                            if matches!(key, "priority" | "modified" | "effort") {
                                -n
                            } else {
                                n
                            }
                        })
                        .unwrap_or(f64::INFINITY)
                };
                let diff = rank(x).total_cmp(&rank(y));
                if !diff.is_eq() {
                    return diff;
                }
            }
            if scope == "Today" {
                let rank = |v: &Value| v["todayRank"].as_f64().unwrap_or(f64::INFINITY);
                let order = rank(x).total_cmp(&rank(y));
                if !order.is_eq() {
                    return order;
                }
            }
            if scope == "Project" {
                let rank = |r: &Value| r["position"].as_u64().unwrap_or(u64::MAX);
                return rank(x).cmp(&rank(y)).then_with(|| a.cmp(b));
            }
            (y["pinned"] == true)
                .cmp(&(x["pinned"] == true))
                .then_with(|| {
                    if scope == "Done" {
                        return y["completed"]
                            .as_f64()
                            .partial_cmp(&x["completed"].as_f64())
                            .unwrap();
                    }
                    dx.unwrap_or(f64::INFINITY)
                        .total_cmp(&dy.unwrap_or(f64::INFINITY))
                })
                .then_with(|| a.cmp(b))
        });
    }
    let mut stack: Vec<_> = by_parent
        .remove(&None)
        .unwrap_or_default()
        .into_iter()
        .rev()
        .map(|id| (id, 0usize))
        .collect();
    let mut upcoming = BTreeMap::new();
    let mut order = vec![];
    let mut depth = BTreeMap::new();
    while let Some((id, n)) = stack.pop() {
        if scope == "Upcoming" {
            if let Some(date) = visible[id].1 {
                upcoming.insert(id, date);
            }
        }
        order.push(id);
        if n != 0 || !compact {
            depth.insert(id, n);
        }
        if let Some(children) = by_parent.remove(&Some(id)) {
            stack.extend(children.into_iter().rev().map(|c| (c, n + 1)))
        }
    }
    Ok(
        json!({"dependencyConflicts":dag.conflicts,"requestedStages":requested,"stages":stages,"reverse":reverse,"children":context.children,"milestones":milestones,"effort":effort,"order":order,"upcoming":upcoming,"depth":depth,"progress":counts,"blocked":blocked,"matrix":matrix,"alerts":alerts,"reminders":reminders,"places":places}),
    )
}

#[test]
fn upcoming_uses_the_same_day_for_filtering_and_grouping() {
    let list = plan(&json!({"scope":"Upcoming","dayEnd":10,"rows":[
        {"id":"a","start":24,"planned":14,"date":18},
        {"id":"b","start":16},
        {"id":"c","planned":11,"date":9}
    ]}))
    .unwrap();
    assert_eq!(list["upcoming"], json!({"a":18.0,"b":16.0}));
}

#[test]
fn cycle_and_progress() {
    let mut req = json!({"scope":"All","dayEnd":10,"rows":[
        {"id":"b","parentID":"a","collectionID":"p"},
        {"id":"a","parentID":"b","collectionID":"p","planned":8},
        {"id":"c","parentID":"b","collectionID":"p","completed":5}
    ]});
    let list = plan(&req).unwrap();
    assert_eq!(list["order"], json!(["a", "b"]));
    assert_eq!(list["depth"]["b"], 1);
    assert_eq!(list["progress"]["p"], json!([1, 3]));
    req["scope"] = json!("Today");
    assert_eq!(plan(&req).unwrap()["order"], json!(["a"]));
}

pub fn capture_titles(input: &str) -> Vec<String> {
    input
        .lines()
        .map(str::trim)
        .filter_map(|line| {
            let title = crate::lists::Block::parse(line)
                .map(|(_, n)| line[n..].trim())
                .unwrap_or(line);
            (!title.is_empty()).then(|| title.to_owned())
        })
        .collect()
}

pub fn duplicate(original: &Value, id: &str, now: f64) -> Result<Value> {
    if original.get("kind").is_some() || original["trashed"] != false || id.is_empty() {
        return Err("Cannot duplicate this task".into());
    }
    let mut copy = original.clone();
    copy["id"] = json!(id);
    copy["revision"] = json!(1);
    copy["modified"] = json!(now);
    copy["created"] = json!(now);
    copy["links"] = json!([]);
    copy.as_object_mut()
        .ok_or("Invalid task")?
        .remove("completed");
    for key in [
        "pomodoro",
        "snoozedUntil",
        "githubWatch",
        "githubState",
        "githubURL",
        "activity",
        "duplicateOf",
        "status",
        "placeAlert",
        "history",
        "focusStart",
        "sessions",
        "position",
        "canceled",
        "todayRank",
        "boardRank",
    ] {
        copy.as_object_mut().unwrap().remove(key);
    }
    if !copy["recurrence"].is_null() {
        copy["recurrence"]["index"] = json!(0);
    }
    Ok(copy)
}

#[test]
fn closed_cards_require_an_explicit_filter_and_are_never_available() {
    let mut q = json!({"scope":"Project","dayEnd":10,"rows":[{"id":"a","completed":1,"status":"printed","collectionID":"p"},{"id":"b","canceled":2},{"id":"c"}],
       "workflows":{"p":[{"id":"printed","name":"Printed","category":"done"}]},"rule":{"op":"any","children":[{"field":"status","value":"printed"},{"field":"status","value":"canceled"}]}});
    let result = plan(&q).unwrap();
    assert_eq!(result["order"], json!(["a", "b"]));
    q["rule"] = json!({"field":"available"});
    q["includeClosed"] = json!(true);
    assert_eq!(plan(&q).unwrap()["order"], json!(["c"]));
}
#[test]
fn deadline_preview_preserves_planning_and_someday() {
    let mut request = json!({"scope":"Today","dayEnd":10,"rows":[{"id":"a","collectionID":"p","date":12},{"id":"b","collectionID":"p","date":13},{"id":"c","collectionID":"p","date":12,"someday":true},{"id":"d","collectionID":"q","date":12}]});
    assert_eq!(plan(&request).unwrap()["order"], json!([]));
    request["deadlineEnds"] = json!({"p":13});
    assert_eq!(plan(&request).unwrap()["order"], json!(["a"]));
    request["scope"] = json!("Upcoming");
    assert!(plan(&request).unwrap()["order"]
        .as_array()
        .unwrap()
        .contains(&json!("a")));
}

#[test]
fn pasted_titles_and_duplicates() {
    assert_eq!(
        capture_titles("1. one\r\n\n- [ ] 두 번째\n   • 🌱\nplain"),
        vec!["one", "두 번째", "🌱", "plain"]
    );
    let original = json!({"id":"a","revision":7,"trashed":false,"completed":10,"links":[{"id":"l"}],"collectionID":"group:p"});
    let copy = duplicate(&original, "b", 11.).unwrap();
    assert!(copy["completed"].is_null());
    assert_eq!(copy["collectionID"], "group:p");
    assert_eq!(copy["links"], json!([]));
    assert_eq!(original["completed"], 10);
}

pub fn validate_task(row: &Value) -> Result<()> {
    if !row["placeAlert"].is_null() {
        let p = &row["placeAlert"];
        if !p["latitude"].as_f64().is_some_and(|x| x.abs() <= 90.)
            || !p["longitude"].as_f64().is_some_and(|x| x.abs() <= 180.)
            || !p["radius"]
                .as_u64()
                .is_some_and(|x| (100..=2000).contains(&x))
            || !p["leaving"].is_boolean()
        {
            return Err("Invalid reminder region".into());
        }
    }
    crate::recurrence::check(row)?;
    if let Some(sessions) = row.get("sessions") {
        for session in sessions.as_array().ok_or("Invalid sessions")? {
            if session["end"].as_f64().ok_or("Invalid session")?
                < session["start"].as_f64().ok_or("Invalid start")?
            {
                return Err("Negative work interval".into());
            }
        }
    }
    if !row["focusStart"].is_null() && !row["focusStart"].is_number() {
        return Err("Invalid timer".into());
    }

    if !row["pomodoro"].is_null()
        && (!row["focusStart"].is_number()
            || !row["pomodoro"]
                .as_u64()
                .is_some_and(|m| (1..=120).contains(&m)))
    {
        return Err("Invalid Pomodoro timer".into());
    }
    alert_minutes(row)?;
    for key in ["reminder", "snoozedUntil", "canceled", "todayRank"] {
        if !row[key].is_null() && !row[key].is_number() {
            return Err(format!("Invalid {key}").into());
        }
    }
    for key in ["milestoneID", "duplicateOf", "githubURL"] {
        if !row[key].is_null() && !row[key].is_string() {
            return Err("Invalid task reference".into());
        }
    }
    if !row["created"].is_null() && !row["created"].is_number() {
        return Err("Invalid creation date".into());
    }
    if !row["githubState"].is_null()
        && !matches!(
            row["githubState"].as_str(),
            Some("merged" | "completed" | "open" | "closed")
        )
    {
        return Err("Invalid GitHub state".into());
    }
    for key in ["waiting", "someday", "autoFinish", "githubWatch"] {
        if !row[key].is_null() && !row[key].is_boolean() {
            return Err(format!("Invalid {key}").into());
        }
    }
    if let Some(deps) = row.get("dependencies") {
        let mut seen = HashSet::from([field(row, "id")?]);
        for dep in deps.as_array().ok_or("Invalid dependencies")? {
            if !seen.insert(
                dep.as_str()
                    .filter(|s| !s.is_empty())
                    .ok_or("Invalid dependency")?,
            ) {
                return Err("Duplicate or self dependency".into());
            }
        }
    }
    Ok(())
}

pub fn change(row: &mut Value, command: &str, now: f64, value: &Value, rank: usize) -> Result<()> {
    if row["trashed"] != false || row.get("kind").is_some() {
        return Err("Task unavailable".into());
    }
    if matches!(command, "cancel" | "trash" | "toggle" | "skip") {
        row.as_object_mut()
            .ok_or("Invalid task")?
            .remove("snoozedUntil");
    }
    if matches!(command, "stop" | "toggle" | "cancel" | "trash" | "skip") {
        if let Some(start) = row["focusStart"].as_f64() {
            crate::productivity::record(row, start, now)?;
        } else if command == "stop" {
            return Err("Timer is not running".into());
        }
    }
    let revision = row["revision"].as_i64().ok_or("Invalid revision")?;
    match command {
        "stage" => crate::workflow::transition(row, value, now)?,
        "priority" => row["priority"] = value.clone(),
        "deadline" => row["date"] = value.clone(),
        "parent" => row["parentID"] = value.clone(),
        "milestone" => row["milestoneID"] = value.clone(),
        "require" | "release" => {
            let key = value.as_str().ok_or("Choose a task")?;
            let mut ids = row["dependencies"].as_array().cloned().unwrap_or_default();
            ids.retain(|v| v != key);
            if command == "require" {
                ids.push(value.clone())
            }
            row["dependencies"] = json!(ids);
        }
        "focus"
            if row["focusStart"].is_null()
                && row["completed"].is_null()
                && row["canceled"].is_null() =>
        {
            if !value.is_null() {
                let n = value.as_u64().ok_or("Invalid focus duration")?;
                crate::productivity::phases(now, n)?;
                row["pomodoro"] = json!(n);
            }
            row["focusStart"] = json!(now)
        }
        "stop" => {}
        "snooze" if row["completed"].is_null() && row["canceled"].is_null() => {
            let minutes = if value.is_null() {
                10
            } else {
                value
                    .as_u64()
                    .filter(|v| (1..=10080).contains(v))
                    .ok_or("Invalid snooze duration")?
            };
            row["snoozedUntil"] = json!(now + minutes as f64 * 60.);
        }
        "toggle" | "skip" if row["canceled"].is_null() => {
            crate::recurrence::toggle(row, now, command == "skip")?;
            row["status"] = Value::Null;
        }
        "importBlock" => crate::calendar::apply(row, value)?,
        "schedule" if value.is_number() || value.is_null() => {
            row["planned"] = value.clone();
            row["someday"] = json!(false);
        }
        "dependencies" if value.is_array() => row["dependencies"] = value.clone(),
        "position" => row["position"] = json!(rank),
        "boardRank" => row["boardRank"] = json!(rank),
        "rank" => row["todayRank"] = json!(rank),
        "cancel" if row["completed"].is_null() => row["canceled"] = json!(now),
        "restore" => {
            row["canceled"] = Value::Null;
            row["status"] = Value::Null;
            row["duplicateOf"] = Value::Null;
        }
        "trash" => row["trashed"] = json!(true),
        "project" => {
            row["status"] = Value::Null;
            row["milestoneID"] = Value::Null;
            row["collectionID"] = value.clone();
            row["project"] = json!("");
        }
        "repeat" if row["completed"].is_null() => {
            if !value.is_null() {
                let anchor = value["anchor"].as_f64().ok_or("Missing first date")?;
                row["planned"] = json!(anchor);
                row["recurrence"] = value.clone();
                row["recurrence"]["cursor"] = json!(anchor);
                row["recurrence"]["index"] = json!(0);
            } else {
                row["recurrence"] = Value::Null
            }
        }
        _ => return Err("Unsupported task change".into()),
    }
    row["modified"] = json!(now);
    row["revision"] = json!(revision.checked_add(1).ok_or("Invalid revision")?);
    Ok(())
}

#[test]
fn sequential_projects_only_offer_the_current_sibling() {
    let mut req = json!({"scope":"Anytime","dayEnd":20,"sequential":["p"],"rows":[{"id":"a","collectionID":"p","position":1},{"id":"b","collectionID":"p","position":0}]});
    assert_eq!(plan(&req).unwrap()["order"], json!(["b"]));
    req["rows"][1]["completed"] = json!(5);
    assert_eq!(plan(&req).unwrap()["order"], json!(["a"]));
}

#[test]
fn work_timer_stops_on_completion() {
    let mut row = json!({"id":"a","revision":1,"trashed":false});
    change(&mut row, "focus", 10., &Value::Null, 0).unwrap();
    assert!(change(&mut row, "focus", 11., &Value::Null, 0).is_err());
    change(&mut row, "toggle", 22., &Value::Null, 0).unwrap();
    assert_eq!(row["sessions"], json!([{"start":10.0,"end":22.0}]));
    assert!(row["focusStart"].is_null());
    assert!(duplicate(&row, "b", 24.).unwrap()["sessions"].is_null());
}

#[test]
fn alert_eligibility() {
    let mut t = json!({"id":"a","trashed":false,"revision":1,"placeAlert":{"latitude":37.5,"longitude":127.,"leaving":false,"radius":200}});
    validate_task(&t).unwrap();
    change(&mut t, "snooze", 4., &Value::Null, 0).unwrap();
    assert_eq!(t["snoozedUntil"], 604.);
    t["reminder"] = json!(3600.);
    t["alertMinutes"] = json!([5, 30]);
    change(&mut t, "snooze", 4., &json!(30), 0).unwrap();
    assert!(change(&mut t, "snooze", 4., &json!(0), 0).is_err());
    let query = |r: &Value| plan(&json!({"scope":"All","dayEnd":900,"rows":[r]})).unwrap();
    assert_eq!(
        query(&t)["alerts"]["a"],
        json!([1800., 1804., 3300., 3600.])
    );
    for invalid in [json!([5, 5]), json!([-1]), json!("oops")] {
        let mut bad = t.clone();
        bad["alertMinutes"] = invalid;
        assert!(validate_task(&bad).is_err());
    }
    assert_eq!(query(&t)["places"]["a"], t["placeAlert"]);
    assert!(duplicate(&t, "b", 3.).unwrap()["placeAlert"].is_null());
    change(&mut t, "toggle", 5., &Value::Null, 0).unwrap();
    assert_eq!(query(&t)["alerts"], json!({}));
    assert_eq!(query(&t)["places"], json!({}));
    assert!(change(&mut t, "snooze", 6., &Value::Null, 0).is_err());
    t["placeAlert"]["latitude"] = json!(91);
    assert!(validate_task(&t).is_err());
}

fn alert_minutes(row: &Value) -> Result<Vec<u64>> {
    if row["alertMinutes"].is_null() {
        return Ok(vec![]);
    }
    let mut result = vec![];
    for n in row["alertMinutes"].as_array().ok_or("Invalid alerts")? {
        let m = n
            .as_u64()
            .filter(|v| (1..=10080).contains(v))
            .ok_or("Invalid alert offset")?;
        if result.len() >= 8 || result.contains(&m) {
            return Err("Too many or duplicate alerts".into());
        }
        result.push(m);
    }
    Ok(result)
}
