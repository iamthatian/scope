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
    let body = field(v, "body")?;
    if v.get("richVersion") == Some(&Value::from(3)) {
        let doc: crate::editor_v3::DocumentV3 = serde_json::from_value(
            v.get("richDocumentV3")
                .cloned()
                .ok_or("Missing richDocumentV3")?,
        )?;
        if crate::editor_v3::v2::projected_body(&doc)? != body {
            return Err("V3 text projection does not match the document".into());
        }
        let embeds = crate::editor_v3::v2::embeds_for_body(&doc, body)?;
        if embeds.as_slice()
            != v["embeds"]
                .as_array()
                .map(Vec::as_slice)
                .unwrap_or_default()
        {
            return Err("V3 media references do not match the document".into());
        }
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
