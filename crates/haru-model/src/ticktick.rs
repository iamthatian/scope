//! Read only. Preserve unconverted metadata beside the original note.
use crate::Result;
use chrono::{DateTime, NaiveDate, NaiveDateTime, TimeZone};
use chrono_tz::Tz;
use serde_json::{json, Value};
use std::collections::HashMap;
fn date(s: &str, tz: Tz) -> Result<Option<i64>> {
    if s.is_empty() {
        return Ok(None);
    }
    let instant = if let Ok(t) = DateTime::parse_from_rfc3339(s) {
        t.timestamp()
    } else if let Ok(t) = DateTime::parse_from_str(s, "%Y-%m-%dT%H:%M:%S%.f%z") {
        t.timestamp()
    } else {
        let d = NaiveDateTime::parse_from_str(s, "%Y-%m-%d %H:%M:%S")
            .or_else(|_| NaiveDateTime::parse_from_str(s, "%Y-%m-%dT%H:%M:%S"))
            .or_else(|_| {
                NaiveDate::parse_from_str(s, "%Y-%m-%d").map(|d| d.and_time(chrono::NaiveTime::MIN))
            })?;
        tz.from_local_datetime(&d)
            .earliest()
            .ok_or("Nonexistent local time")?
            .timestamp()
    };
    Ok(Some(instant - 978307200))
}
pub fn parse(input: &str, zone: &str) -> Result<Value> {
    let default: Tz = zone.parse()?;
    let mut reader = csv::ReaderBuilder::new()
        .has_headers(false)
        .flexible(true)
        .from_reader(input.as_bytes());
    let mut records = reader.records();
    let header = records
        .by_ref()
        .take(16)
        .find_map(|record| match record {
            Err(e) => Some(Err(e)),
            Ok(r)
                if ["Title", "List Name", "Status"]
                    .iter()
                    .all(|k| r.iter().any(|s| s.trim() == *k)) =>
            {
                Some(Ok(r))
            }
            _ => None,
        })
        .transpose()?
        .ok_or("Expected TickTick CSV headers")?;
    let columns = header.iter().map(str::trim).collect::<Vec<_>>();
    let mut rows = vec![];
    let mut ids = HashMap::new();
    let mut skipped = 0;
    for line in records {
        let rec = line?;
        if rec.iter().all(|s| s.trim().is_empty()) {
            continue;
        }
        if rec.len() != header.len() {
            return Err(format!("Unexpected column count on record {}", rows.len() + 1).into());
        }
        let get = |name: &str| {
            columns
                .iter()
                .position(|s| *s == name)
                .and_then(|i| rec.get(i))
                .unwrap_or("")
                .trim()
        };
        if get("Title").is_empty() || get("Kind").eq_ignore_ascii_case("NOTE") {
            skipped += 1;
            continue;
        }
        let key = get("taskId");
        if !key.is_empty() && ids.insert(key.to_owned(), rows.len()).is_some() {
            return Err("Duplicate TickTick id".into());
        }
        let tz = if get("Timezone").is_empty() {
            default
        } else {
            get("Timezone").parse()?
        };
        let mut body = get("Content").to_owned();
        for k in [
            "Folder Name",
            "List Name",
            "Column Name",
            "Tags",
            "Reminder",
            "Repeat",
            "Status",
            "parentId",
        ] {
            if !matches!(get(k), "" | "0" | "[]") {
                body.push_str(&format!("\n{k}: {}", get(k)));
            }
        }
        let priority = match get("Priority") {
            "5" => Some(3),
            "3" => Some(2),
            "1" => Some(1),
            _ => None,
        };
        let completed = matches!(get("Status"), "1" | "2");
        let planned = date(get("Start Date"), tz)?;
        let due = date(get("Due Date"), tz)?;
        let base = planned.or(due);
        let repeat = base.and_then(|t| repeat(get("Repeat"), t, tz));
        let reminder = base.and_then(|t| alert(get("Reminder"), t));
        let section = (!get("Column Name").is_empty()).then(|| get("Column Name"));
        rows.push(json!({"folder":get("Folder Name"),"list":get("List Name"),"tags":get("Tags"),"section":section,"created":date(get("Created Time"),tz)?,"recurrence":repeat,"reminder":reminder,"title":get("Title"),"body":body.trim(),"priority":priority,"planned":planned,"date":due,"completed":date(get("Completed Time"),tz)?,"closed":completed,"parent":get("parentId")}));
    }
    for row in &mut rows {
        row["parent"] = json!(row["parent"]
            .as_str()
            .filter(|s| !s.is_empty() && *s != "0")
            .and_then(|k| ids.get(k)));
    }
    if rows.is_empty() {
        return Err("No task records in backup".into());
    }
    Ok(json!({"rows":rows,"skipped":skipped}))
}
#[test]
fn backup() {
    let s="Version:7\nTitle,List Name,Status,Content,taskId,parentId,Due Date,Priority\n하루,Home,0,\"one, two\nthree\",a,,2001-01-01,5\nChild,Home,1,,b,a,,0";
    let r = parse(s, "Asia/Seoul").unwrap();
    assert_eq!(r["rows"][1]["parent"], 0);
    assert_eq!(r["rows"][0]["date"], -32400);
    assert_eq!(r["rows"][0]["priority"], 3);
    assert!(parse("Title\nx", "UTC").is_err());
}

fn alert(input: &str, base: i64) -> Option<i64> {
    let s = input.strip_prefix("TRIGGER:").unwrap_or(input);
    if s == "PT0S" || s == "PT0M" {
        return Some(base);
    }
    let rest = s.strip_prefix("-P")?;
    let (amount, factor) = if let Some(d) = rest.strip_suffix('D') {
        (d, 86400)
    } else if let Some(h) = rest.strip_prefix('T')?.strip_suffix('H') {
        (h, 3600)
    } else {
        (rest.strip_prefix('T')?.strip_suffix('M')?, 60)
    };
    let seconds = amount.parse::<i64>().ok()?.checked_mul(factor)?;
    (0..=31536000).contains(&seconds).then_some(base - seconds)
}
fn repeat(input: &str, at: i64, tz: Tz) -> Option<Value> {
    let mut unit = None;
    let mut days = 0;
    let mut interval = 1;
    let mut count = None;
    for part in input.strip_prefix("RRULE:").unwrap_or(input).split(';') {
        let (key, v) = part.split_once('=')?;
        match key {
            "FREQ" => {
                unit = Some(match v {
                    "DAILY" => "day",
                    "WEEKLY" => "week",
                    "MONTHLY" => "month",
                    "YEARLY" => "year",
                    _ => return None,
                })
            }
            "INTERVAL" => interval = v.parse::<u32>().ok()?,
            "COUNT" => count = Some(v.parse::<u32>().ok()?),
            "BYDAY" => {
                for d in v.split(',') {
                    days |= 1
                        << ["MO", "TU", "WE", "TH", "FR", "SA", "SU"]
                            .iter()
                            .position(|&s| s == d)?;
                }
            }
            "WKST" if v == "MO" => (),
            _ => return None,
        }
    }
    let mut unit = unit?;
    if days != 0 {
        if unit != "week" || interval != 1 {
            return None;
        }
        unit = "weekdays";
    } else {
        days = 1
    }
    if !(1..=999).contains(&interval) || count.is_some_and(|n| !(1..=99999).contains(&n)) {
        return None;
    }
    Some(
        json!({"anchor":at,"cursor":at,"unit":unit,"interval":interval,"after":false,"reset":true,"index":0,"days":days,"zone":tz.name(),"limit":count}),
    )
}
