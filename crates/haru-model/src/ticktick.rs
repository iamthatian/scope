//! Read only. Preserve unconverted metadata beside the original note.
use crate::Result;
use chrono::{DateTime, NaiveDate, NaiveDateTime};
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
        return Ok(Some(haru_calendar::wall_time(
            &tz,
            d,
            haru_calendar::Gap::Reject,
        )?));
    };
    Ok(Some(instant - haru_calendar::APPLE_EPOCH))
}
#[derive(Default, serde::Deserialize)]
#[serde(default)]
struct BackupRow<'a> {
    #[serde(rename = "Column Name")]
    column_name: &'a str,
    #[serde(rename = "Completed Time")]
    completed_time: &'a str,
    #[serde(rename = "Content")]
    content: &'a str,
    #[serde(rename = "Created Time")]
    created_time: &'a str,
    #[serde(rename = "Due Date")]
    due_date: &'a str,
    #[serde(rename = "Folder Name")]
    folder_name: &'a str,
    #[serde(rename = "Kind")]
    kind: &'a str,
    #[serde(rename = "List Name")]
    list_name: &'a str,
    #[serde(rename = "Priority")]
    priority: &'a str,
    #[serde(rename = "Reminder")]
    reminder: &'a str,
    #[serde(rename = "Repeat")]
    repeat: &'a str,
    #[serde(rename = "Start Date")]
    start_date: &'a str,
    #[serde(rename = "Status")]
    status: &'a str,
    #[serde(rename = "Tags")]
    tags: &'a str,
    #[serde(rename = "Timezone")]
    timezone: &'a str,
    #[serde(rename = "Title")]
    title: &'a str,
    #[serde(rename = "parentId")]
    parent_id: &'a str,
    #[serde(rename = "taskId")]
    task_id: &'a str,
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
    let mut header = header;
    header.trim();
    let mut rows = vec![];
    let mut ids = HashMap::new();
    let mut skipped = 0;
    for line in records {
        let mut rec = line?;
        rec.trim();
        if rec.iter().all(|s| s.trim().is_empty()) {
            continue;
        }
        if rec.len() != header.len() {
            return Err(format!("Unexpected column count on record {}", rows.len() + 1).into());
        }
        let row: BackupRow = rec.deserialize(Some(&header))?;
        if row.title.is_empty() || row.kind.eq_ignore_ascii_case("NOTE") {
            skipped += 1;
            continue;
        }
        let key = row.task_id;
        if !key.is_empty() && ids.insert(key.to_owned(), rows.len()).is_some() {
            return Err("Duplicate TickTick id".into());
        }
        let tz = if row.timezone.is_empty() {
            default
        } else {
            row.timezone.parse()?
        };
        let mut body = row.content.to_owned();
        for (k, value) in [
            ("Folder Name", row.folder_name),
            ("List Name", row.list_name),
            ("Column Name", row.column_name),
            ("Tags", row.tags),
            ("Reminder", row.reminder),
            ("Repeat", row.repeat),
            ("Status", row.status),
            ("parentId", row.parent_id),
        ] {
            if !matches!(value, "" | "0" | "[]") {
                body.push_str(&format!("\n{k}: {value}"));
            }
        }
        let priority = match row.priority {
            "5" => Some(3),
            "3" => Some(2),
            "1" => Some(1),
            _ => None,
        };
        let completed = matches!(row.status, "1" | "2");
        let planned = date(row.start_date, tz)?;
        let due = date(row.due_date, tz)?;
        let base = planned.or(due);
        let mut task_date = None;
        if let Some(at) = base {
            let end = due.filter(|b| *b > at).map(|b| b as f64);
            let timed = crate::recurrence::local(at as f64, tz)?.time() != chrono::NaiveTime::MIN
                || crate::recurrence::local(end.unwrap_or(at as f64), tz)?.time()
                    != chrono::NaiveTime::MIN;
            task_date = Some(crate::task_date::TaskDate::new(at as f64, end, timed, tz)?);
        }
        let repeat = base.and_then(|t| repeat(row.repeat, t, tz));
        let reminder = base.and_then(|t| alert(row.reminder, t));
        let section = (!row.column_name.is_empty()).then_some(row.column_name);
        rows.push(json!({"folder":row.folder_name,"list":row.list_name,"tags":row.tags,"section":section,"created":date(row.created_time,tz)?,"recurrence":repeat,"reminder":reminder,"title":row.title,"body":body.trim(),"priority":priority,"taskDate":task_date,"completed":date(row.completed_time,tz)?,"closed":completed,"parent":row.parent_id}));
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
    assert_eq!(r["rows"][0]["taskDate"]["start"], -32400.0);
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
    use rrule::{Frequency, NWeekday, RRule};
    let raw = input.strip_prefix("RRULE:").unwrap_or(input);
    // Only import rules that our task model can represent exactly.
    let mut seen = std::collections::HashSet::new();
    for part in raw.split(';') {
        let (key, value) = part.split_once('=')?;
        if !seen.insert(key)
            || value.is_empty()
            || !matches!(key, "FREQ" | "INTERVAL" | "COUNT" | "BYDAY" | "WKST")
        {
            return None;
        }
    }
    let rule = raw.parse::<RRule<rrule::Unvalidated>>().ok()?;
    if rule.get_week_start() != chrono::Weekday::Mon {
        return None;
    }
    let mut unit = match rule.get_freq() {
        Frequency::Daily => "day",
        Frequency::Weekly => "week",
        Frequency::Monthly => "month",
        Frequency::Yearly => "year",
        _ => return None,
    };
    let mut days = 0u8;
    for day in rule.get_by_weekday() {
        let NWeekday::Every(d) = day else { return None };
        days |= 1 << d.num_days_from_monday();
    }
    let interval = rule.get_interval();
    let count = rule.get_count();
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

#[test]
fn representable_rules_only() {
    let parse = |s| repeat(s, 0, chrono_tz::UTC);
    let weekly = parse("RRULE:FREQ=WEEKLY;BYDAY=MO,WE,SU;COUNT=4;WKST=MO").unwrap();
    assert_eq!(weekly["days"], 69);
    assert_eq!(weekly["limit"], 4);
    for s in [
        "FREQ=WEEKLY;BYDAY=-1MO",
        "FREQ=WEEKLY;WKST=SU",
        "FREQ=MONTHLY;BYMONTHDAY=2",
        "FREQ=DAILY;COUNT=0",
        "FREQ=DAILY;INTERVAL=1000",
        "FREQ=WEEKLY;BYDAY=TU;INTERVAL=2",
        "FREQ=DAILY;FREQ=MONTHLY",
        "COUNT=2",
    ] {
        assert!(parse(s).is_none(), "{s}");
    }
}
