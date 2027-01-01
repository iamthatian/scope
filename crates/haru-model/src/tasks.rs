use crate::task_date::{self, TaskDate};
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
    if rows.iter().any(|r| r["habitOwner"].is_string()) {
        let active: Vec<_> = rows
            .iter()
            .filter(|r| !r["habitOwner"].is_string())
            .cloned()
            .collect();
        return plan_rows(request, &active, compact);
    }
    let (projected, roots) = crate::hierarchy::project_tasks(std::borrow::Cow::Borrowed(rows));
    let mut plan = plan_projected(request, &projected, compact)?;
    if !roots.is_empty() {
        plan["projectionRoots"] = json!(roots);
    }
    Ok(plan)
}

fn plan_projected(request: &Value, rows: &[Value], compact: bool) -> Result<Value> {
    let end = request["dayEnd"]
        .as_f64()
        .ok_or("Missing calendar boundary")?;
    let scope = field(request, "scope")?;
    let mut requested = std::collections::BTreeSet::new();
    requested_stages(&request["rule"], false, &mut requested);
    // Flat lists can sort once for both views. Only send the positions of
    // missing rows. With parents, including closed rows can reorder subtrees.
    let board_delta = compact
        && request["boardDelta"] == true
        && request["boardOnly"] != true
        && request["includeClosed"] != true
        && matches!(scope, "Project" | "All" | "Inbox" | "Today" | "Upcoming")
        && request["rule"].is_null()
        && !rows.iter().any(|row| row["parentID"].is_string());
    let board_only = compact && request["boardOnly"] == true;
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
    let allowed_collections: Option<HashSet<&str>> = request["collectionIDs"]
        .as_array()
        .map(|arr| arr.iter().filter_map(Value::as_str).collect());
    let archived_collections: HashSet<&str> = request["archivedCollections"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .collect();
    let first = sequential_heads(rows, &sequential)?;
    let dag = crate::graph::Dependencies::new(rows);
    let mut blocked = Vec::new();
    let mut reasons = BTreeMap::new();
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
        let predecessor = row["collectionID"]
            .as_str()
            .and_then(|p| first.get(&(p, row["parentID"].as_str())))
            .map(|(_, current)| *current)
            .filter(|current| *current != id);
        let blockers: Vec<_> = dag
            .effective(row)
            .filter(|d| !finished.contains(d))
            .collect();
        let manual = row["waiting"] == true;
        let waiting = predecessor.is_some() || manual || !blockers.is_empty();
        if !board_only && !trash && !done && !canceled {
            matrix[crate::productivity::quadrant(row, end)].push(id);
            if row["subscribed"] != false {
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
        }
        if !board_only
            && !trash
            && !done
            && !canceled
            && row["subscribed"] != false
            && row["reminder"].is_number()
        {
            reminders.insert(id, &row["reminder"]);
        }
        if !board_only
            && !trash
            && !done
            && !canceled
            && row["subscribed"] != false
            && row["placeAlert"].is_object()
        {
            places.insert(id, &row["placeAlert"]);
        }
        if waiting && !trash && !done && !canceled {
            // Keep the aggregate for saved filters and scheduling.
            blocked.push(id);
            reasons.insert(
                id,
                json!({
                    "blockers": blockers, "manual": manual, "predecessor": predecessor
                }),
            );
        }
        let later = row["someday"] == true;
        if !board_only && !trash && !canceled {
            if let Some(group) = row["collectionID"].as_str() {
                let count = counts.entry(group).or_default();
                count[0] += usize::from(done);
                count[1] += 1;
            }
        }
        let explicitly_closed = (done || canceled)
            && matches!(scope, "All" | "Project" | "Today" | "Upcoming" | "Inbox")
            && !requested.is_empty()
            && {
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
                && !board_delta
                && !explicitly_closed
                && request["includeClosed"] != true
                && (canceled != (scope == "Canceled") || !canceled && done != (scope == "Done")))
        {
            continue;
        }
        let in_archived_list = row["collectionID"]
            .as_str()
            .is_some_and(|cid| archived_collections.contains(cid));
        let include = match scope {
            "Inbox" => row["collectionID"].is_null(),
            "Waiting" => !in_archived_list && waiting,
            "Someday" => !in_archived_list && later,
            "Today" => !in_archived_list && !later && date.is_some_and(|d| d < end),
            "Upcoming" => !in_archived_list && !later && date.is_some_and(|d| d >= end),
            "Anytime" => !in_archived_list && !later && !waiting && date.is_none_or(|d| d < end),
            "Project" => match &allowed_collections {
                Some(set) => row["collectionID"]
                    .as_str()
                    .is_some_and(|cid| set.contains(cid)),
                None => true,
            },
            "All" => !in_archived_list,
            "Done" | "Canceled" | "Trash" => true,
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
    // Workflow predicates need the complete dependency context even if
    // only the order is returned. Unfiltered boards need none of these maps.
    let context_rows = if board_only && request["rule"].is_null() {
        &[][..]
    } else {
        rows
    };
    for row in context_rows {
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
        for (&id, (row, _)) in &visible {
            let parent = row["parentID"].as_str().filter(|p| visible.contains_key(p));
            by_parent.entry(parent).or_default().push(id)
        }
    } else {
        by_parent.insert(None, visible.keys().copied().collect());
    }
    let sort = request["sort"].as_str().filter(|k| {
        matches!(
            *k,
            "priority" | "estimate" | "planned" | "date" | "duration" | "effort" | "modified"
        )
    });
    let manual = match scope {
        "Today" => Some("todayRank"),
        "All" | "Inbox" | "Waiting" | "Someday" if request["sort"].is_null() => Some("listRank"),
        _ => None,
    };
    // Resolve the map and JSON fields once per visible sibling. Reuse the
    // scratch space for each parent and preserve the final ID tie-break.
    struct SortRow<'a> {
        id: &'a str,
        primary: f64,
        rank: f64,
        position: u64,
        pinned: bool,
        date: Option<f64>,
    }
    let mut ranked = Vec::new();
    for children in by_parent.values_mut() {
        if children.len() < 2 {
            continue;
        }
        ranked.clear();
        for &id in children.iter() {
            let (row, date) = visible[id];
            let primary = sort
                .and_then(|key| {
                    let n = match key {
                        "date" | "planned" => task_date::get(row)?.due(),
                        "duration" | "estimate" => task_date::estimate(row)? as f64,
                        _ => row[key].as_f64()?,
                    };
                    Some(if matches!(key, "priority" | "modified" | "effort") {
                        -n
                    } else {
                        n
                    })
                })
                .unwrap_or(f64::INFINITY);
            let rank = manual
                .and_then(|key| row[key].as_f64())
                .unwrap_or(f64::INFINITY);
            let position = if scope == "Project" {
                row["position"].as_u64().unwrap_or(u64::MAX)
            } else {
                0
            };
            let pinned = scope != "Project" && row["pinned"] == true;
            let date = match scope {
                "Project" => None,
                "Trash" => row["deletedAt"]
                    .as_f64()
                    .or_else(|| row["modified"].as_f64()),
                "Done" => row["completed"].as_f64(),
                _ => date,
            };
            ranked.push(SortRow {
                id,
                primary,
                rank,
                position,
                pinned,
                date,
            });
        }
        ranked.sort_unstable_by(|a, b| {
            a.primary
                .total_cmp(&b.primary)
                .then_with(|| a.rank.total_cmp(&b.rank))
                .then_with(|| a.position.cmp(&b.position))
                .then_with(|| b.pinned.cmp(&a.pinned))
                .then_with(|| match scope {
                    "Trash" | "Done" => b
                        .date
                        .partial_cmp(&a.date)
                        .unwrap_or(std::cmp::Ordering::Equal),
                    _ => a
                        .date
                        .unwrap_or(f64::INFINITY)
                        .total_cmp(&b.date.unwrap_or(f64::INFINITY)),
                })
                .then_with(|| a.id.cmp(b.id))
        });
        for (child, entry) in children.iter_mut().zip(&ranked) {
            *child = entry.id;
        }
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
    if board_only {
        return Ok(json!({"order":order,"depth":depth,"requestedStages":requested}));
    }
    let mut insertions = Vec::new();
    if board_delta {
        let mut index = 0;
        order.retain(|id| {
            let row = visible[id].0;
            let closed = row["completed"].is_number() || row["canceled"].is_number();
            if closed {
                upcoming.remove(id);
                insertions.push(json!({"index": index, "id": id}));
            }
            index += 1;
            !closed
        });
    }
    let mut result = json!({"dependencyConflicts":dag.conflicts,"requestedStages":requested,"stages":stages,"reverse":reverse,"children":context.children,"milestones":milestones,"effort":effort,"order":order,"upcoming":upcoming,"depth":depth,"progress":counts,"blocked":blocked,"matrix":matrix,"alerts":alerts,"reminders":reminders,"places":places});
    result["availabilityReasons"] = json!(reasons);
    if !request["availability"].is_null() {
        let blocked: HashSet<_> = blocked.into_iter().collect();
        let candidates = order
            .iter()
            .filter(|id| !blocked.contains(**id))
            .map(|id| visible[id].0);
        result["suggestedDates"] = task_date::allocate(&request["availability"], rows, candidates)?;
    }
    if board_delta {
        result["boardInsertions"] = Value::Array(insertions);
    }
    Ok(result)
}

#[test]
fn availability_preserves_independent_reasons() {
    let result = plan(
        &json!({"scope":"Waiting","dayEnd":20,"sequential":["p"],"rows":[
            {"id":"a","collectionID":"p","position":0,"waiting":true},
            {"id":"b","collectionID":"p","position":1},
            {"id":"c","collectionID":"p","position":2,"waiting":true,"dependencies":["a","d"]},
            {"id":"d","completed":1,"waiting":true},
            {"id":"e","canceled":1,"waiting":true},
            {"id":"f","trashed":true,"waiting":true}
        ]}),
    )
    .unwrap();
    assert_eq!(result["blocked"], json!(["a", "b", "c"]));
    assert_eq!(
        result["availabilityReasons"],
        json!({
            "a":{"blockers":[],"manual":true,"predecessor":null},
            "b":{"blockers":[],"manual":false,"predecessor":"a"},
            "c":{"blockers":["a"],"manual":true,"predecessor":"a"}
        })
    );
}

#[test]
fn suggest_only_free_intervals() {
    let result = plan(&json!({"scope":"All","dayEnd":7200,
        "availability":{"start":0,"end":7200,"zone":"UTC","busy":[{"start":0,"end":600}]},
        "rows":[{"id":"a","estimate":30},{"id":"b","estimate":90},{"id":"c","waiting":true},
            {"id":"d","taskDate":{"kind":"timeRange","zone":"UTC","start":900,"end":1800}}]
    }))
    .unwrap();
    let dates = &result["suggestedDates"];
    assert_eq!(dates.as_object().unwrap().len(), 1);
    assert_eq!(dates["a"]["start"], 1800.);
    assert_eq!(dates["a"]["end"], 3600.);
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
fn projection_resolves_the_complete_forest_before_filtering() {
    let mut rows: Vec<_> = (0..16)
        .map(|i| json!({"id":format!("n{i}"), "parentID":format!("n{}", i - 1)}))
        .collect();
    rows[0]["parentID"] = Value::Null;
    rows[2]["completed"] = json!(5);
    rows[10]["trashed"] = json!(true);
    let mut request = json!({"scope":"All","dayEnd":10});
    let plan = plan_rows(&request, &rows, false).unwrap();
    assert_eq!(plan["projectionRoots"], json!(["n14", "n7"]));
    assert_eq!(plan["depth"]["n7"], 0);
    assert_eq!(plan["depth"]["n8"], 1);
    assert_eq!(plan["depth"]["n14"], 0);
    assert!(plan["children"]["n6"].is_null());
    assert_eq!(plan["children"]["n7"], json!([0, 1]));
    assert_eq!(rows[7]["parentID"], "n6");
    rows.reverse();
    request["boardOnly"] = json!(true);
    let board = plan_rows(&request, &rows, true).unwrap();
    assert_eq!(board["projectionRoots"], plan["projectionRoots"]);
    assert_eq!(board["order"], plan["order"]);
    request["includeClosed"] = json!(true);
    let full = plan_rows(&request, &rows, false).unwrap();
    assert_eq!(full["depth"]["n6"], 6);
    assert_eq!(full["projectionRoots"], plan["projectionRoots"]);
}

#[test]
fn projection_resolves_cycles_before_depth_independent_of_arrival_order() {
    let mut rows: Vec<_> = (0..9)
        .map(|i| json!({"id":format!("n{i}"), "parentID":format!("n{}", (i + 8) % 9)}))
        .collect();
    rows.push(json!({"id":"branch","parentID":"n6"}));
    rows.push(json!({"id":"leaf","parentID":"branch"}));
    let request = json!({"scope":"All","dayEnd":10});
    for _ in 0..rows.len() {
        let plan = plan_rows(&request, &rows, false).unwrap();
        assert_eq!(plan["projectionRoots"], json!(["branch", "n0", "n7"]));
        assert_eq!(plan["order"].as_array().unwrap().len(), rows.len());
        assert_eq!(plan["depth"]["n8"], 1);
        assert_eq!(plan["depth"]["leaf"], 1);
        rows.rotate_left(1);
    }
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
    copy.as_object_mut()
        .ok_or("Invalid task")?
        .remove("taskReference");
    copy["id"] = json!(id);
    copy["revision"] = json!(1);
    copy["modified"] = json!(now);
    copy["created"] = json!(now);
    copy["links"] = json!([]);
    copy.as_object_mut()
        .ok_or("Invalid task")?
        .remove("completed");
    for key in [
        "rollupAt",
        "pomodoro",
        "snoozedUntil",
        "githubWatch",
        "githubState",
        "githubURL",
        "activity",
        "comments",
        "subscribed",
        "duplicateOf",
        "status",
        "previousActiveStatus",
        "placeAlert",
        "history",
        "focusStart",
        "focusPausedAt",
        "countdownMinutes",
        "sessions",
        "position",
        "canceled",
        "todayRank",
        "listRank",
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
fn future_dates_only_appear_upcoming() {
    let mut request = json!({"scope":"Today","dayEnd":10,"rows":[{"id":"a","collectionID":"p","date":12},{"id":"b","collectionID":"p","date":13},{"id":"c","collectionID":"p","date":12,"someday":true},{"id":"d","collectionID":"q","date":12}]});
    assert_eq!(plan(&request).unwrap()["order"], json!([]));
    request["deadlineEnds"] = json!({"p":13});
    assert_eq!(plan(&request).unwrap()["order"], json!([]));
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

    if !row["focusPausedAt"].is_null()
        && (!row["focusStart"].is_number() || !row["focusPausedAt"].is_number())
    {
        return Err("Invalid paused timer".into());
    }
    if !row["countdownMinutes"].is_null()
        && (!row["focusStart"].is_number()
            || !row["pomodoro"].is_null()
            || !row["countdownMinutes"]
                .as_u64()
                .is_some_and(|m| (1..=120).contains(&m)))
    {
        return Err("Invalid countdown".into());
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
    for key in [
        "milestoneID",
        "duplicateOf",
        "githubURL",
        "previousActiveStatus",
        "section",
    ] {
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
    for key in [
        "waiting",
        "someday",
        "autoFinish",
        "githubWatch",
        "subscribed",
    ] {
        if !row[key].is_null() && !row[key].is_boolean() {
            return Err(format!("Invalid {key}").into());
        }
    }
    if let Some(comments) = row.get("comments").filter(|v| !v.is_null()) {
        for comment in comments.as_array().ok_or("Invalid comments")? {
            let ids = match &comment["attachmentIDs"] {
                Value::Null => &[][..],
                Value::Array(ids) => ids.as_slice(),
                _ => return Err("Invalid comment attachments".into()),
            };
            if ids.iter().any(|id| {
                id.as_str()
                    .is_none_or(|key| !row["attachments"][key].is_object())
            }) || comment["id"].as_str().is_none_or(|s| s.is_empty())
                || comment["body"]
                    .as_str()
                    .is_none_or(|s| ids.is_empty() && s.trim().is_empty())
                || !comment["at"].is_number()
            {
                return Err("Invalid comment".into());
            }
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

// Relative changes run against each revision-checked row in the existing batch.
// Only the current occurrence moves. Its nominal recurrence cursor stays intact.
fn edit_interval(row: &mut Value, edit: &Value) -> Result<()> {
    let days = edit["days"].as_i64().ok_or("Missing day offset")?;
    let date = task_date::read(row)?.ok_or("Task is no longer scheduled")?;
    let next = match field(edit, "edge")? {
        "move" => date.moved(date.shifted(date.start, days)?)?,
        "leading" if date.end.is_some() => TaskDate {
            start: date.shifted(date.start, days)?,
            ..date
        },
        "trailing" if date.end.is_some() => TaskDate {
            end: Some(date.shifted(date.due(), days)?),
            ..date
        },
        _ => return Err("Invalid schedule edit".into()),
    };
    task_date::set(row, Some(next))?;
    row["someday"] = json!(false);
    Ok(())
}

#[test]
fn relative_schedule_edits() {
    let zone = chrono_tz::America::New_York;
    let at = |day| {
        crate::recurrence::resolve(
            zone,
            chrono::NaiveDate::from_ymd_opt(2026, 3, day)
                .unwrap()
                .and_hms_opt(9, 30, 0)
                .unwrap(),
        )
        .unwrap()
    };
    let mut task = json!({"id":"a","revision":0,"trashed":false,"taskDate":TaskDate::new(at(7),Some(at(7)+2700.),true,zone).unwrap(),"estimate":120,"recurrence":{"cursor":at(7)}});
    let edit = |edge, days| json!({"zone":"America/New_York","days":days,"edge":edge});
    change(&mut task, "schedule", 1., &edit("move", 1), 0).unwrap();
    assert_eq!(task["taskDate"]["start"], at(8));
    assert_eq!(task["estimate"], 120);
    change(&mut task, "schedule", 2., &edit("leading", -1), 0).unwrap();
    assert_eq!(
        task_date::get(&task).unwrap().minutes().unwrap(),
        23 * 60 + 45
    );
    change(&mut task, "schedule", 3., &edit("trailing", 2), 0).unwrap();
    assert_eq!(
        task_date::get(&task).unwrap().minutes().unwrap(),
        71 * 60 + 45
    );
    assert_eq!(task["estimate"], 120);
    assert_eq!(task["recurrence"]["cursor"], at(7));
    assert!(change(&mut task, "schedule", 4., &edit("leading", 4), 0).is_err());
}

pub fn change(row: &mut Value, command: &str, now: f64, value: &Value, rank: usize) -> Result<()> {
    if row["trashed"] != false || row.get("kind").is_some() {
        return Err("Task unavailable".into());
    }
    if matches!(command, "cancel" | "trash" | "toggle" | "complete" | "skip") {
        row.as_object_mut()
            .ok_or("Invalid task")?
            .remove("snoozedUntil");
    }
    if matches!(
        command,
        "stop" | "toggle" | "complete" | "cancel" | "trash" | "skip"
    ) {
        if let Some(start) = row["focusStart"].as_f64() {
            crate::productivity::record(row, start, now)?;
        } else if command == "stop" {
            return Err("Timer is not running".into());
        }
    }
    let revision = row["revision"].as_i64().ok_or("Invalid revision")?;
    match command {
        "stage" => crate::workflow::transition(row, value, now)?,
        "section" if value.is_string() || value.is_null() => row["section"] = value.clone(),
        "priority" => row["priority"] = value.clone(),
        "pin" => row["pinned"] = json!(true),
        "unpin" => row["pinned"] = json!(false),
        "subscribe" => row["subscribed"] = Value::Null,
        "unsubscribe" => row["subscribed"] = json!(false),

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
        "complete" => {
            if row["completed"].is_null() && row["canceled"].is_null() {
                crate::workflow::remember_active_status(row);
                crate::recurrence::toggle(row, now, false)?;
                if row["completed"].is_number() {
                    row["status"] = json!("done");
                } else {
                    row["status"] = Value::Null;
                    row["previousActiveStatus"] = Value::Null;
                }
            }
        }
        "reopen" => {
            if row["completed"].is_number() {
                crate::recurrence::toggle(row, now, false)?;
                crate::workflow::restore_active_status(row);
            } else if row["canceled"].is_number() {
                row["canceled"] = Value::Null;
                row["duplicateOf"] = Value::Null;
                crate::workflow::restore_active_status(row);
            }
        }
        "toggle" => {
            if row["canceled"].is_number() {
                row["canceled"] = Value::Null;
                row["duplicateOf"] = Value::Null;
                crate::workflow::restore_active_status(row);
            } else if row["completed"].is_number() {
                crate::recurrence::toggle(row, now, false)?;
                crate::workflow::restore_active_status(row);
            } else {
                crate::workflow::remember_active_status(row);
                crate::recurrence::toggle(row, now, false)?;
                if row["completed"].is_number() {
                    row["status"] = json!("done");
                } else {
                    row["status"] = Value::Null;
                    row["previousActiveStatus"] = Value::Null;
                }
            }
        }
        "skip" if row["canceled"].is_null() => {
            crate::recurrence::toggle(row, now, true)?;
            row["status"] = Value::Null;
            row["previousActiveStatus"] = Value::Null;
        }
        "importBlock" => crate::calendar::apply(row, value)?,
        "schedule" if value.get("edge").is_some() => edit_interval(row, value)?,
        "schedule" | "deadline" => {
            let date = if let Some(dates) = value.get("byID") {
                let date = dates
                    .get(field(row, "id")?)
                    .ok_or("Missing task interval")?;
                Some(serde_json::from_value(date.clone())?)
            } else if value.is_number() {
                task_date::read(&json!({"date":value}))?
            } else {
                serde_json::from_value(value.clone())?
            };
            task_date::set(row, date)?;
            row["someday"] = json!(false);
        }
        "dependencies" if value.is_array() => row["dependencies"] = value.clone(),
        "position" => row["position"] = json!(rank),
        "boardRank" => row["boardRank"] = json!(rank),
        "rank" => row["todayRank"] = json!(rank),
        "cancel" => {
            if row["canceled"].is_null() {
                if row["completed"].is_null() {
                    crate::workflow::remember_active_status(row);
                } else {
                    crate::recurrence::toggle(row, now, false)?;
                }
                row["canceled"] = json!(now);
                row["status"] = json!("canceled");
            }
        }
        "restore" => {
            row["canceled"] = Value::Null;
            row["duplicateOf"] = Value::Null;
            crate::workflow::restore_active_status(row);
        }
        "trash" => {
            row["trashed"] = json!(true);
            row["deletedAt"] = json!(now);
            row["trashedWith"] = Value::Null;
        }
        "project" => {
            row["status"] = Value::Null;
            row["milestoneID"] = Value::Null;
            row["collectionID"] = value.clone();
            row["project"] = json!("");
        }
        "repeat" if row["completed"].is_null() => {
            if !value.is_null() {
                let anchor = value["anchor"].as_f64().ok_or("Missing first date")?;
                let date = match task_date::read(row)? {
                    Some(date) => date.moved(anchor)?,
                    None => TaskDate::new(anchor, None, true, field(value, "zone")?.parse()?)?,
                };
                task_date::set(row, Some(date))?;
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

#[test]
fn lifecycle_preserves_previous_active_status_and_handles_mixed_bulk() {
    let mut row = json!({"id":"a","revision":1,"trashed":false,"status":"started"});
    change(&mut row, "complete", 10., &Value::Null, 0).unwrap();
    assert_eq!(row["completed"], 10.);
    assert_eq!(row["status"], "done");
    assert_eq!(row["previousActiveStatus"], "started");

    // Reopening restores the exact previous active status.
    change(&mut row, "reopen", 11., &Value::Null, 0).unwrap();
    assert!(row["completed"].is_null());
    assert_eq!(row["status"], "started");
    assert!(row["previousActiveStatus"].is_null());

    // Completing again via toggle, then canceling, preserves previousActiveStatus.
    change(&mut row, "toggle", 12., &Value::Null, 0).unwrap();
    assert_eq!(row["completed"], 12.);
    assert_eq!(row["previousActiveStatus"], "started");

    // Complete is idempotent on already-completed tasks (does not invert!).
    change(&mut row, "complete", 13., &Value::Null, 0).unwrap();
    assert_eq!(row["completed"], 12.);
    assert_eq!(row["status"], "done");

    // Cancel from completed transitions cleanly to canceled without losing previousActiveStatus.
    change(&mut row, "cancel", 14., &Value::Null, 0).unwrap();
    assert!(row["completed"].is_null());
    assert_eq!(row["canceled"], 14.);
    assert_eq!(row["status"], "canceled");
    assert_eq!(row["previousActiveStatus"], "started");

    // Complete does NOT silently complete a canceled task.
    change(&mut row, "complete", 15., &Value::Null, 0).unwrap();
    assert!(row["completed"].is_null());
    assert_eq!(row["canceled"], 14.);
    assert_eq!(row["status"], "canceled");

    // Reopen from canceled restores previousActiveStatus.
    change(&mut row, "reopen", 16., &Value::Null, 0).unwrap();
    assert!(row["canceled"].is_null());
    assert_eq!(row["status"], "started");

    // Deleted custom stage falls back to default ready/Todo.
    let mut custom = json!({"id":"b","revision":1,"trashed":false,"status":"obsolete_custom"});
    let project_stages = vec![
        json!({"id":"ready","name":"Todo","category":"ready"}),
        json!({"id":"started","name":"In progress","category":"started"}),
        json!({"id":"done","name":"Done","category":"done"}),
    ];
    assert_eq!(crate::workflow::stage(&custom, &project_stages), "ready");
    change(&mut custom, "section", 17., &json!("Engineering"), 0).unwrap();
    assert_eq!(custom["section"], "Engineering");
}

#[test]
fn subscribed_mutes_alerts_and_comments_validate() {
    let mut row = json!({
        "id": "a",
        "revision": 1,
        "trashed": false,
        "reminder": 100.0,
        "placeAlert": {"latitude": 37.5, "longitude": 127.0, "radius": 200, "leaving": false},
        "subscribed": false,
        "comments": [{"id": "c1", "body": "Follow up tomorrow", "at": 50.0}]
    });
    assert!(validate_task(&row).is_ok());
    let planned = plan(&json!({"scope": "All", "dayEnd": 200.0, "rows": [row.clone()]})).unwrap();
    assert!(planned["alerts"]["a"].is_null());
    assert!(planned["reminders"]["a"].is_null());
    assert!(planned["places"]["a"].is_null());

    let copy = duplicate(&row, "b", 60.0).unwrap();
    assert!(copy["comments"].is_null());
    assert!(copy["subscribed"].is_null());

    row["comments"] = json!([{"id": "c1", "body": "   ", "at": 50.0}]);
    assert!(validate_task(&row).is_err());
    row["comments"][0]["attachmentIDs"] = json!(["missing"]);
    assert!(validate_task(&row).is_err());
    row["comments"] = Value::Null;
    row["subscribed"] = json!("nope");
    assert!(validate_task(&row).is_err());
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

#[test]
fn sibling_ranking_preserves_manual_dates_position_and_id_ties() {
    let rows = [
        json!({"id":"b","pinned":true,"priority":1,"date":4,"position":3}),
        json!({"id":"d","listRank":1,"todayRank":2,"date":2,"priority":2,"position":1}),
        json!({"id":"a","pinned":true,"priority":1,"date":4,"position":4}),
        json!({"id":"c","listRank":2,"todayRank":1,"date":1,"priority":2,"position":2}),
        json!({"id":"e","parentID":"b","listRank":1,"priority":3,"date":1,"position":1}),
    ];
    for (scope, sort, expected) in [
        ("All", Value::Null, ["d", "c", "a", "b", "e"]),
        ("All", json!("priority"), ["c", "d", "a", "b", "e"]),
        ("Today", json!("priority"), ["c", "d", "a", "b", "e"]),
        ("Project", Value::Null, ["d", "c", "b", "e", "a"]),
    ] {
        let q = json!({"scope":scope,"dayEnd":10,"sort":sort});
        let result = plan_rows(&q, &rows, true).unwrap();
        assert_eq!(result["order"], json!(expected), "{q}");
        assert_eq!(result["depth"]["e"], 1);
    }
    for (scope, rows) in [
        (
            "Done",
            [
                json!({"id":"a","completed":1}),
                json!({"id":"b","completed":2}),
            ],
        ),
        (
            "Trash",
            [
                json!({"id":"a","trashed":true,"modified":1}),
                json!({"id":"b","trashed":true,"deletedAt":2,"modified":0}),
            ],
        ),
    ] {
        let q = json!({"scope":scope,"dayEnd":10});
        assert_eq!(
            plan_rows(&q, &rows, true).unwrap()["order"],
            json!(["b", "a"])
        );
    }
}

#[test]
fn board_delta_matches_a_full_flat_schedule() {
    let rows = [
        json!({"id":"a","collectionID":"p","position":3,"date":5}),
        json!({"id":"b","collectionID":"p","position":2,"completed":2,"date":6}),
        json!({"id":"c","collectionID":"p","position":1,"canceled":3,"date":7}),
        json!({"id":"d","collectionID":"other","position":4,"date":8}),
        json!({"id":"e","collectionID":"p","position":5,"trashed":true}),
    ];
    for scope in ["Project", "All", "Today", "Upcoming", "Inbox"] {
        for sort in [Value::Null, json!("date")] {
            let mut q = json!({"scope":scope,"dayEnd":10,"collectionIDs":["p"],"sort":sort});
            let list = plan_rows(&q, &rows, true).unwrap();
            q["boardDelta"] = json!(true);
            let mut result = plan_rows(&q, &rows, true).unwrap();
            let extra = result
                .as_object_mut()
                .unwrap()
                .remove("boardInsertions")
                .unwrap();
            assert_eq!(result, list);
            let mut order = list["order"].as_array().unwrap().clone();
            for entry in extra.as_array().unwrap() {
                order.insert(
                    entry["index"].as_u64().unwrap() as usize,
                    entry["id"].clone(),
                );
            }
            q["includeClosed"] = json!(true);
            assert_eq!(json!(order), plan_rows(&q, &rows, true).unwrap()["order"]);
        }
    }
}

#[test]
fn board_only_preserves_hierarchy_and_skips_unrelated_fields() {
    let rows = [
        json!({"id":"parent","completed":1}),
        json!({"id":"child","parentID":"parent"}),
    ];
    let mut q = json!({"scope":"All","dayEnd":10,"boardDelta":true});
    assert!(plan_rows(&q, &rows, true)
        .unwrap()
        .get("boardInsertions")
        .is_none());
    q["includeClosed"] = json!(true);
    let full = plan_rows(&q, &rows, true).unwrap();
    q["boardOnly"] = json!(true);
    let board = plan_rows(&q, &rows, true).unwrap();
    for k in ["order", "depth", "requestedStages"] {
        assert_eq!(board[k], full[k]);
    }
    assert_eq!(board.as_object().unwrap().len(), 3);
}
