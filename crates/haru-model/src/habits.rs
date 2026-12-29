//! Tasks catalog documents, excluded from task scheduling and completion.
//! Each local civil day has one replicated register, including after clearing it.
use crate::{field, Result};
use chrono::NaiveDate;
use serde_json::Value;

fn day(value: &Value, key: &str) -> Result<NaiveDate> {
    let raw = field(value, key)?;
    let date = raw.parse::<NaiveDate>().map_err(|_| "Invalid habit date")?;
    if raw != date.to_string() || raw.len() != 10 {
        return Err("Invalid habit date".into());
    }
    Ok(date)
}

pub fn validate(row: &Value, kind: Option<&str>) -> Result<()> {
    if row["purged"] == true && row["habit"].is_null() && row["checkIn"].is_null() {
        return Ok(());
    }
    if (kind == Some("habit")) != row["habit"].is_object()
        || (kind == Some("habitDay")) != row["checkIn"].is_object()
    {
        return Err("Invalid habit document".into());
    }
    match kind {
        Some("habit") => {
            let habit = &row["habit"];
            let goals = habit["goals"]
                .as_array()
                .filter(|g| !g.is_empty())
                .ok_or("Missing habit goal")?;
            for key in ["plannedMinute", "reminderMinute"] {
                if !habit[key].is_null() && !habit[key].as_u64().is_some_and(|v| v < 1440) {
                    return Err("Invalid habit time".into());
                }
            }
            if !habit["endDay"].is_null() && day(habit, "endDay")? < day(&goals[0], "from")? {
                return Err("End date is before the start date".into());
            }
            if let Some(plans) = habit.get("plans") {
                for (key, minute) in plans.as_object().ok_or("Invalid plans")? {
                    if key.parse::<NaiveDate>().is_err()
                        || !minute.as_u64().is_some_and(|v| v < 1440)
                    {
                        return Err("Invalid planned occurrence".into());
                    }
                }
            }
            if !habit["duration"].is_null()
                && !habit["duration"]
                    .as_u64()
                    .is_some_and(|v| (1..=1440).contains(&v))
            {
                return Err("Invalid habit duration".into());
            }
            let mut previous = None;
            for goal in goals {
                let start = day(goal, "from")?;
                let days = goal["weekdays"].as_array().ok_or("Missing weekdays")?;
                if previous.is_some_and(|p| p >= start)
                    || !matches!(goal["unit"].as_str(), Some("count" | "minutes"))
                    || !goal["target"]
                        .as_u64()
                        .is_some_and(|n| (1..=99999).contains(&n))
                    || !goal["firstWeekday"]
                        .as_u64()
                        .is_some_and(|n| (1..=7).contains(&n))
                    || days
                        .iter()
                        .any(|d| !d.as_u64().is_some_and(|n| (1..=7).contains(&n)))
                    || !matches!(
                        (goal["schedule"].as_str(), days.is_empty()),
                        (Some("daily" | "weekly"), true) | (Some("weekdays"), false)
                    )
                {
                    return Err("Invalid habit goal".into());
                }
                previous = Some(start);
            }
            if !habit["details"].is_string() || !habit["paused"].is_boolean() {
                return Err("Invalid habit properties".into());
            }
        }
        Some("habitDay") => {
            let entry = &row["checkIn"];
            if let Some(sessions) = entry.get("focusSessions") {
                if sessions
                    .as_object()
                    .is_none_or(|s| s.values().any(|v| v.as_u64().is_none_or(|n| n == 0)))
                {
                    return Err("Invalid focus session credit".into());
                }
            }
            let owner = field(entry, "habitID")?;
            let date = day(entry, "day")?;
            if !owner.starts_with("group:")
                || field(row, "id")? != format!("{owner}:{date}")
                || !entry["amount"].as_u64().is_some_and(|n| n <= 99999)
                || field(entry, "zone")?.is_empty()
                || !entry["recorded"].is_number()
            {
                return Err("Invalid habit check-in".into());
            }
        }
        _ => {}
    }
    Ok(())
}
