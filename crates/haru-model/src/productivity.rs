use crate::{field, Result};
use chrono::{Datelike, Days, NaiveDate};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

// Time is supplied explicitly. Suspending the app never advances a stored counter.
pub fn phases(start: f64, minutes: u64) -> Result<Vec<Value>> {
    if !(1..=120).contains(&minutes) || !start.is_finite() {
        return Err("Choose 1–120 focus minutes".into());
    }
    let mut at = start;
    let mut out = vec![];
    for round in 1..=4 {
        for (work, len) in [(true, minutes), (false, if round == 4 { 15 } else { 5 })] {
            let end = at + len as f64 * 60.;
            out.push(json!({"start":at,"end":end,"work":work,"round":round}));
            at = end;
        }
    }
    Ok(out)
}
pub fn record(row: &mut Value, start: f64, now: f64) -> Result<()> {
    let now = row["focusPausedAt"].as_f64().unwrap_or(now).min(now);
    let now = row["countdownMinutes"]
        .as_f64()
        .map_or(now, |m| now.min(start + m * 60.));
    let slices = if let Some(n) = row["pomodoro"].as_u64() {
        phases(start, n)?
    } else {
        vec![json!({"start":start,"end":now.max(start),"work":true})]
    };
    if row["sessions"].is_null() {
        row["sessions"] = json!([]);
    }
    let sessions = row["sessions"].as_array_mut().ok_or("Invalid sessions")?;
    for s in slices {
        let a = s["start"].as_f64().ok_or("Invalid focus start")?;
        let b = s["end"].as_f64().ok_or("Invalid focus end")?.min(now);
        if s["work"] == true && b > a {
            sessions.push(json!({"start":a,"end":b}));
        }
    }
    let fields = row.as_object_mut().ok_or("Invalid task")?;
    for key in ["pomodoro", "focusPausedAt", "countdownMinutes"] {
        fields.remove(key);
    }
    row["focusStart"] = Value::Null;
    Ok(())
}
pub fn quadrant(row: &Value, end: f64) -> usize {
    let urgent = crate::task_date::get(row)
        .map(|d| d.due())
        .is_some_and(|d| d < end);
    let important = row["priority"].as_i64().unwrap_or(0) >= 2 || row["pinned"] == true;
    match (important, urgent) {
        (true, true) => 0,
        (true, false) => 1,
        (false, true) => 2,
        _ => 3,
    }
}

fn day(s: &str) -> Result<NaiveDate> {
    Ok(NaiveDate::parse_from_str(s, "%Y-%m-%d")?)
}
pub fn tracking(rows: &[Value], today: &str) -> Result<Value> {
    let today = day(today)?;
    let mut habits = BTreeMap::<String, BTreeSet<NaiveDate>>::new();
    let mut dates = vec![];
    for row in rows {
        if row["trashed"] == true {
            continue;
        }
        let d = day(field(row, "day")?)?;
        match row["tracking"].as_str() {
            Some("habit") => {
                habits
                    .entry(field(row, "name")?.to_owned())
                    .or_default()
                    .insert(d);
            }
            Some("annual" | "countdown") => {
                let mut next = d;
                if row["tracking"] == "annual" && d < today {
                    for y in today.year()..=today.year() + 8 {
                        if let Some(at) = d.with_year(y).filter(|t| *t >= today) {
                            next = at;
                            break;
                        }
                    }
                }
                dates.push(json!({"id":field(row,"id")?,"days":(next-today).num_days()}));
            }
            _ => (),
        }
    }
    dates.sort_by_key(|d| d["days"].as_i64());
    let mut result = vec![];
    for (name, days) in habits {
        let done = days.contains(&today);
        let mut cursor = if done { Some(today) } else { today.pred_opt() };
        let mut streak = 0;
        while let Some(d) = cursor.filter(|d| days.contains(d)) {
            streak += 1;
            cursor = d.pred_opt();
        }
        let week = (0..7)
            .rev()
            .map(|n| {
                today
                    .checked_sub_days(Days::new(n))
                    .is_some_and(|d| days.contains(&d))
            })
            .collect::<Vec<_>>();
        result.push(json!({"name":name,"done":done,"week":week,"streak":streak,"total":days.range(..=today).count()}));
    }
    Ok(json!({"habits":result,"dates":dates}))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn timer_excludes_breaks_and_caps_sleep() {
        let mut t = json!({"focusStart":0,"pomodoro":25});
        record(&mut t, 0., 1900.).unwrap();
        assert_eq!(
            t["sessions"],
            json!([{"start":0.0,"end":1500.0},{"start":1800.0,"end":1900.0}])
        );
        let mut t = json!({"pomodoro":25});
        record(&mut t, 0., 999999.).unwrap();
        assert_eq!(t["sessions"].as_array().unwrap().len(), 4);
        assert!(phases(0., 0).is_err());
    }
    #[test]
    fn countdown_caps_sleep_and_paused_time() {
        let mut task = json!({"focusStart": 10, "countdownMinutes": 2});
        record(&mut task, 10., 2000.).unwrap();
        assert_eq!(task["sessions"], json!([{"start":10.0,"end":130.0}]));
        assert!(task["countdownMinutes"].is_null());
        let mut paused = json!({"focusStart":10,"focusPausedAt":35,"countdownMinutes":2});
        record(&mut paused, 10., 500.).unwrap();
        assert_eq!(paused["sessions"], json!([{"start":10.0,"end":35.0}]));
        assert!(paused["focusPausedAt"].is_null());
    }
    #[test]
    fn matrix() {
        for (i, t) in [
            json!({"date":9,"priority":2}),
            json!({"date":10,"pinned":true}),
            json!({"date":0}),
            json!({}),
        ]
        .iter()
        .enumerate()
        {
            assert_eq!(quadrant(t, 10.), i);
        }
    }
    #[test]
    fn streaks() {
        let h = json!({"tracking":"habit","name":"산책","day":"2025-12-31"});
        let a = json!({"tracking":"annual","id":"1","day":"2024-02-29"});
        let r = tracking(&[h.clone(), h, a], "2026-01-01").unwrap();
        assert_eq!(r["habits"][0]["streak"], 1);
        assert_eq!(r["habits"][0]["total"], 1);
        assert_eq!(r["dates"][0]["days"], 789);
    }
}

pub fn extract(text: &str) -> Vec<String> {
    let body = text
        .replace(" 그리고 ", "\n")
        .replace(" and then ", "\n")
        .replace(" 다음으로 ", "\n");
    let mut result = vec![];
    for line in body.lines() {
        let mut start = 0;
        for (i, ch) in line.char_indices() {
            let end = i + ch.len_utf8();
            if matches!(ch, ';' | '。' | '?' | '.' | '!')
                && (line[end..].starts_with(char::is_whitespace) || end == line.len())
            {
                let part = line[start..i].trim();
                if !part.is_empty() {
                    result.push(part.to_owned());
                }
                start = end;
            }
        }
        let part = line[start..].trim();
        if !part.is_empty() {
            result.push(part.to_owned());
        }
    }
    result
}
#[test]
fn speech() {
    assert_eq!(
        extract("우유 구매 그리고 산책. Call Ian at 2.30 and then run!"),
        ["우유 구매", "산책", "Call Ian at 2.30", "run"]
    );
}
