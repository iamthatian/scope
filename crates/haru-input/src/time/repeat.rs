use super::date::{ordinal, weekday};
use chrono::{Datelike, Days, Months, NaiveDate};

#[derive(Clone, Copy)]
pub(super) struct Rule {
    pub unit: &'static str,
    pub interval: u32,
    pub mask: u32,
    pub day: Option<u32>,
}

impl Rule {
    pub fn first(self, start: NaiveDate) -> Option<NaiveDate> {
        if let Some(day) = self.day {
            let first = start.with_day(1)?;
            for i in 0..=12 {
                let date = first.checked_add_months(Months::new(i))?;
                if let Some(date) = date.with_day(day).filter(|d| *d >= start) {
                    return Some(date);
                }
            }
            return None;
        }
        if self.unit == "lastWeekday" {
            let first = start.with_day(1)?;
            for n in 1..=2 {
                let end = first.checked_add_months(Months::new(n))?;
                for d in 1..=7 {
                    let date = end.checked_sub_days(Days::new(d))?;
                    if self.accepts(date) && date >= start {
                        return Some(date);
                    }
                }
            }
            return None;
        }
        if self.mask == 0 {
            return Some(start);
        }
        (0..7)
            .filter_map(|n| start.checked_add_days(Days::new(n)))
            .find(|d| self.accepts(*d))
    }
    fn accepts(self, date: NaiveDate) -> bool {
        self.mask & (1 << date.weekday().num_days_from_monday()) != 0
    }
}

pub(super) fn repeat(w: &[&str]) -> Option<(Rule, usize)> {
    let mut r = Rule {
        unit: "week",
        interval: 1,
        mask: 0,
        day: None,
    };
    let mut i = 1;
    match *w.first()? {
        "DAILY" if w.get(1).and_then(|s| weekday(s)).is_some() => {}
        "DAILY" => r.unit = "day",
        _ if w.get(2) == Some(&"EACH_SUFFIX") => {
            r.interval = w[0].parse().ok().filter(|v| (1..=999).contains(v))?;
            r.unit = match w[1] {
                "DAY" => "day",
                "WEEK" => "week",
                "MONTH" => "month",
                "YEAR" => "year",
                _ => return None,
            };
            i = 3
        }
        _ if w.get(1) == Some(&"EACH_SUFFIX") => {
            r.mask = 1 << weekday(w[0])?;
            i = 2
        }
        "WEEKLY" => {}
        "BIWEEKLY" => r.interval = 2,
        "MONTHLY" => r.unit = "month",
        "YEARLY" => r.unit = "year",
        "EVERY"
            if w.get(1).is_some_and(|s| {
                matches!(*s, "XMAS" | "KNEW" | "KMID" | "CNEW" | "CMID" | "EID")
                    || s.starts_with("CIV:")
                    || s.starts_with("FEST:")
            }) =>
        {
            r.unit = "year"
        }
        "WORK" | "WEEKEND" => {
            r.unit = "weekdays";
            r.mask = if w[0] == "WORK" { 31 } else { 96 };
            return Some((r, 1));
        }
        "LAST" => {
            let day = weekday(w.get(1)?)?;
            i = 2;
            if w.get(i) == Some(&"OF") {
                i += 1
            }
            if w.get(i) != Some(&"MONTHLY") {
                return None;
            }
            r.unit = "lastWeekday";
            r.mask = 1 << day;
            return Some((r, i + 1));
        }
        "EVERY" | "AT"
            if w[0] == "EVERY"
                || (w.get(1).is_some_and(|n| n.parse::<u32>().is_ok())
                    && matches!(w.get(2), Some(&("WEEK" | "DAY" | "MONTH" | "YEAR")))) =>
        {
            if w.get(i) == Some(&"OTHER") {
                r.interval = 2;
                i += 1
            } else if let Some(n) = w.get(i).and_then(|s| s.parse::<u32>().ok()) {
                if !(1..=999).contains(&n) {
                    return None;
                }
                r.interval = n;
                i += 1;
            }
            match w.get(i)? {
                &"DAY" => {
                    r.unit = "day";
                    i += 1
                }
                &"WEEK" => i += 1,
                &"MONTH" => {
                    r.unit = "month";
                    i += 1
                }
                &"YEAR" => {
                    r.unit = "year";
                    i += 1
                }
                &"WORK" | &"WEEKEND" => return repeat(&w[i..]).map(|(rule, n)| (rule, i + n)),
                value if weekday(value).is_some() => {}
                _ => return None,
            }
        }
        _ => return None,
    }
    let mut j = i;
    while matches!(w.get(j), Some(&("ON" | "OF"))) {
        j += 1
    }
    if r.unit == "month" {
        if w.get(j) == Some(&"LAST") {
            r.mask = 1 << weekday(w.get(j + 1)?)?;
            r.unit = "lastWeekday";
            i = j + 2;
        } else if let Some(day) = w.get(j).and_then(|d| ordinal(d)) {
            r.day = Some(day);
            i = j + 1;
            if matches!(w.get(i), Some(&("DAY" | "号"))) {
                i += 1
            }
        }
    } else if r.unit == "week" {
        while let Some(day) = w.get(j).and_then(|v| weekday(v)) {
            r.mask |= 1 << day;
            i = j + 1;
            j = i + usize::from(w.get(i) == Some(&"JOIN"));
        }
        if r.mask.count_ones() > 1 {
            if r.interval != 1 {
                return None;
            }
            r.unit = "weekdays"
        }
    }
    Some((r, i))
}
