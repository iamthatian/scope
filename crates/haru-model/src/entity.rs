use crate::Result;
use serde_json::Value;

pub use haru_api::Domain;

pub fn field<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v[key]
        .as_str()
        .ok_or_else(|| crate::Error::Missing(key.into()))
}

pub fn validate(domain: Domain, v: &Value) -> Result<(&str, i64)> {
    let id = field(v, "id")?;
    field(v, "body")?;
    if v.get("richVersion") == Some(&Value::from(3)) {
        let doc: crate::editor_v3::DocumentV3 = serde_json::from_value(
            v.get("richDocumentV3")
                .cloned()
                .ok_or("Missing richDocumentV3")?,
        )?;
        crate::editor_v3::validate(&doc)?;
    } else {
        crate::rich::runs(v)?;
    }
    crate::attachments::validate(v)?;
    crate::organization::check(domain, v)?;
    if v.get("kind").is_none() {
        match domain {
            Domain::Tasks => {
                field(v, "title")?;
                field(v, "project")?;
                crate::tasks::validate_task(v)?;
            }
            Domain::Notes => {
                field(v, "title")?;
                field(v, "folder")?;
                crate::notes::validate(v)?;
            }
            Domain::Journal => {
                crate::journal::validate(v)?;
                v["date"].as_f64().ok_or("Missing journal date")?;
            }
        }
    }
    let rev = v["revision"]
        .as_i64()
        .filter(|n| *n > 0)
        .ok_or("Invalid revision")?;
    Ok((id, rev))
}
