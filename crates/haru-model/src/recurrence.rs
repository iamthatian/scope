//! Calendar recurrence uses Foundation's 2001 epoch only at the JSON boundary.
//! Keep a nominal cursor independent of the editable planned date.
use crate::task_date::{self, TaskDate};
use crate::{field, Result};
use chrono::{DateTime, Datelike, Days, Months, NaiveDate, NaiveDateTime};
use chrono_tz::Tz;
use serde_json::{json, Value};

pub(crate) fn local(at: f64, zone: Tz) -> Result<NaiveDateTime> {
    let seconds = (at.floor() as i64)
        .checked_add(haru_calendar::APPLE_EPOCH)
        .ok_or("Invalid time")?;
    let utc = DateTime::from_timestamp(seconds, 0)
        .filter(|v| (1..=9999).contains(&v.year()))
        .ok_or("Invalid time")?;
    Ok(utc.with_timezone(&zone).naive_local())
}
pub(crate) fn resolve(zone: Tz, time: NaiveDateTime) -> Result<f64> {
    Ok(haru_calendar::wall_time(&zone, time, haru_calendar::Gap::Advance)? as f64)
}
fn zone(rule: &Value) -> Result<Tz> {
    Ok(field(rule, "zone")?.parse()?)
}
pub fn check(row: &Value) -> Result<()> {
    if let Some(history) = row.get("history") {
        for item in history.as_array().ok_or("Invalid task history")? {
            if !item["at"].is_number()
                || !item["scheduled"].is_number()
                || !item["skipped"].is_boolean()
            {
                return Err("Invalid occurrence".into());
            }
        }
    }
    let rule = &row["recurrence"];
    if rule.is_null() {
        return Ok(());
    }
    let tz = zone(rule)?;
    for key in ["anchor", "cursor"] {
        local(rule[key].as_f64().ok_or("Missing recurrence date")?, tz)?;
    }
    let kind = field(rule, "unit")?;
    if !rule["calendar"].is_null() {
        let key = field(rule, "calendar")?;
        let anchor = local(rule["anchor"].as_f64().ok_or("Missing anchor")?, tz)?;
        if kind != "year" || !haru_calendar::valid_anchor(key, anchor.date()) {
            return Err("Invalid calendar anchor".into());
        }
    }
    if !matches!(
        kind,
        "day" | "week" | "month" | "year" | "weekdays" | "lastWeekday"
    ) || !rule["interval"]
        .as_u64()
        .is_some_and(|n| (1..=999).contains(&n))
        || !rule["after"].is_boolean()
        || !rule["reset"].is_boolean()
        || !rule["index"].as_u64().is_some_and(|n| n < u32::MAX as u64)
        || !rule["days"]
            .as_u64()
            .is_some_and(|n| (1..=127).contains(&n))
        || (!rule["limit"].is_null()
            && !rule["limit"]
                .as_u64()
                .is_some_and(|n| (1..=99999).contains(&n)))
        || (!rule["until"].is_null() && !rule["until"].is_number())
        || (kind == "weekdays" && rule["interval"] != 1)
    {
        return Err("Invalid recurrence".into());
    }
    Ok(())
}
fn advance(row: &mut Value, date: Option<TaskDate>, old: f64, at: f64, tz: Tz) -> Result<()> {
    let next = match date {
        Some(d) => d.moved(at)?,
        None => TaskDate::new(at, None, true, tz)?,
    };
    if let Some(reminder) = row["reminder"].as_f64() {
        let offset = local(reminder, tz)? - local(old, tz)?;
        row["reminder"] = json!(resolve(
            tz,
            local(next.start, tz)?
                .checked_add_signed(offset)
                .ok_or("Reminder overflow")?
        )?);
    }
    task_date::set(row, Some(next))
}

fn next(rule: &Value, now: f64, skip: bool) -> Result<Option<f64>> {
    let index = rule["index"].as_u64().ok_or("Missing index")? + 1;
    if rule["limit"].as_u64().is_some_and(|n| index >= n) {
        return Ok(None);
    }
    let tz = zone(rule)?;
    let cursor = local(rule["cursor"].as_f64().ok_or("Missing cursor")?, tz)?;
    let anchor = local(rule["anchor"].as_f64().ok_or("Missing anchor")?, tz)?;
    let after = rule["after"] == true && !skip;
    let base = if after {
        local(now, tz)?.date()
    } else {
        cursor.date()
    };
    let interval = rule["interval"].as_u64().ok_or("Missing interval")?;
    let day = match field(rule, "unit")? {
        "day" => base.checked_add_days(Days::new(interval)),
        "week" => base.checked_add_days(Days::new(7 * interval)),
        "weekdays" => {
            let mask = rule["days"].as_u64().ok_or("Missing weekdays")?;
            (1..=7)
                .filter_map(|n| base.checked_add_days(Days::new(n)))
                .find(|d| mask & (1 << d.weekday().num_days_from_monday()) != 0)
        }
        "lastWeekday" => {
            let first = base
                .with_day(1)
                .and_then(|d| d.checked_add_months(Months::new(interval as u32 + 1)))
                .ok_or("Calendar overflow")?;
            (1..=7)
                .filter_map(|n| first.checked_sub_days(Days::new(n)))
                .find(|d| d.weekday() == anchor.weekday())
        }
        "year" if rule["calendar"].is_string() => haru_calendar::anniversary(
            field(rule, "calendar")?,
            anchor.date(),
            base,
            interval as u32,
        ),
        "month" | "year" => {
            let n = interval as u32 * if rule["unit"] == "year" { 12 } else { 1 };
            let shifted = base
                .checked_add_months(Months::new(n))
                .ok_or("Calendar overflow")?;
            if after {
                Some(shifted)
            } else {
                let month = if rule["unit"] == "year" {
                    anchor.month()
                } else {
                    shifted.month()
                };
                (1..=anchor.day())
                    .rev()
                    .find_map(|d| NaiveDate::from_ymd_opt(shifted.year(), month, d))
            }
        }
        _ => return Err("Invalid unit".into()),
    }
    .ok_or("Calendar overflow")?;
    let at = resolve(tz, day.and_time(anchor.time()))?;
    Ok(Some(at).filter(|t| rule["until"].as_f64().is_none_or(|end| *t < end)))
}
pub(crate) fn reset_document(row: &mut Value) -> Result<()> {
    let before = field(row, "body")?;
    let after = reset(before);
    if after == before {
        return Ok(());
    }
    if matches!(row["richVersion"].as_u64(), Some(2 | 3)) {
        // Checked and unchecked markers occupy the same UTF-16 range.
        let mut doc = crate::rich::Fragment::from_row(row)?;
        doc.body = after;
        doc.write_document(row)?;
    } else {
        row["body"] = after.into();
    }
    Ok(())
}

pub fn reset(body: &str) -> String {
    let mut fence = crate::markdown::fences(body);
    let mut result = String::new();
    for line in body.split_inclusive('\n') {
        if !fence.next().unwrap_or(false) {
            if line.trim_start().starts_with("☑ ") {
                result.push_str(&line.replacen('☑', "☐", 1));
                continue;
            }
            if let Some((block, len)) = crate::lists::Block::parse(line) {
                if block.checked {
                    result.push_str(&line[..len].replace("[x]", "[ ]").replace("[X]", "[ ]"));
                    result.push_str(&line[len..]);
                    continue;
                }
            }
        }
        result.push_str(line);
    }
    result
}
pub fn toggle(row: &mut Value, now: f64, skip: bool) -> Result<()> {
    check(row)?;
    if !row["completed"].is_null() {
        if skip {
            return Err("Already completed".into());
        }
        row["completed"] = Value::Null;
        if !row["recurrence"].is_null() {
            if let Some(h) = row["history"].as_array_mut() {
                h.pop();
            }
        }
        return Ok(());
    }
    if row["recurrence"].is_null() {
        if skip {
            return Err("No recurrence".into());
        }
        row["completed"] = json!(now);
        return Ok(());
    }
    let rule = row["recurrence"].clone();
    let nominal = rule["cursor"].as_f64().ok_or("Missing date")?;
    let date = task_date::read(row)?;
    let scheduled = date.map_or(nominal, |d| d.start);
    let event = json!({"taskDate":date,"scheduled":scheduled,"at":now,"skipped":skip});
    if row["history"].is_null() {
        row["history"] = json!([])
    }
    row["history"]
        .as_array_mut()
        .ok_or("Invalid history")?
        .push(event);
    if let Some(at) = next(&rule, now, skip)? {
        let tz = zone(&rule)?;
        advance(row, date, scheduled, at, tz)?;
        row["recurrence"]["cursor"] = json!(at);
        row["recurrence"]["index"] = json!(rule["index"].as_u64().unwrap() + 1);
        if rule["reset"] == true {
            reset_document(row)?;
        }
    } else if skip {
        row["canceled"] = json!(now)
    } else {
        row["completed"] = json!(now)
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn task(unit: &str) -> Value {
        json!({"body":"- [x] A\n~~~\n- [x] B\n~~~","recurrence":{"anchor":0,"cursor":0,"zone":"UTC","unit":unit,"index":0,"days":21,"after":false,"interval":1,"reset":true}})
    }
    #[test]
    fn gap_policies() {
        let zone = chrono_tz::America::New_York;
        let gap = NaiveDate::from_ymd_opt(2025, 3, 9)
            .unwrap()
            .and_hms_opt(2, 30, 0)
            .unwrap();
        assert!(haru_calendar::wall_time(&zone, gap, haru_calendar::Gap::Reject).is_err());
        assert_eq!(
            local(resolve(zone, gap).unwrap(), zone).unwrap().time(),
            chrono::NaiveTime::from_hms_opt(3, 0, 0).unwrap()
        );
    }

    proptest::proptest! {
        #[test]
        fn utc_daily_interval(days in 1u32..=999,at in 0i64..1_000_000_000) {
            let mut t=task("day");
            let r=&mut t["recurrence"];
            r["anchor"]=json!(at);
            r["cursor"]=json!(at);
            r["interval"]=json!(days);
            proptest::prop_assert_eq!(next(r,0.,false).unwrap(),Some(at as f64+86400.*days as f64));
        }
    }

    #[test]
    fn weekly_and_count() {
        let mut t = task("weekdays");
        t["recurrence"]["limit"] = json!(3);
        t["planned"] = json!(5000);
        toggle(&mut t, 12., false).unwrap();
        assert_eq!(t["taskDate"]["start"], 172800.);
        assert_eq!(t["body"], "- [ ] A\n~~~\n- [x] B\n~~~");
        toggle(&mut t, 13., true).unwrap();
        assert_eq!(t["taskDate"]["start"], 345600.);
        toggle(&mut t, 14., false).unwrap();
        assert_eq!(t["completed"], 14.);
        assert_eq!(t["history"][1]["skipped"], true);
    }
    #[test]
    fn calendar_patterns() {
        let mut t = task("month");
        let r = &mut t["recurrence"];
        r["anchor"] = json!(30 * 86400);
        r["cursor"] = r["anchor"].clone();
        let feb = next(r, 0., false).unwrap().unwrap();
        assert_eq!(feb, 58. * 86400.);
        r["cursor"] = json!(feb);
        assert_eq!(next(r, 0., false).unwrap(), Some(89. * 86400.));
        r["after"] = json!(true);
        r["interval"] = json!(3);
        assert_eq!(next(r, 0., false).unwrap(), Some(90. * 86400.));
        let mut t = task("lastWeekday");
        assert_eq!(
            next(&t["recurrence"], 0., false).unwrap(),
            Some(56. * 86400.)
        );
        t["recurrence"]["until"] = json!(56 * 86400);
        assert_eq!(next(&t["recurrence"], 0., false).unwrap(), None);
    }
    #[test]
    fn daylight_saving() {
        let mut t = task("day");
        let tz = chrono_tz::America::New_York;
        let start = resolve(
            tz,
            NaiveDate::from_ymd_opt(2026, 3, 7)
                .unwrap()
                .and_hms_opt(9, 0, 0)
                .unwrap(),
        )
        .unwrap();
        let r = &mut t["recurrence"];
        r["zone"] = json!("America/New_York");
        r["anchor"] = json!(start);
        r["cursor"] = json!(start);
        assert_eq!(next(r, 0., false).unwrap(), Some(start + 23. * 3600.));
    }
}

#[test]
fn yearly_leap_day_recovers_and_last_skip_cancels() {
    let mut task = serde_json::json!({"body":"","recurrence":{"anchor":0,"cursor":0,"zone":"UTC","unit":"year","index":0,"limit":5,"days":1,"interval":1,"after":false,"reset":false}});
    let instant = |year| {
        resolve(
            chrono_tz::UTC,
            NaiveDate::from_ymd_opt(year, 2, 29)
                .unwrap()
                .and_hms_opt(9, 0, 0)
                .unwrap(),
        )
        .unwrap()
    };
    task["recurrence"]["anchor"] = json!(instant(2024));
    task["recurrence"]["cursor"] = json!(instant(2024));
    for _ in 0..4 {
        toggle(&mut task, 10., false).unwrap();
    }
    assert_eq!(task["taskDate"]["start"], instant(2028));
    toggle(&mut task, 12., true).unwrap();
    assert_eq!(task["canceled"], 12.);
    assert!(task["completed"].is_null());
}

/// Explicitly close a completed project cycle. Keep task identities, dependency
/// edges and references stable across devices. Never reset unfinished work.
pub fn advance_project(project: &mut Value, members: &mut [Value], now: f64) -> Result<()> {
    check(project)?;
    let rule = &project["recurrence"];
    let cursor = rule["cursor"]
        .as_f64()
        .ok_or("Configure project recurrence first")?;
    if members.is_empty()
        || members
            .iter()
            .any(|t| !t["completed"].is_number() || !t["recurrence"].is_null())
    {
        return Err("Finish all active tasks and remove individual repeat rules first".into());
    }
    let upcoming = next(rule, now, false)?;
    if let Some(at) = upcoming {
        let tz = zone(rule)?;
        let delta = local(at, tz)?.date() - local(cursor, tz)?.date();
        for task in members {
            let date = task_date::read(task)?;
            let old = date.map_or(cursor, |d| d.start);
            let event =
                json!({"at":task["completed"],"skipped":false,"scheduled":old,"taskDate":date});
            if task["history"].is_null() {
                task["history"] = json!([])
            }
            task["history"]
                .as_array_mut()
                .ok_or("Invalid history")?
                .push(event);
            task.as_object_mut()
                .ok_or("Invalid task")?
                .remove("snoozedUntil");
            task["completed"] = Value::Null;
            let target = resolve(
                tz,
                local(old, tz)?
                    .checked_add_signed(delta)
                    .ok_or("Calendar overflow")?,
            )?;
            advance(task, date, old, target, tz)?;
            if rule["reset"] == true {
                reset_document(task)?;
            }
            task["modified"] = json!(now);
            task["revision"] = json!(task["revision"]
                .as_i64()
                .and_then(|n| n.checked_add(1))
                .ok_or("Invalid revision")?);
        }
        project["recurrence"]["index"] = json!(rule["index"].as_u64().ok_or("Invalid count")? + 1);
        project["recurrence"]["cursor"] = json!(at);
    } else {
        project["recurrence"] = Value::Null;
    }
    project["revision"] = json!(project["revision"]
        .as_i64()
        .and_then(|n| n.checked_add(1))
        .ok_or("Invalid project revision")?);
    Ok(())
}
