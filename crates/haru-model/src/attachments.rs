use crate::{field, Domain, Result};
use serde_json::Value;

const KINDS: [&str; 6] = ["image", "pdf", "audio", "video", "file", "sealed"];

fn valid_uuid(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() == 36
        && b[8] == b'-'
        && b[13] == b'-'
        && b[18] == b'-'
        && b[23] == b'-'
        && b.iter()
            .enumerate()
            .all(|(i, c)| matches!(i, 8 | 13 | 18 | 23) || c.is_ascii_hexdigit())
}

/// Parse a cross-app inline entity embed identifier (`task_<uuid>`,
/// `note_<uuid>`, or `journal_<uuid>`).
pub fn parse_entity_embed(id: &str) -> Option<(Domain, &str)> {
    let (domain, rest) = if let Some(rest) = id.strip_prefix("task_") {
        (Domain::Tasks, rest)
    } else if let Some(rest) = id.strip_prefix("note_") {
        (Domain::Notes, rest)
    } else if let Some(rest) = id.strip_prefix("journal_") {
        (Domain::Journal, rest)
    } else {
        return None;
    };
    valid_uuid(rest).then_some((domain, rest))
}

fn valid_id(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 64
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

pub fn validate(row: &Value) -> Result<()> {
    if let Some(map) = row.get("attachments").filter(|v| !v.is_null()) {
        let map = map.as_object().ok_or("Invalid attachments")?;
        for (id, item) in map {
            if !valid_id(id) || field(item, "id")? != id {
                return Err("Invalid attachment identity".into());
            }
            if !crate::markdown::valid_key(field(item, "key")?) {
                return Err("Invalid attachment key".into());
            }
            let name = field(item, "name")?;
            if name.is_empty() || name.chars().count() > 255 || name.chars().any(char::is_control) {
                return Err("Invalid attachment name".into());
            }
            if !KINDS.contains(&field(item, "kind")?) {
                return Err("Invalid attachment kind".into());
            }
            if !item["uti"].is_null() {
                let uti = item["uti"].as_str().ok_or("Invalid attachment type")?;
                if uti.len() > 128 || uti.chars().any(char::is_control) {
                    return Err("Invalid attachment type".into());
                }
            }
            if !item["bytes"].is_null() {
                let bytes = item["bytes"].as_u64().ok_or("Invalid attachment size")?;
                if bytes as usize > haru_text::MAX_FILE_BYTES {
                    return Err("Attachment exceeds size limit".into());
                }
            }
            for dim in ["width", "height"] {
                if !item[dim].is_null()
                    && !item[dim]
                        .as_u64()
                        .is_some_and(|n| (1..=100_000).contains(&n))
                {
                    return Err("Invalid attachment dimensions".into());
                }
            }
            if !item["duration"].is_null()
                && !item["duration"]
                    .as_f64()
                    .is_some_and(|d| d.is_finite() && d >= 0.0)
            {
                return Err("Invalid attachment duration".into());
            }
            if !item["created"].is_null() && !item["created"].as_f64().is_some_and(f64::is_finite) {
                return Err("Invalid attachment timestamp".into());
            }
            if !item["transcript"].is_null() && !item["transcript"].is_string() {
                return Err("Invalid attachment transcript".into());
            }
        }
    }
    if let Some(embeds) = row.get("embeds").filter(|v| !v.is_null()) {
        let list = embeds.as_array().ok_or("Invalid embeds")?;
        let mut previous = None;
        for entry in list {
            let offset = entry["offset"].as_u64().ok_or("Invalid embed offset")?;
            let id = field(entry, "id")?;
            if !valid_id(id) {
                return Err("Invalid embed identity".into());
            }
            if previous.is_some_and(|prev| offset <= prev) {
                return Err("Embed offsets must be strictly increasing".into());
            }
            previous = Some(offset);
        }
    }
    Ok(())
}

pub fn embeds(row: &Value) -> Vec<(usize, String)> {
    row["embeds"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|e| Some((e["offset"].as_u64()? as usize, e["id"].as_str()?.to_owned())))
        .collect()
}

pub fn blob_keys(row: &Value) -> impl Iterator<Item = &str> {
    row["attachments"]
        .as_object()
        .into_iter()
        .flat_map(|m| m.values())
        .filter_map(|item| item["key"].as_str())
        .chain(
            row["richBlocks"]
                .as_array()
                .into_iter()
                .flatten()
                .flat_map(|b| {
                    let cells = crate::rich::table_cells(b)
                        .flat_map(|c| c["runs"].as_array().into_iter().flatten());
                    b["marks"].as_array().into_iter().flatten().chain(cells)
                })
                .filter(|r| r["kind"] == "url" || r["kind"] == "image")
                .filter_map(|r| r["value"].as_str()?.strip_prefix("haru-file:")),
        )
        .chain(v3_media_keys(row))
}

fn v3_media_keys(row: &Value) -> std::vec::IntoIter<&str> {
    fn walk<'a>(value: &'a Value, keys: &mut Vec<&'a str>) {
        match value {
            Value::Array(values) => values.iter().for_each(|value| walk(value, keys)),
            Value::Object(object) => {
                let media_kind = object
                    .get("kind")
                    .and_then(Value::as_str)
                    .is_some_and(|kind| {
                        matches!(
                            kind,
                            "image"
                                | "video"
                                | "audio"
                                | "file"
                                | "drawing"
                                | "entityEmbed"
                                | "media"
                        )
                    });
                if media_kind {
                    if let Some(key) = object.get("attachment").and_then(Value::as_str) {
                        keys.push(key);
                    }
                }
                object.values().for_each(|value| walk(value, keys));
            }
            _ => {}
        }
    }
    let mut references = Vec::new();
    if let Some(document) = row.get("richDocumentV3") {
        walk(document, &mut references);
    }
    let attachments = row["attachments"].as_object();
    let keys: Vec<&str> = references
        .into_iter()
        .map(|reference| {
            attachments
                .and_then(|map| map.get(reference))
                .and_then(|attachment| attachment["key"].as_str())
                .unwrap_or_else(|| {
                    // Preserve dangling identifiers for callers that validate
                    // media existence. A direct content key remains supported.
                    reference
                })
        })
        .collect();
    keys.into_iter()
}

#[cfg(test)]
mod v3_media_tests {
    use super::*;
    use serde_json::json;
    use std::collections::BTreeSet;

    fn content_key() -> String {
        format!("u1-{}", "a".repeat(64))
    }

    fn keys(row: &Value) -> BTreeSet<String> {
        blob_keys(row).map(str::to_owned).collect()
    }

    #[test]
    fn v3_media_refs_resolve_attachment_ids_to_blob_keys() {
        let key = content_key();
        let row = json!({
            "attachments": {"att-1": {"id":"att-1", "key":key}},
            "richDocumentV3": {"version":3,"nodes":[
                {"id":"img-1","kind":"image","attachment":"att-1"},
                {"id":"p-1","kind":"paragraph","content":{"text":"","marks":[],"objects":[
                    {"id":"media-1","kind":"media","attachment":"att-1"}
                ]}}
            ]}
        });
        assert_eq!(keys(&row), [key].into_iter().collect());
    }

    #[test]
    fn v3_direct_and_dangling_media_refs_are_retained_for_validation() {
        let direct = content_key();
        let dangling = "att-missing";
        let row = json!({
            "richDocumentV3": {"version":3,"nodes":[
                {"id":"file-1","kind":"file","attachment":direct},
                {"id":"file-2","kind":"file","attachment":dangling}
            ]}
        });
        assert_eq!(
            keys(&row),
            [direct.to_owned(), dangling.to_owned()]
                .into_iter()
                .collect()
        );
    }
}

pub fn has_attachments(row: &Value) -> bool {
    blob_keys(row).next().is_some()
        || row["attachments"]
            .as_object()
            .is_some_and(|m| !m.is_empty())
        || row["body"]
            .as_str()
            .is_some_and(|b| b.contains("](haru-file:"))
}

/// Render a document's body with inline embeds expanded to Markdown links for
/// plain-Markdown export, plus any unembedded shelf attachments appended.
pub fn export_markdown(row: &Value) -> String {
    export_markdown_with_labels(row, &std::collections::BTreeMap::new())
}

pub(crate) fn export_markdown_with_labels(
    row: &Value,
    labels: &std::collections::BTreeMap<&str, &str>,
) -> String {
    let projected;
    let row = if matches!(row["richVersion"].as_u64(), Some(2 | 3)) {
        projected = crate::rich::export(row);
        &projected
    } else {
        row
    };
    let body = row["body"].as_str().unwrap_or_default();
    let attachments = row["attachments"].as_object();
    let list = embeds(row);
    if list.is_empty() && attachments.is_none_or(|m| m.is_empty()) {
        return body.to_owned();
    }
    let mut embedded_ids = std::collections::BTreeSet::new();
    let mut out = String::with_capacity(body.len());
    let mut by_byte = std::collections::BTreeMap::new();
    for (utf16_offset, id) in list {
        if let Some(byte) = haru_text::byte_at_utf16(body, utf16_offset) {
            if body[byte..].starts_with('\u{fffc}') {
                by_byte.insert(byte, id);
            }
        }
    }
    let mut last = 0;
    for (byte, id) in by_byte {
        out.push_str(&body[last..byte]);
        if let Some(att) = attachments.and_then(|m| m.get(&id)) {
            if let (Some(name), Some(key)) = (att["name"].as_str(), att["key"].as_str()) {
                embedded_ids.insert(id);
                out.push_str(&crate::markdown::attachment(name, key));
            }
        } else if let Some((domain, uuid)) = parse_entity_embed(&id) {
            let label = match domain {
                Domain::Tasks => "Task",
                Domain::Notes => "Note",
                Domain::Journal => "Journal entry",
            };
            out.push_str(&format!("[{label}]({})", domain.link(uuid)));
        } else if let Some(label) = labels.get(id.as_str()) {
            out.push_str(label);
        }
        last = byte + '\u{fffc}'.len_utf8();
    }
    out.push_str(&body[last..]);
    if let Some(map) = attachments {
        let mut unembedded: Vec<_> = map
            .iter()
            .filter(|(id, _)| !embedded_ids.contains(id.as_str()))
            .collect();
        unembedded.sort_by_key(|(id, _)| *id);
        for (_, att) in unembedded {
            if let (Some(name), Some(key)) = (att["name"].as_str(), att["key"].as_str()) {
                if !out.is_empty() && !out.ends_with('\n') {
                    out.push('\n');
                }
                out.push_str(&crate::markdown::attachment(name, key));
            }
        }
    }
    out
}
