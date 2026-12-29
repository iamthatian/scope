use chrono::{NaiveDateTime, TimeDelta, TimeZone};

pub const APPLE_EPOCH: i64 = 978_307_200;

/// Apple locale identifiers may carry legacy keywords after '@'.
/// Do not infer a country from the language alone.
pub fn region(locale: Option<&str>) -> Option<String> {
    let tag = locale?.split('@').next()?.replace('_', "-");
    let locale: icu_locale_core::Locale = tag.parse().ok()?;
    Some(locale.id.region?.to_string())
}

#[derive(Debug, thiserror::Error)]
pub enum LocalError {
    #[error("Nonexistent local time")]
    Gap,
    #[error("Calendar overflow")]
    Overflow,
    #[error("No valid local time")]
    Unresolved,
}

#[derive(Clone, Copy)]
pub enum Gap {
    Reject,
    WithinDay,
    Advance,
}

/// Prefer the first occurrence in a fold. Capture and imports reject gaps,
/// day boundaries stay on the requested date, recurrence can skip a lost day.
pub fn wall_time(
    zone: &impl TimeZone,
    mut time: NaiveDateTime,
    gap: Gap,
) -> Result<i64, LocalError> {
    let date = time.date();
    for _ in 0..=1440 {
        if let Some(dt) = zone.from_local_datetime(&time).earliest() {
            return Ok(dt.timestamp() - APPLE_EPOCH);
        }
        if matches!(gap, Gap::Reject) {
            return Err(LocalError::Gap);
        }
        time = time
            .checked_add_signed(TimeDelta::minutes(1))
            .ok_or(LocalError::Overflow)?;
        if matches!(gap, Gap::WithinDay) && time.date() != date {
            break;
        }
    }
    Err(LocalError::Unresolved)
}

#[test]
fn explicit_regions() {
    assert_eq!(
        region(Some("zh_Hant_TW@calendar=chinese")).as_deref(),
        Some("TW")
    );
    assert_eq!(region(Some("en-US-u-ca-gregory")).as_deref(), Some("US"));
    assert_eq!(region(Some("en-u-ca-gregory")), None);
    assert_eq!(region(Some("ko")), None);
}
