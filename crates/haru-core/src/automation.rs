//! The only entry point for external principals, including the signed app host.
use crate::workspace::{dispatch, pure};
use chrono::{DateTime, Days, Local, NaiveDate, TimeZone};
use haru_api::{Access, Command, Grant};
use haru_model::{field, organization, Domain, Result};
use haru_storage::Store;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

fn uuid() -> String {
    Uuid::new_v4().to_string().to_uppercase()
}
const EPOCH: i64 = 978307200;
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
    for m in 0..1440 {
        if let Some(t) = Local
            .from_local_datetime(&d.and_hms_opt(m / 60, m % 60, 0).unwrap())
            .earliest()
        {
            return Ok((t.timestamp() - EPOCH) as f64);
        }
    }
    Err("No local midnight".into())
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
            if group["sequential"] == true {
                sequential.push(key)
            }
            if let Some(lead) = group["planning"]["deadlineLead"]
                .as_u64()
                .filter(|x| (1..=7).contains(x))
            {
                deadline_ends[key] = json!(midnight(
                    ref_day
                        .checked_add_days(Days::new(lead + 1))
                        .ok_or("Invalid date")?
                )?);
            }
            if group["planning"]["stages"].is_array() {
                workflows[key] = group["planning"]["stages"].clone()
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
            return Err("Item changed. Reload before editing.".into());
        }
        if r["trashed"] == true {
            return Err("Restore the item first".into());
        }
        r
    } else if v["kind"].is_string() {
        json!({"kind":v["kind"],"id":format!("group:{}",uuid()),"name":v["name"],"body":"","revision":0})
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
        for (k, x) in fields {
            let key = k.as_str();
            if !haru_api::Fields::accepts(d, row["kind"].as_str(), key) {
                return Err(format!("Unsupported field {k}").into());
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
    if !creating && d == Domain::Tasks && !group && token.is_some() {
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
        return Err("Operation not authorized".into());
    }
    let mut v = serde_json::to_value(command)?;
    v.as_object_mut().unwrap().retain(|_, x| !x.is_null());
    v["domain"] = json!(grant.domain);
    if let Some(reply) = pure(command, &v) {
        return reply;
    }
    let now = Local::now().timestamp_millis() as f64 / 1000. - EPOCH as f64;
    v["now"] = json!(now);
    let result = store.automated(
        &grant.actor,
        command.action(),
        grant.collection.clone(),
        grant.access >= Access::Destructive,
        |store| apply(store, grant, command, v, now),
    )?;
    if command.required() > Access::Read {
        if let Some(path) = index {
            let _ = store.index(path, None);
        }
    }
    Ok(result)
}

fn apply(store: &mut Store, g: &Grant, command: &Command, mut v: Value, now: f64) -> Result<Value> {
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
            use haru_api::input::{Candidate, Kind, Surface};
            let (items, groups) = organization::catalog(g.domain, store.rows()?);
            let mut candidates: Vec<_> = groups
                .iter()
                .filter_map(|group| {
                    if group["removed"] == true || group["retired"] == true {
                        return None;
                    }
                    let kind = match group["kind"].as_str()? {
                        "tag" => Kind::Tag,
                        "project" => Kind::Destination,
                        _ => return None,
                    };
                    Some(Candidate {
                        kind,
                        domain: g.domain,
                        id: group["id"].as_str()?.into(),
                        name: group["name"].as_str()?.into(),
                        tags: None,
                        destination: None,
                    })
                })
                .collect();
            candidates.extend(
                items
                    .iter()
                    .filter(|r| r["trashed"] != true)
                    .filter_map(|r| {
                        Some(Candidate {
                            kind: Kind::Reference,
                            domain: g.domain,
                            id: format!("haru-tasks://task/{}", r["id"].as_str()?),
                            name: r["title"].as_str()?.into(),
                            tags: serde_json::from_value(r["tagIDs"].clone()).ok(),
                            destination: r["collectionID"].as_str().map(String::from),
                        })
                    }),
            );
            let q = haru_api::Input {
                body: field(&v, "body")?.into(),
                zone: Some(field(&v, "zone")?.into()),
                surface: Surface::Capture,
                caret: None,
                marked: None,
                candidates: Some(candidates),
                dismissed: serde_json::from_value(v["dismissed"].clone())?,
            };
            let plan = haru_input::analyze(g.domain, &q, chrono::Utc::now())?;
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
        Command::Get(q) => return Ok(json!({"row":get(store,g,&q.id)?})),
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
            let row = get(store, g, &q.id)?;
            if !row["completed"].is_null() {
                return Err("Already completed".into());
            }
            let token=store.change_selection(&json!({"targets":[{"id":q.id,"revision":q.revision}],"now":now,"command":"toggle"}),true)?;
            return Ok(json!({"name":token,"id":q.id}));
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
