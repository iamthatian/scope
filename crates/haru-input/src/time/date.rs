use chrono::{Datelike, Days, Months, NaiveDate};

pub(super) fn weekday(s: &str) -> Option<u32> {
    s.strip_prefix('W')?.parse().ok().filter(|n: &u32| *n < 7)
}
fn month(s: &str) -> Option<u32> {
    s.strip_prefix('M')?
        .parse()
        .ok()
        .filter(|n| (1..=12).contains(n))
}
pub(super) fn ordinal(s: &str) -> Option<u32> {
    let s = ["st", "nd", "rd", "th", "º", "°", "."]
        .iter()
        .find_map(|suffix| s.strip_suffix(suffix))
        .unwrap_or(s);
    s.parse().ok().filter(|n| (1..=31).contains(n))
}

fn calendar(today: NaiveDate, year: Option<i32>, month: u32, day: u32) -> Option<NaiveDate> {
    if let Some(y) = year {
        return NaiveDate::from_ymd_opt(y, month, day);
    }
    // Allow the next leap day, including across non-leap century years.
    (today.year()..=today.year() + 8)
        .filter_map(|y| NaiveDate::from_ymd_opt(y, month, day))
        .find(|d| *d >= today)
}

fn numeric(text: &str, today: NaiveDate, locale: Option<&str>) -> Option<NaiveDate> {
    let separator = text.chars().find(|c| matches!(c, '/' | '-' | '.'))?;
    let mut parts = text.split(separator);
    let first = parts.next()?;
    let second = parts.next()?;
    let third = parts.next();
    if parts.next().is_some() {
        return None;
    }
    if first.len() == 4 {
        return calendar(
            today,
            Some(first.parse().ok()?),
            second.parse().ok()?,
            third?.parse().ok()?,
        );
    }
    if third.is_none() && separator != '/' {
        return None;
    }
    let year = match third {
        Some(y) if y.len() == 4 => Some(y.parse().ok()?),
        Some(_) => return None,
        None => None,
    };
    let a = ordinal(first)?;
    let b = ordinal(second)?;
    let us = if a > 12 || a == b {
        false
    } else if b > 12 {
        true
    } else {
        let locale = locale?.split('@').next()?.replace('_', "-");
        let region = locale.split('-').skip(1).find(|s| s.len() == 2)?;
        matches!(
            region.to_ascii_uppercase().as_str(),
            "US" | "PH" | "BZ" | "FM" | "PW"
        )
    };
    if us {
        calendar(today, year, a, b)
    } else {
        calendar(today, year, b, a)
    }
}

fn named(w: &[&str], today: NaiveDate) -> Option<(NaiveDate, usize)> {
    let (m, d, mut n) = match w {
        [a, b, ..] if month(a).is_some() => (month(a)?, ordinal(b)?, 2),
        [a, "OF", b, ..] => (month(b)?, ordinal(a)?, 3),
        [a, b, ..] if month(b).is_some() => (month(b)?, ordinal(a)?, 2),
        [a, "YEAR", b, "月" | "월", c, "DAY" | "号" | "號", ..] if a.len() == 4 => {
            return Some((
                calendar(today, Some(a.parse().ok()?), b.parse().ok()?, ordinal(c)?)?,
                6,
            ))
        }
        [b, "月" | "월", c, "DAY" | "号" | "號", ..] => (b.parse().ok()?, ordinal(c)?, 4),
        [a, "MONTH", b, ..] => (b.parse().ok()?, ordinal(a)?, 3),
        _ => return None,
    };
    let idx = n + usize::from(matches!(w.get(n), Some(&("OF" | "YEAR"))));
    let year = if let Some(y) = w
        .get(idx)
        .filter(|y| y.len() == 4 && y.bytes().all(|v| v.is_ascii_digit()))
    {
        n = idx + 1;
        Some(y.parse().ok()?)
    } else {
        None
    };
    Some((calendar(today, year, m, d)?, n))
}

pub(super) fn date(
    w: &[&str],
    today: NaiveDate,
    locale: Option<&str>,
) -> Option<(NaiveDate, usize)> {
    let first = *w.first()?;
    if let Some((_, iso)) = first.strip_prefix("CIV:").and_then(|s| s.split_once(':')) {
        return Some((iso.parse().ok()?, 1));
    }
    if let Some(pair) = super::holidays::resolve(w, today, locale) {
        return Some(pair);
    }
    if let Some(day) = first.strip_prefix('D').and_then(|n| n.parse::<i32>().ok()) {
        return Some((
            today.checked_add_signed(chrono::Duration::days(day.into()))?,
            1,
        ));
    }
    if let Some(d) = numeric(first, today, locale) {
        return Some((d, 1));
    }
    if let Some(pair) = named(w, today) {
        return Some(pair);
    }
    let monday =
        today.checked_sub_days(Days::new(today.weekday().num_days_from_monday().into()))?;
    let next = match first {
        "NEXT" | "NEXTW" if w.get(1).and_then(|d| weekday(d)).is_some() => {
            Some((weekday(w[1])?, 2))
        }
        "NEXTW" => return Some((monday.checked_add_days(Days::new(7))?, 1)),
        "NEXT" if w.get(1) == Some(&"WEEK") => {
            return Some((monday.checked_add_days(Days::new(7))?, 2))
        }
        "NEXTM" => return Some((today.with_day(1)?.checked_add_months(Months::new(1))?, 1)),
        _ => None,
    };
    if let Some((day, n)) = next {
        return Some((monday.checked_add_days(Days::new(7 + day as u64))?, n));
    }
    if let Some(day) = weekday(first) {
        let delta = if matches!(w.get(1), Some(&("NEXT" | "NEXTW"))) {
            return Some((monday.checked_add_days(Days::new(7 + day as u64))?, 2));
        } else {
            (7 + day - today.weekday().num_days_from_monday()) % 7
        };
        return Some((today.checked_add_days(Days::new(delta.into()))?, 1));
    }
    let prefix = usize::from(matches!(first, "IN" | "JOIN" | "LATER"));
    let count = w.get(prefix)?.parse::<u32>().ok().filter(|v| *v <= 9999)?;
    let unit = *w.get(prefix + 1)?;
    let suffix = usize::from(w.get(prefix + 2) == Some(&"LATER"));
    if prefix + suffix == 0 {
        return None;
    }
    let shifted = match unit {
        "DAY" => today.checked_add_days(Days::new(count.into())),
        "WEEK" => today.checked_add_days(Days::new(7 * count as u64)),
        "MONTH" => today.checked_add_months(Months::new(count)),
        "YEAR" => today.checked_add_months(Months::new(12 * count)),
        _ => None,
    }?;
    Some((shifted, prefix + 2 + suffix))
}
