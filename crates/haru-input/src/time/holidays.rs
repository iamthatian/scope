use chrono::{Datelike, Days, Months, NaiveDate};
use haru_calendar::{convert, status, NAMES};
fn region(locale: Option<&str>) -> Option<String> {
    let mut parts = locale?.split('@').next()?.split(['-', '_']);
    parts.next()?;
    parts
        .take_while(|s| s.len() > 1)
        .find(|s| s.len() == 2)
        .map(str::to_ascii_uppercase)
}

pub(super) fn resolve(
    w: &[&str],
    today: NaiveDate,
    locale: Option<&str>,
) -> Option<(NaiveDate, usize)> {
    let explicit = w
        .first()?
        .strip_suffix(':')
        .filter(|s| s.len() == 2)
        .map(str::to_ascii_uppercase);
    let start = usize::from(explicit.is_some());
    let w = &w[start..];
    let first = *w.first()?;
    let country = || explicit.clone().or_else(|| region(locale));
    if let Some(name) = first.strip_prefix("FEST:") {
        let names = NAMES.get(name)?;
        let dates = names.get(country()?.as_str())?;
        let year = w
            .get(1)
            .filter(|y| y.len() == 4)
            .and_then(|y| y.parse::<i32>().ok());
        let from = if let Some(y) = year {
            NaiveDate::from_ymd_opt(y, 1, 1)?
        } else {
            today
        };
        let i = dates.partition_point(|d| *d < from.to_epoch_days());
        let day = NaiveDate::from_epoch_days(*dates.get(i)?)?;
        if year.is_some_and(|y| y != day.year()) {
            return None;
        }
        return Some((day, start + 1 + usize::from(year.is_some())));
    }
    match first {
        "XMAS" | "KNEW" | "KMID" | "CNEW" | "CMID" | "EID" => {
            let fixed = w
                .get(1)
                .filter(|s| s.len() == 4)
                .and_then(|s| s.parse::<i32>().ok());
            let year = fixed.unwrap_or(today.year());
            let d = (year..=year + 1)
                .filter(|y| fixed.is_none() || *y == year)
                .find_map(|y| {
                    let date = match first {
                        "XMAS" => NaiveDate::from_ymd_opt(y, 12, 25),
                        "KNEW" => convert("dangi", y as u32, 1, 1),
                        "KMID" => convert("dangi", y as u32, 8, 15),
                        "CNEW" => convert("chinese", y as u32, 1, 1),
                        "CMID" => convert("chinese", y as u32, 8, 15),
                        _ => (1317..=1525)
                            .filter_map(|h| convert("hijri", h, 10, 1))
                            .find(|d| d.year() == y && (fixed.is_some() || *d >= today)),
                    }?;
                    (fixed.is_some() || date >= today).then_some(date)
                })?;
            Some((d, start + 1 + usize::from(fixed.is_some())))
        }
        "EOM" | "LBIZ" => {
            let mut d = today
                .with_day(1)?
                .checked_add_months(Months::new(1))?
                .pred_opt()?;
            if first == "LBIZ" {
                let c = country()?;
                while !status(&c, d)?.1 {
                    d = d.pred_opt()?;
                }
            }
            Some((d, start + 1))
        }
        _ => {
            let (mut count, n) = match w {
                ["BIZ" | "HOL", ..] => (1, 1),
                ["IN", n, "BD" | "WORK", ..] => (n.parse::<u32>().ok()?, 3),
                [n, "BD" | "WORK", "LATER", ..] => (n.parse::<u32>().ok()?, 3),
                _ => return None,
            };
            if !(1..=365).contains(&count) {
                return None;
            }
            let c = country()?;
            for i in 1..=800 {
                let date = today.checked_add_days(Days::new(i))?;
                let (holiday, work) = status(&c, date)?;
                if if first == "HOL" { holiday } else { work } {
                    count -= 1;
                    if count == 0 {
                        return Some((date, n + start));
                    }
                }
            }
            None
        }
    }
}

pub(super) fn annual_key(w: &[&str], locale: Option<&str>, date: NaiveDate) -> Option<String> {
    let explicit = w.first()?.strip_suffix(':').filter(|c| c.len() == 2);
    let key = match *w.get(usize::from(explicit.is_some()))? {
        "KNEW" | "KMID" => "dangi".to_string(),
        "CNEW" | "CMID" => "chinese".to_string(),
        "EID" => "hijri".to_string(),
        s if s.starts_with("CIV:") => s.split(':').nth(1)?.to_owned(),
        s if s.starts_with("FEST:") => format!(
            "{}:{}",
            explicit
                .map(str::to_ascii_uppercase)
                .or_else(|| region(locale))?,
            &s[5..]
        ),
        _ => return None,
    };
    haru_calendar::valid_anchor(&key, date).then_some(key)
}
