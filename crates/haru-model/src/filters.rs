use crate::{Domain, Result};
use serde_json::Value;

/// Bounds are [start, end) instants. Platform calendars provide midnight
/// boundaries, so a DST transition need not be 86400 seconds.
pub fn validate(domain: Domain, v: &Value) -> Result<()> {
    if !v.is_object() {
        return Err("Expected filter criteria".into());
    }
    for key in ["titleOnly", "filesOnly", "starred", "descendants"] {
        if !v[key].is_null() && !v[key].is_boolean() {
            return Err("Invalid filter switch".into());
        }
    }
    if v["titleOnly"] == true && domain == Domain::Journal {
        return Err("Journal entries have no title".into());
    }
    for key in ["start", "end"] {
        if !v[key].is_null() && !v[key].is_number() {
            return Err("Invalid filter date".into());
        }
    }
    if let (Some(from), Some(until)) = (v["start"].as_f64(), v["end"].as_f64()) {
        if from >= until {
            return Err("End date precedes start date".into());
        }
    }
    for key in ["text", "tag", "collection"] {
        if !v[key].is_null() && !v[key].is_string() {
            return Err("Invalid search value".into());
        }
    }
    Ok(())
}
