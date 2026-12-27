use chrono::{DateTime, Datelike, Days, Months, NaiveDate, NaiveTime, TimeZone, Utc};
use chrono_tz::Tz;
use serde_json::{json, Value};

fn weekday(s: &str) -> Option<u32> {
    [
        "monday",
        "tuesday",
        "wednesday",
        "thursday",
        "friday",
        "saturday",
        "sunday",
        "월요일",
        "화요일",
        "수요일",
        "목요일",
        "금요일",
        "토요일",
        "일요일",
    ]
    .iter()
    .position(|x| *x == s)
    .map(|i| (i % 7) as u32)
}
fn clock(s: &str) -> Option<NaiveTime> {
    let (h, pm) = s
        .strip_suffix("am")
        .map(|v| (v, false))
        .or_else(|| s.strip_suffix("pm").map(|v| (v, true)))?;
    let (h, m) = h.split_once(':').unwrap_or((h, "0"));
    let hour = h.parse::<u32>().ok()?;
    if !(1..=12).contains(&hour) {
        return None;
    }
    NaiveTime::from_hms_opt(hour % 12 + 12 * u32::from(pm), m.parse().ok()?, 0)
}
fn date(w: &[&str], today: NaiveDate) -> Option<(NaiveDate, usize)> {
    let (days, count) = match w {
        ["today" | "오늘", ..] => (0, 1),
        ["tomorrow" | "내일", ..] => (1, 1),
        ["모레", ..] => (2, 1),
        ["day", "after", "tomorrow", ..] => (2, 3),
        ["in", n, "days", ..] => (n.parse().ok()?, 3),
        [n, "후", ..] if n.ends_with('일') => (n.strip_suffix('일')?.parse().ok()?, 2),
        _ => {
            let (next, i) = match w {
                ["next", ..] => (true, 1),
                ["다음", "주", ..] => (true, 2),
                _ => (false, 0),
            };
            let day = weekday(w.get(i)?)?;
            let offset = day + 7 - today.weekday().num_days_from_monday();
            ((if next { offset } else { offset % 7 }) as u64, i + 1)
        }
    };
    Some((today.checked_add_days(Days::new(days))?, count))
}
fn last(day: u32, today: NaiveDate) -> Option<NaiveDate> {
    let first = today.with_day(1)?;
    for n in 1..=2 {
        let end = first.checked_add_months(Months::new(n))?.pred_opt()?;
        let result = end.checked_sub_days(Days::new(
            ((end.weekday().num_days_from_monday() + 7 - day) % 7).into(),
        ))?;
        if result >= today {
            return Some(result);
        }
    }
    None
}
type Edit = (usize, usize, &'static str);
pub fn parse(
    s: &str,
    words: &[(usize, usize)],
    now: DateTime<Utc>,
    zone: &str,
    search: bool,
    fields: &mut Value,
    edits: &mut Vec<Edit>,
) -> Result<(), Box<dyn std::error::Error>> {
    let tz: Tz = zone.parse()?;
    let today = now.with_timezone(&tz).date_naive();
    let stamp = |d: NaiveDate, t: NaiveTime| {
        tz.from_local_datetime(&d.and_time(t))
            .earliest()
            .map(|v| v.timestamp() - 978307200)
            .ok_or("Nonexistent local time")
    };
    let tokens: Vec<_> = words.iter().map(|&(a, b)| s[a..b].to_lowercase()).collect();
    let vals: Vec<_> = tokens.iter().map(String::as_str).collect();
    let mut planned = None;
    let mut rule = None;
    let mut time = None;
    let mut reminder = None;
    let mut i = 0;
    while i < words.len() {
        let end = (i + 9).min(words.len());
        let contiguous = words[i..end]
            .windows(2)
            .take_while(|pair| {
                s[pair[0].1..pair[1].0]
                    .chars()
                    .all(|c| matches!(c, ' ' | '\t'))
            })
            .count()
            + 1;
        let w = &vals[i..i + contiguous];
        let edit = |count: usize, k| (words[i].0, words[i + count - 1].1, k);
        let by = w[0] == "by";
        if let Some((d, n)) = date(&w[usize::from(by)..], today) {
            let korean = w.get(n) == Some(&"까지");
            let count = n + usize::from(by || korean);
            if search {
                fields["start"] = json!(stamp(d, NaiveTime::MIN)?);
                fields["end"] = json!(stamp(d.succ_opt().ok_or("Date overflow")?, NaiveTime::MIN)?);
                edits.push(edit(count, "start"))
            } else if by || korean {
                fields["date"] = json!(stamp(d, NaiveTime::MIN)?);
                edits.push(edit(count, "date"))
            } else {
                planned = Some(d);
                edits.push(edit(count, "planned"))
            }
            i += count;
            continue;
        }
        if search {
            if let ["with", "files", ..] = w {
                fields["filesOnly"] = json!(true);
                edits.push(edit(2, "filesOnly"));
                i += 2;
                continue;
            }
            i += 1;
            continue;
        }
        let repeat = match w {
            ["every", unit @ ("day" | "week" | "month" | "year"), ..] => {
                Some((planned.unwrap_or(today), 2, *unit, 1))
            }
            ["every", count, unit @ ("days" | "weeks" | "months" | "years"), ..] => count
                .parse::<u32>()
                .ok()
                .filter(|n| (1..=999).contains(n))
                .map(|n| (planned.unwrap_or(today), 3, unit.trim_end_matches('s'), n)),
            ["매일", ..] => Some((planned.unwrap_or(today), 1, "day", 1)),
            ["매년", ..] => Some((planned.unwrap_or(today), 1, "year", 1)),
            ["매달", ..] => Some((planned.unwrap_or(today), 1, "month", 1)),
            ["every", "weekday", ..] | ["평일마다", ..] => {
                let d = planned.unwrap_or(today);
                let next = (0..3)
                    .filter_map(|n| d.checked_add_days(Days::new(n)))
                    .find(|day| day.weekday().num_days_from_monday() < 5);
                next.map(|day| (day, if w[0] == "every" { 2 } else { 1 }, "weekdays", 1))
            }
            ["every", "other", "week", ..] => Some((today, 3, "week", 2)),
            ["격주", ..] => Some((today, 1, "week", 2)),
            ["every" | "매주", day, ..] if weekday(day).is_some() => {
                date(&w[1..], today).map(|(d, _)| (d, 2, "week", 1))
            }
            ["last", day, "of", "every", "month", ..] | ["매월", "마지막", day, ..] => {
                weekday(day)
                    .and_then(|day| last(day, today))
                    .map(|d| (d, if w[0] == "last" { 5 } else { 3 }, "lastWeekday", 1))
            }
            ["매주", ..] => Some((planned.unwrap_or(today), 1, "week", 1)),
            ["매월", ..] => Some((planned.unwrap_or(today), 1, "month", 1)),
            _ => None,
        };
        if let Some((d, n, unit, interval)) = repeat {
            planned = Some(d);
            rule = Some((unit, interval));
            edits.push(edit(n, "recurrence"));
            i += n;
            continue;
        }
        let at = match w {
            ["at", h, ..] => clock(h).or_else(|| NaiveTime::parse_from_str(h, "%H:%M").ok()).map(|t| (t, 2)),
            ["오전" | "오후", h, ..] => {
                let (hour, rest) = h.split_once('시').unwrap_or(("", ""));
                let suffix = if w[0] == "오전" { "am" } else { "pm" };
                let separate = rest.is_empty()
                    && w.get(2).is_some_and(|v| v.ends_with('분'))
                    && !matches!(w.get(3), Some(&("동안" | "전" | "후" | "전에" | "뒤")));
                let minutes = if separate { w[2] } else { rest };
                let min = if minutes.is_empty() {
                    "0"
                } else {
                    minutes.strip_suffix('분').unwrap_or("")
                };
                clock(&format!("{hour}:{min}{suffix}")).map(|t| (t, 2 + usize::from(separate)))
            }
            _ => None,
        };
        if let Some((t, n)) = at {
            time = Some((t, edit(n, "time")));
            i += n;
            continue;
        }
        // Leave unresolved relative times and clock fragments intact.
        if i > 0
            && (matches!(vals[i - 1], "in" | "after" | "before" | "within" | "every")
                || vals[i - 1]
                    .strip_suffix('시')
                    .is_some_and(|h| h.parse::<u8>().is_ok())
                    && w[0].ends_with('분')
                    && !matches!(w.get(1), Some(&("전" | "전에" | "동안"))))
        {
            i += 1;
            continue;
        }
        if let Some((m, n, alarm)) = crate::duration::parse(w) {
            let m = i64::from(m);
            if alarm {
                reminder = Some((m, edit(n, "reminder")))
            } else {
                fields["duration"] = json!(m);
                edits.push(edit(n, "duration"))
            }
            i += n;
            continue;
        }
        i += 1
    }
    if let Some(day) = planned {
        let t = if let Some((t, e)) = time {
            edits.push(e);
            t
        } else {
            NaiveTime::MIN
        };
        let at = stamp(day, t)?;
        fields["planned"] = json!(at);
        if let Some((unit, interval)) = rule {
            let mask = if unit == "weekdays" {
                31
            } else {
                1 << day.weekday().num_days_from_monday()
            };
            fields["recurrence"] = json!({"unit":unit,"interval":interval,"zone":zone,"anchor":at,"cursor":at,"after":false,"reset":true,"index":0,"days":mask})
        }
    }
    if let Some((m, e)) = reminder {
        if let Some(at) = fields["planned"]
            .as_i64()
            .or_else(|| fields["date"].as_i64())
        {
            fields["reminder"] = json!(at - m * 60);
            edits.push(e)
        }
    }
    Ok(())
}
