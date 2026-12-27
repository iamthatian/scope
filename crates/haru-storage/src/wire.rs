//! Additional Foundation decoding constraints for untrusted external writes.
//! Domain rules still live in haru-model and apply to every writer.
use haru_model::{field, Domain, Result};
use serde_json::Value;

fn shape(v: &Value, strings: &str, numbers: &str, booleans: &str, integers: &str) -> Result<()> {
    for (names, kind) in [(strings, 0), (numbers, 1), (booleans, 2), (integers, 3)] {
        for key in names.split_whitespace() {
            let optional = key.ends_with('?');
            let key = key.trim_end_matches('?');
            let x = &v[key];
            if optional && x.is_null() {
                continue;
            }
            if !match kind {
                0 => x.is_string(),
                1 => x.is_number(),
                2 => x.is_boolean(),
                _ => x.is_i64(),
            } {
                return Err(format!("Invalid or missing field {key}").into());
            }
        }
    }
    Ok(())
}
fn list<'a>(v: &'a Value, key: &str) -> Result<&'a [Value]> {
    Ok(v[key]
        .as_array()
        .ok_or_else(|| format!("Expected array {key}"))?)
}
fn rule(v: &Value) -> Result<()> {
    shape(v, "id field op value", "", "exclude", "")?;
    uuid::Uuid::parse_str(field(v, "id")?)?;
    if !v["children"].is_null() {
        for child in list(v, "children")? {
            rule(child)?
        }
    }
    Ok(())
}
pub fn check(domain: Domain, v: &Value) -> Result<()> {
    if !v["filter"].is_null() {
        let f = &v["filter"];
        shape(
            f,
            "text tag? collection? sort? grouping? layout?",
            "start? end?",
            "titleOnly filesOnly starred descendants? favorite?",
            "",
        )?;
        if !f["rule"].is_null() {
            rule(&f["rule"])?
        }
    }
    let p = &v["planning"];
    if !p.is_null() {
        if v["kind"] != "project" {
            return Err("Expected project".into());
        }
        shape(
            p,
            "summary status health labels note",
            "start? target?",
            "startFocus readyOnUnblock",
            "priority archiveDays",
        )?;
        if !list(p, "requires")?.iter().all(Value::is_string) {
            return Err("Invalid project prerequisites".into());
        }
        for x in list(p, "stages")? {
            shape(x, "id name category color", "", "hidden", "")?
        }
        for x in list(p, "milestones")? {
            shape(x, "id name", "target?", "", "")?
        }
    }
    if !v["recurrence"].is_null() {
        shape(
            &v["recurrence"],
            "zone unit",
            "anchor cursor until?",
            "after reset",
            "days interval index limit?",
        )?;
    }
    if v.get("kind").is_some() {
        return Ok(());
    }
    match domain {
        Domain::Notes => {
            for prop in v["properties"].as_array().into_iter().flatten() {
                uuid::Uuid::parse_str(field(prop, "id")?)?;
            }
        }
        Domain::Tasks => {
            shape(
                v,
                "milestoneID? duplicateOf?",
                "completed? reminder? snoozedUntil? canceled?",
                "autoFinish?",
                "todayRank?",
            )?;
            if !v["placeAlert"].is_null() {
                shape(&v["placeAlert"], "", "", "leaving", "radius")?
            }
            if !v["activity"].is_null() {
                for x in list(v, "activity")? {
                    shape(x, "key from to", "at", "", "")?
                }
            }
        }
        Domain::Journal => {}
    }
    Ok(())
}
