//! The only entry point for external principals, including the signed app host.
use crate::workspace::{dispatch, pure};
use chrono::{DateTime, Days, Local, NaiveDate};
use haru_api::{Access, Command, Grant};
use haru_model::{field, organization, Domain, Result};
use haru_storage::Store;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

fn uuid() -> String {
    Uuid::new_v4().to_string().to_uppercase()
}
use haru_calendar::APPLE_EPOCH as EPOCH;
fn day(s: &str) -> Result<NaiveDate> {
    let today = Local::now().date_naive();
    match s {
        "today" => Ok(today),
        "tomorrow" => Ok(today.succ_opt().ok_or("Invalid date")?),
        "yesterday" => Ok(today.pred_opt().ok_or("Invalid date")?),
        _ => Ok(NaiveDate::parse_from_str(s, "%Y-%m-%d")?),
    }
}
fn midnight(d: NaiveDate) -> Result<f64> {
    Ok(haru_calendar::wall_time(
        &Local,
        d.and_time(chrono::NaiveTime::MIN),
        haru_calendar::Gap::WithinDay,
    )
    .map_err(|_| "No local midnight")? as f64)
}
pub fn timestamp(s: &str) -> Result<f64> {
    if let Ok(t) = DateTime::parse_from_rfc3339(s) {
        return Ok(t.timestamp_millis() as f64 / 1000. - EPOCH as f64);
    }
    midnight(day(s)?)
}
fn visible(grant: &Grant, row: &Value) -> bool {
    grant
        .collection
        .as_ref()
        .is_none_or(|scope| row["collectionID"] == scope.as_str() && row.get("kind").is_none())
}
fn get(store: &Store, g: &Grant, id: &str) -> Result<Value> {
    let r = store.get(id).map_err(|_| "Item unavailable")?;
    if !visible(g, &r) {
        return Err("Item unavailable".into());
    }
    Ok(r)
}
fn list(store: &Store, g: &Grant, v: &Value) -> Result<Value> {
    let d = g.domain;
    let (mut rows, groups) = organization::catalog(d, store.rows()?);
    if d == Domain::Tasks {
        // Resolve against the complete forest, then restrict the response to
        // the grant. Never return IDs of suppressed tasks from other scopes.
        rows = haru_model::hierarchy::project_tasks(std::borrow::Cow::Owned(rows))
            .0
            .into_owned();
    }
    rows.retain(|r| visible(g, r));
    let ref_day = day(v["date"].as_str().unwrap_or("today"))?;
    let start = midnight(ref_day)?;
    let end = midnight(ref_day.succ_opt().ok_or("Invalid date")?)?;
    let view = v["view"].as_str().unwrap_or("all").to_ascii_lowercase();
    let mut plan = Value::Null;
    let filter = &v["filter"];
    if d == Domain::Tasks {
        let mut scope = view.clone();
        if let Some(c) = scope.get_mut(..1) {
            c.make_ascii_uppercase()
        }
        let mut workflows = json!({});
        let mut deadline_ends = json!({});
        let mut sequential = vec![];
        for group in groups.iter().filter(|r| {
            r["kind"] == "project" && g.collection.as_ref().is_none_or(|s| r["id"] == s.as_str())
        }) {
            let key = field(group, "id")?;
            let seq_proj =
                haru_model::organization::effective_project_in_slice(&groups, key, "sequential")
                    .unwrap_or(group);
            if seq_proj["sequential"] == true {
                sequential.push(key)
            }
            let rules_proj =
                haru_model::organization::effective_project_in_slice(&groups, key, "rules")
                    .unwrap_or(group);
            if let Some(lead) = rules_proj["planning"]["deadlineLead"]
                .as_u64()
                .filter(|x| (1..=7).contains(x))
            {
                deadline_ends[key] = json!(midnight(
                    ref_day
                        .checked_add_days(Days::new(lead + 1))
                        .ok_or("Invalid date")?
                )?);
            }
            let wf_proj =
                haru_model::organization::effective_project_in_slice(&groups, key, "workflow")
                    .unwrap_or(group);
            if wf_proj["planning"]["stages"].is_array() {
                workflows[key] = wf_proj["planning"]["stages"].clone()
            }
        }
        let mut dates = json!({"1":end,"0":start});
        if filter["rule"].is_object() {
            for n in -365i32..=366 {
                let days = Days::new(n.unsigned_abs() as u64);
                let date = if n < 0 {
                    ref_day.checked_sub_days(days)
                } else {
                    ref_day.checked_add_days(days)
                };
                dates[n.to_string()] = json!(midnight(date.ok_or("Invalid date")?)?);
            }
        }
        if ![
            "All", "Inbox", "Today", "Upcoming", "Someday", "Waiting", "Done", "Canceled", "Trash",
            "Project", "Anytime",
        ]
        .contains(&scope.as_str())
        {
            return Err("Unknown task view".into());
        }
        let query = json!({"rows":rows,"scope":scope,"dayEnd":end,
            "includeClosed":v["includeClosed"],"workflows":workflows,"deadlineEnds":deadline_ends,"sequential":sequential,"dates":dates,"rule":filter["rule"],
            "sort":v.get("sort").unwrap_or(&filter["sort"])});
        plan = haru_model::tasks::plan(&query)?;
        order(&mut rows, &plan["order"])?;
    } else {
        if !matches!(view.as_str(), "all" | "trash")
            && !(d == Domain::Notes && matches!(view.as_str(), "archive" | "pinned"))
            && !(d == Domain::Journal && view == "favorites")
        {
            return Err("Unknown view".into());
        }
        rows.retain(|r| {
            if view == "trash" {
                return r["trashed"] == true;
            }
            if r["trashed"] == true {
                return false;
            }
            if d == Domain::Journal {
                return (view != "favorites" || r["favorite"] == true)
                    && (v["date"].is_null()
                        || r["date"].as_f64().is_some_and(|t| t >= start && t < end));
            }
            (view == "archive") == (r["archived"] == true)
                && (view != "pinned" || r["pinned"] == true)
        });
        if d == Domain::Notes {
            let ids = haru_model::notes::order(
                &json!({"mode":v["sort"].as_str().unwrap_or("modified"),"rows":rows}),
            )?;
            order(&mut rows, &ids)?;
        } else {
            rows.sort_by(|a, b| {
                b["date"]
                    .as_f64()
                    .partial_cmp(&a["date"].as_f64())
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
        }
    }
    if filter.is_object() {
        let ids: HashSet<_> = store.filtered(filter)?.into_iter().collect();
        rows.retain(|r| r["id"].as_str().is_some_and(|id| ids.contains(id)));
    }
    let count = rows.len();
    let offset = v["offset"].as_u64().unwrap_or(0) as usize;
    let limit = v["limit"].as_u64().unwrap_or(count as u64) as usize;
    let rows: Vec<_> = rows.into_iter().skip(offset).take(limit).collect();
    Ok(json!({"rows":rows,"total":count,"plan":plan}))
}
fn order(rows: &mut Vec<Value>, ids: &Value) -> Result<()> {
    let positions: HashMap<_, _> = ids
        .as_array()
        .ok_or("Expected order")?
        .iter()
        .enumerate()
        .filter_map(|(i, id)| Some((id.as_str()?, i)))
        .collect();
    rows.retain(|r| positions.contains_key(r["id"].as_str().unwrap_or("")));
    rows.sort_by_key(|r| positions[r["id"].as_str().unwrap_or("")]);
    Ok(())
}

fn edit(store: &mut Store, g: &Grant, v: &Value, now: f64) -> Result<Value> {
    let d = g.domain;
    let creating = v["id"].is_null();
    let mut row = if !creating {
        let r = get(store, g, field(v, "id")?)?;
        if r["revision"] != v["revision"] {
            return Err(haru_model::Error::Conflict(
                "Item changed. Reload before editing.",
            ));
        }
        if r["trashed"] == true {
            return Err("Restore the item first".into());
        }
        r
    } else if v["kind"].is_string() {
        json!({"kind":v["kind"],"created":now,"id":format!("group:{}",uuid()),"name":v["name"],"body":"","revision":0})
    } else {
        let mut r = json!({"id":uuid(),"revision":0,"links":[],"trashed":false,"body":v["body"].as_str().unwrap_or("")});
        if let Some(c) = &g.collection {
            r["collectionID"] = json!(c)
        }
        if d == Domain::Journal {
            if v["title"].is_string() {
                return Err("Journal entries use body, not title".into());
            }
            r["date"] = json!(now);
        } else {
            r["title"] = json!(v["title"].as_str().unwrap_or(""));
            r["pinned"] = json!(false);
            if d == Domain::Tasks {
                r["created"] = json!(now)
            }
            r[organization::primary(d)] = json!("");
        }
        r
    };

    let group = row.get("kind").is_some();
    if let Some(fields) = v["fields"].as_object() {
        let task = d == Domain::Tasks && !group;
        let legacy_date = task
            && !fields.contains_key("taskDate")
            && ["date", "planned", "start"]
                .iter()
                .any(|key| fields.contains_key(*key));
        if legacy_date {
            haru_model::task_date::set(&mut row, None)?;
        }
        if task && fields.contains_key("taskDate") {
            haru_model::task_date::set(
                &mut row,
                serde_json::from_value(v["fields"]["taskDate"].clone())?,
            )?;
        }
        for (k, x) in fields {
            if task
                && fields.contains_key("taskDate")
                && matches!(k.as_str(), "taskDate" | "planned" | "date" | "start")
            {
                continue;
            }
            if task && matches!(k.as_str(), "duration" | "estimate") {
                row["estimate"] = x.clone();
                row.as_object_mut().unwrap().remove("duration");
                continue;
            }
            let key = k.as_str();
            if !haru_api::Fields::accepts(d, row["kind"].as_str(), key) {
                return Err(format!("Unsupported field {k}").into());
            }
            if !group && key == "body" {
                haru_model::rich::replace_plain_text(&mut row, x.as_str().ok_or("Missing body")?)?;
                continue;
            }
            if x.is_null() {
                row.as_object_mut().unwrap().remove(k);
            } else if matches!(key, "planned" | "date" | "start" | "reminder") && x.is_string() {
                row[k] = json!(timestamp(field(&v["fields"], k)?)?)
            } else {
                row[k] = x.clone()
            }
            if key == "collectionID" && d != Domain::Journal {
                row[organization::primary(d)] = json!("")
            }
        }
        if legacy_date {
            let date = haru_model::task_date::read(&row)?;
            haru_model::task_date::set(&mut row, date)?;
        }
    }
    if !group {
        if d == Domain::Tasks {
            if field(&row, "title")?.trim().is_empty() {
                return Err("Missing task title".into());
            }
        } else if creating
            && field(&row, "body")?.trim().is_empty()
            && row["title"].as_str().unwrap_or("").trim().is_empty()
        {
            return Err("Enter content".into());
        }
        row["modified"] = json!(now);
        if creating {
            haru_model::rich::upgrade_document(&mut row)?;
        }
    }
    row["revision"] = json!(row["revision"]
        .as_i64()
        .and_then(|r| r.checked_add(1))
        .ok_or("Invalid revision")?);
    let token = if !creating && !group {
        store.save_properties(&row, &v["media"])?
    } else {
        store.save_with_files(&row, &v["media"])?;
        if !group {
            Some(crate::workspace::creation_inverse(std::slice::from_ref(
                &row,
            ))?)
        } else {
            None
        }
    };
    if !group {
        row = store.get(field(&row, "id")?)?;
    }
    Ok(json!({"row":row,"name":token}))
}

pub fn execute(
    store: &mut Store,
    grant: &Grant,
    command: &Command,
    index: Option<&str>,
) -> Result<Value> {
    let _span = tracing::debug_span!(target:"haru.operations","automation",action=command.action())
        .entered();
    if command.spec().platform() {
        return Err("Requires a signed Haru macOS app".into());
    }
    if store.domain() != grant.domain
        || !command.spec().allowed(grant)
        || command.required() > grant.access
        || grant.access == Access::Internal
        || grant.actor.is_empty()
        || grant.actor.len() > 96
        || grant.actor.chars().any(char::is_control)
    {
        return Err(haru_model::Error::Denied("Operation not authorized"));
    }
    let mut v = serde_json::to_value(command)?;
    v.as_object_mut().unwrap().retain(|_, x| !x.is_null());
    v["domain"] = json!(grant.domain);
    if let Some(reply) = pure(command, &v) {
        return reply;
    }
    let now = Local::now().timestamp_millis() as f64 / 1000. - EPOCH as f64;
    v["now"] = json!(now);
    let mut result = store.automated(
        &grant.actor,
        command.action(),
        grant.collection.clone(),
        grant.access >= Access::Destructive,
        |store| apply(store, grant, command, v, now),
    )?;
    // Only decorate public task results, never stored documents or backup data.
    if grant.domain == Domain::Tasks
        && matches!(
            command,
            Command::Get(_)
                | Command::List(_)
                | Command::Search(_)
                | Command::Create(_)
                | Command::Update(_)
                | Command::CaptureTask(_)
        )
    {
        let mut prefixes = HashMap::new();
        let mut decorate = |row: &mut Value| -> Result<()> {
            let reference = &row["taskReference"];
            if let (Some(namespace), Some(number)) = (
                reference["namespace"].as_str(),
                reference["number"].as_i64(),
            ) {
                let prefix = prefixes.entry(namespace.to_owned()).or_insert_with(|| {
                    let project = store.get(namespace).ok()?;
                    if project["identifiersDisabled"] == true {
                        return None;
                    }
                    project["identifierPrefixes"][0].as_str().map(str::to_owned)
                });
                if let Some(prefix) = prefix {
                    row["identifier"] = json!(format!("{prefix}-{number}"));
                }
            }
            Ok(())
        };
        if let Some(row) = result.get_mut("row") {
            decorate(row)?;
        }
        for row in result
            .get_mut("rows")
            .and_then(Value::as_array_mut)
            .into_iter()
            .flatten()
        {
            decorate(row)?;
        }
    }
    if command.required() > Access::Read {
        if let Some(path) = index {
            let _ = store.index(path, None);
        }
    }
    Ok(result)
}

fn apply(store: &mut Store, g: &Grant, command: &Command, mut v: Value, now: f64) -> Result<Value> {
    if g.domain == Domain::Tasks {
        if let Some(id) = v["id"].as_str() {
            v["id"] = json!(store.resolve_task(id)?);
        }
        for target in v
            .get_mut("targets")
            .and_then(Value::as_array_mut)
            .into_iter()
            .flatten()
        {
            target["id"] = json!(store.resolve_task(field(target, "id")?)?);
        }
    }
    if g.collection.is_some() {
        if let Some(id) = v["id"].as_str() {
            get(store, g, id)?;
        }
        for target in v["targets"].as_array().into_iter().flatten() {
            get(store, g, field(target, "id")?)?;
        }
    }
    match command {
        Command::CapturePreview(_) | Command::CaptureTask(_) => {
            let (items, groups) = organization::catalog(g.domain, store.rows()?);
            let plan = haru_input::task(
                field(&v, "body")?,
                field(&v, "zone")?,
                v["locale"].as_str(),
                &items,
                &groups,
                serde_json::from_value(v["dismissed"].clone())?,
                chrono::Utc::now(),
            )?;
            if matches!(command, Command::CapturePreview(_)) {
                return Ok(plan);
            }
            return edit(
                store,
                g,
                &json!({"title":plan["title"],"fields":plan["fields"],"body":""}),
                now,
            );
        }
        Command::List(_) => return list(store, g, &v),
        Command::DailySummary(_) | Command::AppendDay(_) => {
            let date = day(v["date"].as_str().unwrap_or("today"))?;
            let start = midnight(date)?;
            let end = midnight(date.succ_opt().ok_or("Invalid date")?)?;
            let within = |at: &Value| at.as_f64().is_some_and(|n| n >= start && n < end);
            let mut activity = vec![];
            let mut completed = vec![];
            for row in store.rows()? {
                if row["trashed"] != false || row.get("kind").is_some() || !visible(g, &row) {
                    continue;
                }
                let k = if g.domain == Domain::Journal {
                    "date"
                } else {
                    "modified"
                };
                if within(&row["completed"])
                    || row["history"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .any(|event| event["skipped"] == false && within(&event["at"]))
                {
                    completed.push(row["id"].clone());
                }
                if within(&row[k]) {
                    activity.push(
                        json!({"id":row["id"],"revision":row["revision"],"title":row["title"]}),
                    )
                }
            }
            if let Command::AppendDay(q) = command {
                match activity.as_slice() {
                    [] => {
                        let at = if within(&json!(now)) { now } else { start };
                        return edit(store, g, &json!({"body":q.body,"fields":{"date":at}}), now);
                    }
                    [item] => {
                        let rows=store.capture(&json!({"now":now,"id":item["id"],"revision":item["revision"],"data":json!([{"body":q.body}]).to_string()}))?;
                        return Ok(json!({"row":rows[0]}));
                    }
                    _ => return Err("Multiple entries on that day. Append by ID.".into()),
                }
            }
            return Ok(
                json!({"date":date.to_string(),"count":activity.len(),"rows":activity,"completed":completed}),
            );
        }
        Command::Generation(_) => return Ok(json!({"version":store.version()?})),
        Command::Get(_) => return Ok(json!({"row":get(store,g,field(&v,"id")?)?})),
        Command::Audit(q) => return store.audit(q.limit.unwrap_or(50)),
        Command::Search(_) | Command::Filter(_) => {
            let ids = if let Command::Search(q) = command {
                store.search(&q.data)?
            } else {
                store.filtered(&v["filter"])?
            };
            let mut rows = vec![];
            for id in ids {
                let r = store.get(&id)?;
                if visible(g, &r) {
                    rows.push(if matches!(command, Command::Filter(_)) {
                        json!(id)
                    } else {
                        r
                    })
                }
            }
            return Ok(json!({"rows":rows}));
        }
        Command::Create(_) | Command::Group(_) | Command::Update(_) => {
            return edit(store, g, &v, now)
        }
        Command::Append(q) => {
            v["data"] = json!(json!([{"body":q.body}]).to_string());
            return Ok(json!({"rows":store.capture(&v)?}));
        }
        Command::Complete(q) => {
            let id = field(&v, "id")?;
            let row = get(store, g, id)?;
            if !row["completed"].is_null() {
                return Err("Already completed".into());
            }
            let token = store.change_selection(
                &json!({"targets":[{"id":id,"revision":q.revision}],"now":now,"command":"toggle"}),
                true,
            )?;
            return Ok(json!({"name":token,"id":id}));
        }
        Command::Backup(_) => {
            let mut archive = dispatch(store, command, &v)?;
            archive["items"] = archive.as_object_mut().unwrap().remove("rows").unwrap();
            archive["format"] = json!(1);
            archive["domain"] = json!(g.domain);
            return Ok(archive);
        }
        Command::Duplicate(_) | Command::Extract(_) => {
            let key = if matches!(command, Command::Duplicate(_)) {
                "data"
            } else {
                "destination"
            };
            if v[key].is_null() {
                v[key] = json!(uuid())
            }
            let mut result = dispatch(store, command, &v)?;
            result["id"] = v[key].clone();
            return Ok(result);
        }
        Command::Restructure(q)
            if q.command == haru_api::RestructureKind::Merge && q.target_revision.is_none() =>
        {
            return Err("Supply targetRevision to merge with an observed task".into())
        }
        Command::Project(p) if p.command == "duplicate" => {
            if p.destination.is_none() {
                v["destination"] = json!(format!("group:{}", uuid()))
            }
            if p.copies.is_none() {
                v["copies"] = json!({});
                for row in store
                    .rows()?
                    .iter()
                    .filter(|r| r["collectionID"] == p.projectID)
                {
                    v["copies"][field(row, "id")?] = json!(uuid())
                }
            }
            dispatch(store, command, &v)?;
            return Ok(json!({"id":v["destination"],"copies":v["copies"]}));
        }
        Command::TaskChange(_)
            if matches!(v["command"].as_str(), Some("schedule" | "deadline"))
                && v["value"].is_string() =>
        {
            v["value"] = json!(timestamp(field(&v, "value")?)?);
        }
        _ => {}
    }
    dispatch(store, command, &v)
}
