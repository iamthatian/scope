//! Offline civil calendars shared by capture and task recurrence.
mod local;
use chrono::{Datelike, Days, NaiveDate};
pub use local::{region, wall_time, Gap, LocalError, APPLE_EPOCH};
fn table(kind: &str) -> Option<&'static [u8]> {
    Some(match kind {
        "dangi" => include_bytes!("data/dangi.bin"),
        "chinese" => include_bytes!("data/chinese.bin"),
        "hijri" => include_bytes!("data/islamic-umalqura.bin"),
        "civil" => include_bytes!("data/islamic-civil.bin"),
        "persian" => include_bytes!("data/persian.bin"),
        "hebrew" => include_bytes!("data/hebrew.bin"),
        "indian" => include_bytes!("data/indian.bin"),
        _ => return None,
    })
}
pub fn convert(kind: &str, y: u32, m: u32, d: u32) -> Option<NaiveDate> {
    if !(1..=9999).contains(&y) || !(1..=13).contains(&(m & 127)) || m > 141 {
        return None;
    }
    let Some(bytes) = table(kind) else {
        let (offset, from, to) = match kind {
            "reiwa" => (2018, 20190501, 99991231),
            "heisei" => (1988, 19890108, 20190430),
            "showa" => (1925, 19261225, 19890107),
            "buddhist" => (-543, 19410101, 99991231),
            "roc" => (1911, 19120101, 99991231),
            _ => return None,
        };
        let year = y as i32 + offset;
        let date = NaiveDate::from_ymd_opt(year, m, d)?;
        return (from..=to)
            .contains(&(year * 10000 + (m * 100 + d) as i32))
            .then_some(date);
    };
    // Eight-byte records in chronological order. A leap month follows its ordinary month.
    let key = (y, m & 127, m >> 7);
    let records = bytes.as_chunks::<8>().0;
    let i = records
        .binary_search_by_key(&key, |r| {
            let month = u32::from(r[2]);
            (
                u16::from_le_bytes([r[0], r[1]]) as u32,
                month & 127,
                month >> 7,
            )
        })
        .ok()?;
    let r = records[i];
    if d == 0 || d > u32::from(r[3]) {
        return None;
    }
    let start = i32::from_le_bytes(r[4..].try_into().ok()?);
    NaiveDate::from_epoch_days(start)?.checked_add_days(Days::new((d - 1).into()))
}
use std::{collections::HashMap, sync::LazyLock};

struct Year {
    weekend: u32,
    holidays: Vec<i32>,
    overrides: Vec<i32>,
}
type Regions<T> = HashMap<&'static str, T>;
fn days(s: &str) -> Vec<i32> {
    s.split(',')
        .filter(|s| !s.is_empty())
        .map(|s| s.parse().unwrap())
        .collect()
}
static REGIONS: LazyLock<Regions<HashMap<i32, Year>>> = LazyLock::new(|| {
    let mut index = Regions::<HashMap<i32, Year>>::new();
    for line in include_str!("data/holidays.txt").lines() {
        let mut f = line.split('|');
        let region = f.next().unwrap();
        let year = f.next().unwrap().parse().unwrap();
        let weekend = f.next().unwrap().parse().unwrap();
        index.entry(region).or_default().insert(
            year,
            Year {
                weekend,
                holidays: days(f.next().unwrap()),
                overrides: days(f.next().unwrap()),
            },
        );
    }
    index
});
pub static NAMES: LazyLock<Regions<Regions<Vec<i32>>>> = LazyLock::new(|| {
    let mut index = Regions::<Regions<Vec<i32>>>::new();
    for line in include_str!("data/names.txt").lines() {
        let mut f = line.split('|');
        index
            .entry(f.next().unwrap())
            .or_default()
            .insert(f.next().unwrap(), days(f.next().unwrap()));
    }
    index
});

pub fn status(country: &str, date: NaiveDate) -> Option<(bool, bool)> {
    let y = REGIONS.get(country)?.get(&date.year())?;
    let d = date.to_epoch_days();
    let holiday = y.holidays.binary_search(&d).is_ok();
    let weekend = y.weekend & (1 << date.weekday().num_days_from_monday()) != 0;
    Some((
        holiday,
        !holiday && (!weekend || y.overrides.binary_search(&d).is_ok()),
    ))
}

/// Recover the nominal year, month (including leap flag) and day of an anchor.
pub fn civil(kind: &str, date: NaiveDate) -> Option<(u32, u32, u32)> {
    let records = table(kind)?.as_chunks::<8>().0;
    let day = date.to_epoch_days();
    let start = |r: &[u8; 8]| i32::from_le_bytes(r[4..].try_into().unwrap());
    let i = records
        .partition_point(|r| start(r) <= day)
        .checked_sub(1)?;
    let r = &records[i];
    let pos = day - start(r);
    if pos >= i32::from(r[3]) {
        return None;
    }
    Some((
        u16::from_le_bytes([r[0], r[1]]) as u32,
        r[2].into(),
        pos as u32 + 1,
    ))
}

pub fn valid_anchor(key: &str, date: NaiveDate) -> bool {
    if let Some((country, name)) = key.split_once(':') {
        return NAMES
            .get(name)
            .and_then(|regions| regions.get(country))
            .is_some_and(|dates| dates.binary_search(&date.to_epoch_days()).is_ok());
    }
    civil(key, date).is_some()
}

/// Skip missing leap months and days, keeping the original civil anniversary.
pub fn anniversary(
    key: &str,
    anchor: NaiveDate,
    cursor: NaiveDate,
    interval: u32,
) -> Option<NaiveDate> {
    if !(1..=999).contains(&interval) {
        return None;
    }
    if let Some((country, name)) = key.split_once(':') {
        let dates = NAMES.get(name)?.get(country)?;
        let year = cursor.year() + interval as i32;
        return dates
            .iter()
            .filter_map(|d| NaiveDate::from_epoch_days(*d))
            .find(|d| d.year() == year);
    }
    let (_, m, d) = civil(key, anchor)?;
    let (year, _, _) = civil(key, cursor)?;
    (1..=210).find_map(|i| convert(key, year + i * interval, m, d))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn every_month_roundtrips() {
        for kind in [
            "dangi", "chinese", "hebrew", "hijri", "civil", "indian", "persian",
        ] {
            let mut next = None;
            for r in table(kind).unwrap().as_chunks::<8>().0 {
                let y = u16::from_le_bytes([r[0], r[1]]) as u32;
                let m = r[2].into();
                let n = r[3].into();
                let start = convert(kind, y, m, 1).unwrap();
                if let Some(date) = next {
                    assert_eq!(start, date, "{kind} {y} {m}");
                }
                for day in 1..=n {
                    let date = convert(kind, y, m, day).unwrap();
                    assert_eq!(civil(kind, date), Some((y, m, day)), "{kind} {date}");
                }
                assert_eq!(convert(kind, y, m, n + 1), None);
                next = convert(kind, y, m, n).unwrap().succ_opt();
            }
        }
    }
    #[test]
    fn region_coverage() {
        assert_eq!(REGIONS.len(), 27);
        for (country, years) in REGIONS.iter() {
            for year in 2020..=2035 {
                let row = &years[&year];
                assert!(!row.holidays.is_empty(), "{country} {year}");
                for day in &row.holidays {
                    assert_eq!(
                        status(country, NaiveDate::from_epoch_days(*day).unwrap()),
                        Some((true, false))
                    );
                }
            }
        }
        let day = |y, m, d| NaiveDate::from_ymd_opt(y, m, d).unwrap();
        assert_eq!(status("CN", day(2027, 2, 14)), Some((false, true)));
        assert_eq!(status("SA", day(2027, 1, 3)), Some((false, true)));
        assert_eq!(status("US", day(2027, 1, 3)), Some((false, false)));
        assert_eq!(status("US", day(2036, 1, 1)), None);
        assert_eq!(
            anniversary(
                "US:thanksgiving day",
                day(2027, 11, 25),
                day(2027, 11, 25),
                1
            ),
            Some(day(2028, 11, 23))
        );
    }
}
