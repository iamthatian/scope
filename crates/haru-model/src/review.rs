//! On-demand projections only. No duplicated board, timeline or review state.
use crate::{field, Result};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashSet};

pub fn review(rows: &[Value], v: &Value) -> Result<Value> {
    let start = v["dayStart"].as_f64().ok_or("Missing week start")?;
    let end = v["dayEnd"]
        .as_f64()
        .filter(|n| *n > start)
        .ok_or("Invalid week")?;
    let within = |at: &Value| at.as_f64().is_some_and(|n| n >= start && n < end);
    let mut board: BTreeMap<String, Vec<&str>> = BTreeMap::new();
    let mut finished = vec![];
    let mut upcoming = vec![];
    let mut timeline = vec![];
    let mut dependencies = vec![];
    let mut focus = 0.;
    let mut reserved = 0.;
    let mut estimates = 0;
    let mut ongoing = 0;
    let mut sessions = 0;
    let mut longest = 0_f64;
    let mut skipped = 0;
    let mut completions = 0;
    let scope = v["names"].as_array().map(|values| {
        values
            .iter()
            .filter_map(Value::as_str)
            .collect::<HashSet<_>>()
    });
    let visible = rows
        .iter()
        .filter(|r| r.get("kind").is_none() && r["trashed"] == false);
    let done: HashSet<_> = visible
        .clone()
        .filter(|t| t["completed"].is_number())
        .filter_map(|t| t["id"].as_str())
        .collect();
    let dag = crate::graph::Dependencies::new(rows);
    for row in visible {
        let id = field(row, "id")?;
        for work in row["sessions"].as_array().into_iter().flatten() {
            let a = work["start"].as_f64().ok_or("Missing start")?.max(start);
            let b = work["end"].as_f64().ok_or("Missing end")?.min(end);
            if b > a {
                sessions += 1;
                longest = longest.max(b - a);
                focus += b - a;
            }
        }
        if row["canceled"].is_null() {
            let mut measure = |date: crate::task_date::TaskDate| -> Result<()> {
                if date.overlaps(start, end) {
                    if date.timed() {
                        reserved += (date.due().min(end) - date.start.max(start)).max(0.);
                    }
                    let minutes = crate::task_date::estimate(row).unwrap_or_default();
                    if date.days_until(date.due())? > 0 {
                        ongoing += minutes;
                    } else {
                        estimates += minutes;
                    }
                }
                Ok(())
            };
            if let Some(date) = crate::task_date::get(row) {
                measure(date)?;
            }
            for event in row["history"].as_array().into_iter().flatten() {
                if event["skipped"] == false && event["at"] != row["completed"] {
                    if let Some(date) = crate::task_date::get(event) {
                        measure(date)?;
                    }
                }
            }
        }
        let mut count = usize::from(within(&row["completed"]));
        for event in row["history"].as_array().into_iter().flatten() {
            if event["skipped"] == true && within(&event["at"]) {
                skipped += 1;
            }
            if event["skipped"] == false
                && within(&event["at"])
                && event["at"].as_f64() != row["completed"].as_f64()
            {
                count += 1;
            }
        }
        if count > 0 {
            finished.push(id);
            completions += count;
        }
        if row["completed"].is_number() || row["canceled"].is_number() {
            continue;
        }
        if crate::task_date::get(row).is_some_and(|d| d.overlaps(start, end)) {
            upcoming.push(id)
        }
        if scope.as_ref().is_some_and(|s| !s.contains(id)) {
            continue;
        }
        let state = row["status"].as_str().unwrap_or_default().trim();
        board.entry(state.into()).or_default().push(id);
        let deps: Vec<_> = dag.effective(row).filter(|d| !done.contains(d)).collect();
        let date = crate::task_date::get(row);
        if let Some(d) = date {
            let range = d.end.is_some();
            timeline.push(json!({"id":id,"start":range.then_some(d.start),"end":d.end,"deadline":(!range).then_some(d.start),"prerequisites":deps}));
        }
        if !deps.is_empty() || row["waiting"] == true {
            dependencies.push(json!({"id":id,"prerequisites":deps,"at":date.map(|d|d.start)}));
        }
    }
    let placement = |item: &Value| {
        item["start"]
            .as_f64()
            .or_else(|| item["deadline"].as_f64())
            .unwrap_or(f64::INFINITY)
    };
    timeline.sort_by(|a, b| {
        placement(a)
            .total_cmp(&placement(b))
            .then_with(|| a["id"].as_str().cmp(&b["id"].as_str()))
    });
    dependencies.sort_by(|a, b| {
        a["at"]
            .as_f64()
            .unwrap_or(f64::INFINITY)
            .total_cmp(&b["at"].as_f64().unwrap_or(f64::INFINITY))
    });
    Ok(
        json!({"reserved":reserved,"estimates":estimates,"ongoing":ongoing,"insights":insights(rows,v),"timeline":timeline,"board":board,"done":finished,"planned":upcoming,"dependencies":dependencies,"focus":focus,"count":completions,"sessionCount":sessions,"longest":longest,"skips":skipped}),
    )
}
#[test]
fn deadline_does_not_allocate_work() {
    let rows = json!([
        {"id":"a","trashed":false,"planned":30,"duration":5,"date":800},
        {"id":"b","trashed":false,"date":20},
        {"id":"c","trashed":false,"start":10}
    ]);
    let report = review(rows.as_array().unwrap(), &json!({"dayStart":5,"dayEnd":12})).unwrap();
    assert_eq!(
        report["timeline"],
        json!([
            {"id":"c","start":null,"end":null,"deadline":10.0,"prerequisites":[]},
            {"id":"b","start":null,"end":null,"deadline":20.0,"prerequisites":[]},
            {"id":"a","start":null,"end":null,"deadline":800.0,"prerequisites":[]}
        ])
    );
}

#[test]
fn week_and_dependencies() {
    let rows = json!([{"id":"a","trashed":false,"completed":10,"history":[{"at":10,"skipped":false},{"at":6,"skipped":false}],"sessions":[{"start":1,"end":8}]},
 {"id":"b","trashed":false,"planned":12,"dependencies":["a","missing"],"status":"Next"}]);
    let r = review(rows.as_array().unwrap(), &json!({"dayStart":5,"dayEnd":12})).unwrap();
    assert_eq!(r["focus"], 3.);
    assert_eq!(r["count"], 2);
    assert_eq!(r["planned"], json!([]));
    assert_eq!(r["board"]["Next"], json!(["b"]));
    assert_eq!(
        r["timeline"],
        json!([{"id":"b","start":null,"end":null,"deadline":12.0,"prerequisites":["missing"]}])
    );
    assert_eq!(r["dependencies"][0]["prerequisites"], json!(["missing"]));
}

// Platform-provided week boundaries preserve local calendar weeks across DST.
fn insights(rows: &[Value], v: &Value) -> Value {
    let bounds: Vec<_> = v["boundaries"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_f64)
        .collect();
    if bounds.len() != 9 || !bounds.windows(2).all(|p| p[0] < p[1]) {
        return Value::Null;
    }
    let now = v["now"].as_f64().unwrap_or(bounds[8]);
    let mut groups = BTreeMap::<&str, Vec<&Value>>::new();
    for row in rows
        .iter()
        .filter(|r| r.get("kind").is_none() && r["trashed"] == false)
    {
        groups.entry("").or_default().push(row);
        if let Some(p) = row["collectionID"].as_str() {
            groups.entry(p).or_default().push(row)
        }
    }
    let mut report = json!({});
    for (id, items) in groups {
        let mut counts = [0; 8];
        let mut added = [0; 8];
        let mut points = [0u64; 8];
        let (mut workload, mut remaining, mut stale, mut estimate, mut actual) =
            (0u64, 0u64, 0, 0u64, 0.);
        let mut time = BTreeMap::<String, f64>::new();
        let bucket = |t: f64| bounds.windows(2).position(|p| p[0] <= t && t < p[1]);
        for row in items {
            if let Some(i) = row["created"].as_f64().and_then(bucket) {
                added[i] += 1;
            }
            let weight = row["effort"].as_u64().unwrap_or(1);
            let duration = crate::task_date::estimate(row).unwrap_or(0);
            let completed = row["completed"].as_f64();
            for event in row["history"].as_array().into_iter().flatten() {
                if event["skipped"] == false && event["at"].as_f64() != completed {
                    if let Some(i) = event["at"].as_f64().and_then(bucket) {
                        counts[i] += 1;
                    }
                }
            }
            if let Some(t) = completed {
                if let Some(i) = bucket(t) {
                    counts[i] += 1;
                    points[i] += weight
                }
                let seconds = row["sessions"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .map(|s| {
                        (s["end"].as_f64().unwrap_or(0.) - s["start"].as_f64().unwrap_or(0.))
                            .max(0.)
                    })
                    .sum::<f64>();
                if seconds > 0. && duration > 0 {
                    actual += seconds;
                    estimate += duration;
                }
            } else if row["canceled"].is_null() {
                workload += duration;
                remaining += weight;
                if row["modified"]
                    .as_f64()
                    .is_some_and(|t| t < now - 14. * 86400.)
                {
                    stale += 1;
                }
            }
            let mut last = row["created"].as_f64();
            let mut state = "ready";
            for event in row["activity"]
                .as_array()
                .into_iter()
                .flatten()
                .filter(|e| e["key"] == "status")
            {
                let Some(at) = event["at"].as_f64() else {
                    continue;
                };
                if let Some(t) = last {
                    if at > t {
                        *time.entry(state.into()).or_default() += at - t;
                    }
                }
                last = Some(at);
                state = event["to"].as_str().unwrap_or("ready").trim_matches('"');
                if state == "null" {
                    state = "ready"
                }
            }
            if let Some(t) = last {
                let end = completed
                    .or_else(|| row["canceled"].as_f64())
                    .unwrap_or(now);
                if end > t {
                    *time.entry(state.into()).or_default() += end - t;
                }
            }
        }
        let recent = &points[3..7];
        let projected = if remaining > 0
            && recent.iter().filter(|p| **p > 0).count() >= 2
            && bounds[7] <= now
            && now < bounds[8]
        {
            Some(
                now + (bounds[7] - bounds[3]) * remaining as f64
                    / recent.iter().sum::<u64>() as f64,
            )
        } else {
            None
        };
        let weeks: Vec<_> = (0..8)
            .map(|i| json!({"start":bounds[i],"count":counts[i],"added":added[i]}))
            .collect();
        report[id] = json!({"weeks":weeks,"workload":workload,"forecast":projected,"stale":stale,"estimate":estimate,"actual":actual,"statusTime":time});
    }
    report
}
