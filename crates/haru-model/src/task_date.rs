//! Task dates use the bridge's Foundation epoch. Day endpoints are inclusive
//! local calendar boundaries. Timed intervals are half-open.
use crate::{
    recurrence::{local, resolve},
    Result,
};
use chrono::{NaiveTime, TimeDelta};
use chrono_tz::Tz;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Copy, Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Kind {
    Day,
    Instant,
    DayRange,
    TimeRange,
}

#[derive(Copy, Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct TaskDate {
    pub kind: Kind,
    pub start: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub end: Option<f64>,
    pub zone: Tz,
}
impl TaskDate {
    pub fn new(start: f64, end: Option<f64>, timed: bool, zone: Tz) -> Result<Self> {
        let kind = match (timed, end.is_some()) {
            (false, false) => Kind::Day,
            (true, false) => Kind::Instant,
            (false, true) => Kind::DayRange,
            (true, true) => Kind::TimeRange,
        };
        let date = Self {
            kind,
            start,
            end,
            zone,
        };
        date.check()?;
        Ok(date)
    }
    pub fn timed(self) -> bool {
        matches!(self.kind, Kind::Instant | Kind::TimeRange)
    }
    pub fn due(self) -> f64 {
        self.end.unwrap_or(self.start)
    }
    pub fn minutes(self) -> Option<u64> {
        (self.kind == Kind::TimeRange)
            .then(|| ((self.due() - self.start) / 60.).round().max(1.) as u64)
    }
    pub fn check(self) -> Result<()> {
        if self.end.is_some() != matches!(self.kind, Kind::TimeRange | Kind::DayRange)
            || self.due() < self.start
            || (self.kind == Kind::TimeRange && self.due() == self.start)
        {
            return Err("Invalid task interval".into());
        }
        for at in [self.start, self.due()] {
            let time = local(at, self.zone)?;
            if !self.timed() && at != resolve(self.zone, time.date().into())? {
                return Err("Expected start of day".into());
            }
        }
        Ok(())
    }
    pub fn days_until(self, at: f64) -> Result<i64> {
        Ok((local(at, self.zone)?.date() - local(self.start, self.zone)?.date()).num_days())
    }
    pub fn shifted(self, at: f64, days: i64) -> Result<f64> {
        let offset = TimeDelta::try_days(days).ok_or("Invalid offset")?;
        let time = local(at, self.zone)?
            .checked_add_signed(offset)
            .ok_or("Date overflow")?;
        Ok(resolve(
            self.zone,
            if self.timed() {
                time
            } else {
                time.date().into()
            },
        )? + (at - at.floor()))
    }
    pub fn moved(self, at: f64) -> Result<Self> {
        let mut next = self;
        next.start = if self.timed() {
            at
        } else {
            resolve(self.zone, local(at, self.zone)?.date().into())?
        };
        if let Some(end) = self.end {
            let days =
                (local(end, self.zone)?.date() - local(self.start, self.zone)?.date()).num_days();
            next.end = Some(if self.timed() {
                next.start + (end - self.start)
            } else {
                self.shifted(next.start, days)?
            });
        }
        next.check()?;
        Ok(next)
    }
    pub fn overlaps(self, a: f64, b: f64) -> bool {
        self.start < b
            && if self.kind == Kind::TimeRange {
                self.due() > a
            } else {
                self.due() >= a
            }
    }
}
pub fn estimate(row: &Value) -> Option<u64> {
    row["estimate"]
        .as_u64()
        .or_else(|| row["duration"].as_u64())
}
pub fn read(row: &Value) -> Result<Option<TaskDate>> {
    if !row["taskDate"].is_null() {
        let d: TaskDate = serde_json::from_value(row["taskDate"].clone())?;
        d.check()?;
        return Ok(Some(d));
    }
    let due = row["date"].as_f64();
    let planned = row["planned"].as_f64();
    let start = row["start"].as_f64();
    let Some(at) = due.or(planned).or(start) else {
        return Ok(None);
    };
    let zone = match row["recurrence"]["zone"].as_str() {
        Some(zone) => zone.parse()?,
        None => iana_time_zone::get_timezone()
            .ok()
            .and_then(|name| name.parse().ok())
            .unwrap_or(chrono_tz::UTC),
    };
    let timed = local(at, zone)?.time() != NaiveTime::MIN || at.fract() != 0.;
    if let (Some(a), Some(b)) = (start, due) {
        if a < b && (local(a, zone)?.time() != NaiveTime::MIN) == timed {
            return TaskDate::new(a, Some(b), timed, zone).map(Some);
        }
    }
    let end = if timed && planned == Some(at) && due.is_none() {
        estimate(row).map(|m| at + 60. * m as f64)
    } else {
        None
    };
    TaskDate::new(at, end, timed, zone).map(Some)
}
pub fn get(row: &Value) -> Option<TaskDate> {
    read(row).ok().flatten()
}
pub fn set(row: &mut Value, date: Option<TaskDate>) -> Result<()> {
    if let Some(d) = date {
        d.check()?
    }
    let mut backup = json!({});
    for key in ["planned", "date", "start", "duration"] {
        if let Some(value) = row
            .as_object_mut()
            .ok_or("Invalid task")?
            .remove(key)
            .filter(|v| !v.is_null())
        {
            if key == "duration" && row["estimate"].is_null() {
                row["estimate"] = value.clone();
            }
            backup[key] = value;
        }
    }
    if backup != json!({}) && row["legacySchedule"].is_null() {
        row["legacySchedule"] = backup;
    }
    row["taskDate"] = json!(date);
    Ok(())
}

/// Propose intervals in the caller's task order, without mutating any rows.
pub fn allocate<'a>(
    window: &Value,
    rows: &[Value],
    candidates: impl Iterator<Item = &'a Value>,
) -> Result<Value> {
    #[derive(Deserialize)]
    struct Interval {
        start: f64,
        end: f64,
    }
    #[derive(Deserialize)]
    struct Window {
        start: f64,
        end: f64,
        zone: Tz,
        #[serde(default)]
        busy: Vec<Interval>,
    }
    let Window {
        start,
        end,
        zone,
        mut busy,
    } = serde_json::from_value(window.clone())?;
    TaskDate::new(start, Some(end), true, zone)?;
    if busy.iter().any(|b| b.start >= b.end) {
        return Err("Invalid busy interval".into());
    }
    let active = |row: &Value| {
        row["trashed"] != true
            && row["completed"].is_null()
            && row["canceled"].is_null()
            && row["someday"] != true
    };
    for row in rows.iter().filter(|row| active(row)) {
        if let Some(date) = read(row)?.filter(|d| d.kind == Kind::TimeRange) {
            busy.push(Interval {
                start: date.start,
                end: date.due(),
            });
        }
    }
    busy.sort_by(|a, b| a.start.total_cmp(&b.start));
    let mut free = Vec::new();
    let mut cursor = start;
    for block in busy {
        if block.start >= end {
            break;
        }
        if cursor < block.start {
            free.push(Interval {
                start: cursor,
                end: block.start,
            });
        }
        cursor = cursor.max(block.end);
    }
    if cursor < end {
        free.push(Interval { start: cursor, end });
    }
    let mut dates = json!({});
    for row in candidates.filter(|row| active(row)) {
        if read(row)?.is_some() {
            continue;
        }
        let seconds = estimate(row).unwrap_or(30) as f64 * 60.;
        if let Some(slot) = free
            .iter_mut()
            .find(|slot| slot.end - slot.start >= seconds)
        {
            let until = slot.start + seconds;
            dates[crate::field(row, "id")?] =
                json!(TaskDate::new(slot.start, Some(until), true, zone)?);
            slot.start = until;
        }
    }
    Ok(dates)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn precision_inclusive_days_and_overnight() {
        let day = TaskDate::new(0., None, false, chrono_tz::UTC).unwrap();
        let instant = TaskDate::new(0., None, true, chrono_tz::UTC).unwrap();
        assert_ne!(day, instant);
        for date in [day, instant] {
            assert_eq!(read(&json!({"taskDate":date})).unwrap(), Some(date));
        }
        let range = TaskDate::new(0., Some(86400.), false, chrono_tz::UTC).unwrap();
        assert!(range.overlaps(86400., 172800.));
        assert!(!range.overlaps(172800., 259200.));
        let overnight = TaskDate::new(-3600., Some(3600.), true, chrono_tz::UTC).unwrap();
        assert!(overnight.overlaps(0., 86400.));
        assert!(!overnight.overlaps(3600., 86400.));
        assert_eq!(overnight.minutes(), Some(120));
        assert!(TaskDate::new(0., Some(0.), true, chrono_tz::UTC).is_err());
    }
    #[test]
    fn migration_preserves_conflicting_plan_and_estimate_only_in_their_roles() {
        let mut row =
            json!({"recurrence":{"zone":"UTC"},"date":86400,"planned":3600,"duration":120});
        let date = read(&row).unwrap().unwrap();
        assert_eq!(date.kind, Kind::Day);
        set(&mut row, Some(date)).unwrap();
        assert_eq!(row["legacySchedule"]["planned"], 3600);
        assert_eq!(estimate(&row), Some(120));
        set(&mut row, None).unwrap();
        assert!(get(&row).is_none());
        assert_eq!(estimate(&row), Some(120));
        assert_eq!(
            get(&json!({"planned":3600,"duration":45}))
                .unwrap()
                .minutes(),
            Some(45)
        );
        assert_eq!(
            get(&json!({"recurrence":{"zone":"UTC"},"planned":0,"duration":45}))
                .unwrap()
                .kind,
            Kind::Day
        );
    }
    #[test]
    fn repeat_preserves_dst_span_cursor_and_history() {
        let zone = chrono_tz::America::New_York;
        let at = |d, h| {
            resolve(
                zone,
                chrono::NaiveDate::from_ymd_opt(2026, 3, d)
                    .unwrap()
                    .and_hms_opt(h, 0, 0)
                    .unwrap(),
            )
            .unwrap()
        };
        let days = TaskDate::new(at(7, 0), Some(at(9, 0)), false, zone).unwrap();
        assert_eq!(days.moved(at(9, 0)).unwrap().due(), at(11, 0));
        let date = TaskDate::new(at(7, 10), Some(at(7, 11)), true, zone).unwrap();
        let mut row = json!({"taskDate":date,"estimate":120,"reminder":at(7,9),
            "recurrence":{"anchor":at(7,9),"cursor":at(7,9),"zone":zone,"unit":"day","index":0,"interval":1,"after":false,"reset":false,"days":127}});
        crate::recurrence::toggle(&mut row, at(7, 12), false).unwrap();
        let next = read(&row).unwrap().unwrap();
        assert_eq!((next.start, next.due()), (at(8, 9), at(8, 10)));
        assert_eq!(row["history"][0]["taskDate"], json!(date));
        assert_eq!(row["history"][0]["at"], at(7, 12));
        assert_eq!(row["reminder"], at(8, 8));
        assert_eq!(row["estimate"], 120);
    }
}
