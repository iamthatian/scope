//! Interpret localized tokens in the caller's wall clock. Calendar changes use
//! calendar arithmetic; minute offsets are elapsed time, including across DST.
mod clock;
mod date;
mod eras;
mod holidays;
mod lexer;
mod repeat;
use chrono::{DateTime, Datelike, NaiveDate, NaiveTime, TimeZone, Utc};
use chrono_tz::Tz;
use clock::{clock, default_time};
use date::date;
use lexer::Token;
use repeat::{repeat, Rule};
use serde_json::{json, Value};

type Edit = (usize, usize, &'static str);
const APPLE_EPOCH: i64 = 978307200;

#[derive(Default)]
struct When {
    day: Option<NaiveDate>,
    time: Option<NaiveTime>,
}
impl When {
    fn resolve(&self, today: NaiveDate, now: NaiveTime) -> Option<(NaiveDate, NaiveTime)> {
        if let Some(day) = self.day {
            return Some((day, self.time.unwrap_or_default()));
        }
        let time = self.time?;
        Some((
            if time <= now {
                today.succ_opt()?
            } else {
                today
            },
            time,
        ))
    }
}

#[derive(Default)]
struct Plan {
    planned: When,
    calendar: Option<String>,
    deadline: When,
    alarm: When,
    request: Option<Edit>,
    offset: Option<(i64, Edit)>,
    relative: Option<DateTime<Utc>>,
    alarm_instant: Option<DateTime<Utc>>,
    rule: Option<(Rule, Edit)>,
    limit: Option<u32>,
    until: Option<NaiveDate>,
    duration: Option<u32>,
    edits: Vec<Edit>,
}

fn quantity(w: &[&str]) -> Option<(i64, usize)> {
    if let [n, "DAY", ..] = w {
        let days = n.parse::<i64>().ok().filter(|v| (1..=365).contains(v))?;
        return Some((days * 1440, 2));
    }
    crate::duration::amount(w).map(|(m, n)| (m.into(), n))
}

fn offset(w: &[&str]) -> Option<(i64, usize)> {
    let mut i = usize::from(w.first() == Some(&"REMIND"));
    let before =
        matches!(w.get(i), Some(&("BEFORE" | "LEAD"))) || (i == 1 && w.get(i) == Some(&"BY"));
    i += usize::from(before);
    let (m, n) = quantity(&w[i..])?;
    i += n;
    let suffix = matches!(w.get(i), Some(&("BEFORE" | "LEAD")));
    i += usize::from(suffix);
    if !(before || suffix) {
        return None;
    }
    if w.get(i) == Some(&"REMIND") {
        i += 1
    }
    Some((m, i))
}

fn relative(w: &[&str]) -> Option<(i64, usize, bool)> {
    let remind = w.first() == Some(&"REMIND");
    let start = usize::from(remind);
    if let Some("IN15" | "IN30") = w.get(start).copied() {
        let suffix = w.get(start + 1) == Some(&"REMIND");
        return Some((
            if w[start] == "IN15" { 15 } else { 30 },
            start + 1 + usize::from(suffix),
            remind || suffix,
        ));
    }
    let prefix = usize::from(matches!(w.get(start), Some(&("IN" | "LATER"))));
    let (m, n) = if w.get(start + prefix) == Some(&"ساعتين") {
        (120, 1)
    } else {
        crate::duration::amount(&w[start + prefix..])?
    };
    let mut count = start + prefix + n;
    if w.get(count) == Some(&"LATER") {
        count += 1
    } else if prefix == 0 {
        return None;
    }
    let suffix = w.get(count) == Some(&"REMIND");
    Some((m.into(), count + usize::from(suffix), remind || suffix))
}

fn absolute_alarm(w: &[&str], today: NaiveDate, locale: Option<&str>) -> Option<(When, usize)> {
    let prefix = w.first() == Some(&"REMIND");
    let mut n = usize::from(prefix);
    let mut alarm = When::default();
    if let Some((d, k)) = date(&w[n..], today, locale) {
        alarm.day = Some(d);
        n += k
    }
    if let Some((t, k)) = clock(&w[n..]) {
        alarm.time = Some(t);
        n += k
    }
    if alarm.time.is_none() && alarm.day.is_none() {
        return None;
    }
    if w.get(n..) == Some(&["POST", "REMIND"][..]) {
        n += 1
    }
    if w.get(n) == Some(&"REMIND") && w.len() == n + 1 {
        n += 1
    } else if !prefix {
        return None;
    }
    Some((alarm, n))
}

impl Plan {
    fn scan(
        &mut self,
        tokens: &[Token],
        now: DateTime<Utc>,
        today: NaiveDate,
        locale: Option<&str>,
        search: bool,
    ) {
        let values: Vec<_> = tokens.iter().map(|v| v.text.as_str()).collect();
        let mut due = false;
        let mut i = 0;
        while i < values.len() {
            let w = &values[i..];
            let edit = |n: usize, k| tokens[i].edit(&tokens[i + n - 1], k);
            if !search {
                if w[0] == "ASK" {
                    self.request = Some(edit(1, "reminder"));
                    i += 1;
                    continue;
                }
                // A day offset tied to an explicit event schedules a date. Without
                // an event the same words can express a notification lead time.
                if let [amount, "DAY", "BEFORE" | "IN", rest @ ..] = w {
                    if let (Some(count), Some((event, n))) = (
                        amount.parse::<i64>().ok().filter(|v| (1..=365).contains(v)),
                        date(rest, today, locale),
                    ) {
                        let delta = if w[2] == "BEFORE" { -count } else { count };
                        self.planned.day = event.checked_add_signed(chrono::Duration::days(delta));
                        self.edits.push(edit(n + 3, "planned"));
                        i += n + 3;
                        continue;
                    }
                }
                if let Some((m, n)) = offset(w) {
                    self.offset = Some((m, edit(n, "reminder")));
                    i += n;
                    continue;
                }
                if let Some((m, n, alarm)) = relative(w) {
                    let instant = now.checked_add_signed(chrono::Duration::minutes(m));
                    if alarm {
                        self.alarm_instant = instant
                    } else {
                        self.relative = instant
                    }
                    self.edits
                        .push(edit(n, if alarm { "reminder" } else { "planned" }));
                    i += n;
                    continue;
                }
                if let Some((alarm, n)) = absolute_alarm(w, today, locale) {
                    self.alarm = alarm;
                    self.edits.push(edit(n, "reminder"));
                    i += n;
                    continue;
                }
                if let Some((rule, n)) = repeat(w) {
                    // Only remove the rule we actually store. In “Weekly review
                    // every Friday”, the earlier “Weekly” belongs to the title.
                    self.rule = Some((rule, edit(n, "recurrence")));
                    i += n;
                    due = false;
                    continue;
                }
                if self.rule.is_some() {
                    let first = usize::from(w[0] == "COUNT");
                    if w.get(first + 1) == Some(&"TIMES") {
                        if let Some(limit) = w[first]
                            .parse::<u32>()
                            .ok()
                            .filter(|n| (1..100000).contains(n))
                        {
                            self.limit = Some(limit);
                            self.edits.push(edit(first + 2, "limit"));
                            i += first + 2;
                            continue;
                        }
                    }
                    if matches!(w[0], "UNTIL" | "BY") {
                        if let Some((d, n)) = date(&w[1..], today, locale) {
                            self.until = d.succ_opt();
                            self.edits.push(edit(n + 1, "until"));
                            i += n + 1;
                            continue;
                        }
                    }
                }
            }
            let prefix = usize::from(matches!(w[0], "BY" | "ON" | "UNTIL" | "DUE"));
            if let Some((d, n)) = date(&w[prefix..], today, locale) {
                let mut count = prefix + n;
                let suffix = w.get(count) == Some(&"DUE");
                count += usize::from(suffix);
                if suffix && self.rule.is_some() && !search {
                    self.until = d.succ_opt();
                    self.edits.push(edit(count, "until"));
                    i += count;
                    continue;
                }
                due = matches!(w[0], "BY" | "UNTIL" | "DUE") || suffix;
                if search {
                    self.planned.day = Some(d)
                } else if due {
                    self.deadline.day = Some(d)
                } else {
                    self.calendar = holidays::annual_key(&w[prefix..], locale, d);
                    self.planned.day = Some(d)
                }
                self.edits.push(edit(
                    count,
                    if search {
                        "start"
                    } else if due {
                        "date"
                    } else {
                        "planned"
                    },
                ));
                i += count;
                continue;
            }
            if search {
                if w.starts_with(&["with", "files"]) {
                    self.edits.push(edit(2, "filesOnly"));
                    i += 2
                } else {
                    i += 1
                }
                continue;
            }
            let by = usize::from(w[0] == "BY");
            if let Some((t, n)) = clock(&w[by..]) {
                let mut count = n + by;
                let suffix = w.get(count) == Some(&"DUE");
                count += usize::from(suffix);
                if suffix && !due && self.planned.day.is_some() && self.rule.is_none() {
                    self.deadline.day = self.planned.day.take();
                    if let Some(last) = self.edits.last_mut().filter(|e| e.2 == "planned") {
                        last.2 = "date"
                    }
                }
                if by > 0 || suffix {
                    due = true
                }
                if due {
                    self.deadline.time = Some(t)
                } else {
                    self.planned.time = Some(t)
                }
                self.edits.push(edit(count, "time"));
                i += count;
                continue;
            }
            if let Some(t) = default_time(w[0]) {
                let when = if due {
                    &mut self.deadline
                } else {
                    &mut self.planned
                };
                if when.day.is_some() || self.rule.is_some() {
                    when.time = Some(t);
                    self.edits.push(edit(1, "time"));
                    i += 1;
                    continue;
                }
            }
            let skip = usize::from(w[0] == "COUNT");
            if let Some((m, n)) = crate::duration::amount(&w[skip..]) {
                let count = skip + n + usize::from(w.get(skip + n) == Some(&"동안"));
                if !matches!(w.get(count), Some(&("ago" | "BEFORE" | "LATER"))) {
                    self.duration = Some(m);
                    self.edits.push(edit(count, "duration"));
                    i += count;
                    continue;
                }
            }
            i += 1
        }
    }
}

pub fn parse(
    s: &str,
    words: &[(usize, usize)],
    now: DateTime<Utc>,
    zone: &str,
    locale: Option<&str>,
    search: bool,
    fields: &mut Value,
    edits: &mut Vec<Edit>,
) -> Result<(), Box<dyn std::error::Error>> {
    let tz: Tz = zone.parse()?;
    let local = now.with_timezone(&tz);
    let today = local.date_naive();
    let stamp = |d: NaiveDate, t: NaiveTime| {
        tz.from_local_datetime(&d.and_time(t))
            .earliest()
            .map(|dt| dt.timestamp() - APPLE_EPOCH)
            .ok_or("Nonexistent local time")
    };
    let mut plan = Plan::default();
    // No phrase may bridge a dismissed token, code span or newline.
    for run in words.chunk_by(|a, b| {
        s[a.1..b.0]
            .chars()
            .all(|c| matches!(c, ' ' | '\t' | '\u{a0}' | '\u{202f}'))
    }) {
        let tokens = eras::collapse(lexer::tokens(s, run), today);
        plan.scan(&tokens, now, today, locale, search)
    }
    if search {
        if let Some(d) = plan.planned.day {
            fields["start"] = json!(stamp(d, NaiveTime::MIN)?);
            fields["end"] = json!(stamp(d.succ_opt().ok_or("Date overflow")?, NaiveTime::MIN)?)
        }
        if plan.edits.iter().any(|e| e.2 == "filesOnly") {
            fields["filesOnly"] = json!(true)
        }
    } else {
        if let Some(m) = plan.duration {
            fields["duration"] = json!(m)
        }
        if let Some((rule, edit)) = plan.rule {
            plan.edits.push(edit);
            let mut start = plan.planned.day.unwrap_or(today);
            if plan.planned.day.is_none() && plan.planned.time.is_some_and(|t| t <= local.time()) {
                start = start.succ_opt().ok_or("Date overflow")?;
            }
            let first = rule.first(start).ok_or("Invalid recurrence anchor")?;
            plan.planned.day = Some(first);
            let at = stamp(first, plan.planned.time.unwrap_or_default())?;
            let days = if rule.mask == 0 {
                1 << first.weekday().num_days_from_monday()
            } else {
                rule.mask
            };
            let mut value = json!({"unit":rule.unit,"interval":rule.interval,"zone":zone,"anchor":at,"cursor":at,"after":false,"reset":true,"index":0,"days":days});
            if rule.unit == "year" {
                if let Some(key) = plan.calendar {
                    value["calendar"] = json!(key);
                }
            }
            if let Some(limit) = plan.limit {
                value["limit"] = json!(limit)
            }
            if let Some(until) = plan.until {
                if until <= first {
                    return Err("Recurrence ends before its first occurrence".into());
                }
                value["until"] = json!(stamp(until, NaiveTime::MIN)?)
            }
            fields["recurrence"] = value
        }
        if let Some((day, time)) = plan.planned.resolve(today, local.time()) {
            fields["planned"] = json!(stamp(day, time)?);
        } else if let Some(at) = plan.relative {
            fields["planned"] = json!(at.timestamp() - APPLE_EPOCH)
        }
        if let Some((day, time)) = plan.deadline.resolve(today, local.time()) {
            fields["date"] = json!(stamp(day, time)?)
        }
        if let Some((minutes, edit)) = plan.offset {
            if let Some(at) = fields["planned"]
                .as_i64()
                .or_else(|| fields["date"].as_i64())
            {
                fields["reminder"] = json!(at - minutes * 60);
                plan.edits.push(edit)
            }
        } else if let Some(at) = plan.alarm_instant {
            fields["reminder"] = json!(at.timestamp() - APPLE_EPOCH)
        } else {
            if plan.alarm.time.is_some() && plan.alarm.day.is_none() {
                plan.alarm.day = plan.planned.day.or(plan.deadline.day)
            }
            if let Some((day, time)) = plan.alarm.resolve(today, local.time()) {
                fields["reminder"] = json!(stamp(day, time)?)
            }
        }
    }
    if let Some(request) = plan.request {
        if let Some(at) = fields["planned"]
            .as_i64()
            .or_else(|| fields["date"].as_i64())
        {
            if fields["reminder"].is_null() {
                fields["reminder"] = json!(at);
            }
            plan.edits.push(request);
        }
    }
    // Several semantic components may share one compact written word. Dismiss
    // them as a unit; never emit overlapping UTF-16 ranges to TextKit.
    plan.edits.sort_unstable();
    let base = edits.len();
    for e in plan.edits {
        if edits.len() > base && edits.last().unwrap().1 > e.0 {
            let prior = edits.last_mut().unwrap();
            prior.1 = prior.1.max(e.1)
        } else {
            edits.push(e)
        }
    }
    Ok(())
}
