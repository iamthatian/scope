use chrono::NaiveTime;

fn period(s: &str) -> Option<bool> {
    match s {
        "AM" | "MORNING" => Some(false),
        "PM" | "EVENING" => Some(true),
        _ => None,
    }
}
fn explicit_minutes(s: &str) -> Option<u32> {
    for suffix in ["분", "分", "นาที", "phút"] {
        if let Some(n) = s.strip_suffix(suffix) {
            return n.parse().ok();
        }
    }
    None
}

pub(super) fn clock(w: &[&str]) -> Option<(NaiveTime, usize)> {
    let mut i = usize::from(matches!(w.first(), Some(&("AT" | "ON"))));
    let first = *w.get(i)?;
    let fixed = match first {
        "NOON" => Some(12),
        "MIDNIGHT" => Some(0),
        _ => None,
    };
    if let Some(h) = fixed {
        return Some((NaiveTime::from_hms_opt(h, 0, 0)?, i + 1));
    }
    let mut pm = period(first);
    if pm.is_some() {
        i += 1
    }
    if w.get(i) == Some(&"AT") {
        i += 1
    }
    let mut token = *w.get(i)?;
    if let Some(hour) = token.strip_suffix("am") {
        pm = Some(false);
        token = hour;
    } else if let Some(hour) = token.strip_suffix("pm") {
        pm = Some(true);
        token = hour;
    }
    let split = token
        .split_once(':')
        .or_else(|| token.split_once('h').filter(|(_, m)| m.len() == 2))
        .or_else(|| token.split_once('.').filter(|(_, m)| m.len() == 2 && i > 0));
    let (h, m) = split.unwrap_or((token, "00"));
    if h.len() > 2 || m.len() != 2 || !h.bytes().chain(m.bytes()).all(|c| c.is_ascii_digit()) {
        return None;
    }
    let mut hour = h.parse::<u32>().ok()?;
    let mut minute = m.parse::<u32>().ok()?;
    let mut definite = i > 0 || pm.is_some() || split.is_some();
    i += 1;
    if w.get(i) == Some(&"CLOCK") {
        i += 1;
        definite = true;
        if split.is_none() {
            if w.get(i) == Some(&"HALF") {
                minute = 30;
                i += 1
            } else if !matches!(
                w.get(i + 1),
                Some(&("동안" | "BEFORE" | "LATER" | "REMIND"))
            ) || (matches!(w.get(i + 1), Some(&("BEFORE" | "REMIND")))
                && w.get(i + 2)
                    .is_some_and(|s| s.starts_with(|c: char| c.is_ascii_digit())))
            {
                if let Some(n) = w.get(i).and_then(|s| explicit_minutes(s)) {
                    minute = n;
                    i += 1;
                } else if let Some(n) = w
                    .get(i)
                    .filter(|n| n.len() <= 2)
                    .and_then(|n| n.parse::<u32>().ok())
                {
                    minute = n;
                    i += 1;
                }
            }
        }
    }
    if let Some(p) = w.get(i).and_then(|s| period(s)) {
        if pm.is_some() && pm != Some(p) {
            return None;
        }
        pm = Some(p);
        i += 1;
    }
    if let Some(after) = pm {
        if !(1..=12).contains(&hour) {
            return None;
        }
        hour = hour % 12 + if after { 12 } else { 0 };
    } else if !definite {
        return None;
    }
    if w.get(i) == Some(&"AT") && !w.get(i + 1).is_some_and(|t| t.contains(':')) {
        i += 1
    }
    Some((NaiveTime::from_hms_opt(hour, minute, 0)?, i))
}

pub(super) fn default_time(word: &str) -> Option<NaiveTime> {
    NaiveTime::from_hms_opt(
        match word {
            "AM" | "MORNING" => 9,
            "PM" => 15,
            "EVENING" => 18,
            _ => return None,
        },
        0,
        0,
    )
}
