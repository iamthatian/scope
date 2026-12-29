//! Text migrations produce the same inputs as interactive capture. Never resolve
//! external XML entities or follow links outside a user-selected folder.
use chrono::{DateTime, NaiveDateTime};
use haru_model::{field, Domain, Result};
use serde_json::{json, Value};
use uuid::Uuid;

fn id() -> String {
    Uuid::new_v4().to_string().to_uppercase()
}

// Backups can contain both spellings in one entry. Preserve the vendor
// precedence instead of rejecting such entries as duplicate Serde aliases.
#[derive(serde::Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
struct JournalEntry<'a> {
    creation_date: Option<&'a str>,
    date: Option<&'a str>,
    #[serde(rename = "Date")]
    alt_date: Option<&'a str>,
    timestamp: Option<&'a str>,
    #[serde(rename = "DateTime")]
    date_time: Option<&'a str>,
    title: Option<&'a str>,
    #[serde(rename = "Title")]
    alt_title: Option<&'a str>,
    heading: Option<&'a str>,
    text: Option<&'a str>,
    #[serde(rename = "Text")]
    alt_text: Option<&'a str>,
    content: Option<&'a str>,
    #[serde(rename = "Content")]
    alt_content: Option<&'a str>,
    body: Option<&'a str>,
    html: Option<&'a str>,
    starred: Option<bool>,
    favorite: Option<bool>,
}

fn journal(text: &str, rows: &mut Vec<Value>) -> Result<()> {
    let data: Value = haru_api::decode_json(text)?;
    let entries = data
        .as_array()
        .or_else(|| data["entries"].as_array())
        .or_else(|| data["Entries"].as_array())
        .ok_or("Expected a journal entries array")?;
    for (index, entry) in entries.iter().enumerate() {
        let item: JournalEntry = serde_path_to_error::deserialize(entry)
            .map_err(|err| format!("entries[{index}].{err}"))?;
        let date = item
            .creation_date
            .or(item.date)
            .or(item.alt_date)
            .or(item.timestamp)
            .or(item.date_time)
            .ok_or_else(|| format!("entries[{index}]: Missing entry date"))?;
        let seconds = DateTime::parse_from_rfc3339(date)
            .map(|dt| dt.timestamp_millis())
            .or_else(|_| {
                NaiveDateTime::parse_from_str(date, "%Y-%m-%dT%H:%M:%S%.f")
                    .map(|dt| dt.and_utc().timestamp_millis())
            })
            .map_err(|_| format!("entries[{index}].date: Expected an ISO journal date"))?;
        let title = item
            .title
            .or(item.alt_title)
            .or(item.heading)
            .unwrap_or_default();
        let body = item
            .text
            .or(item.alt_text)
            .or(item.content)
            .or(item.alt_content)
            .or(item.body)
            .unwrap_or_default();
        let diarium = item.html;
        let html_text;
        let body = if let Some(html) = diarium {
            html_text =
                html2text::from_read(html.as_bytes(), 10000).map_err(haru_model::Error::import)?;
            html_text.as_str()
        } else {
            body
        };
        let body = if title.is_empty() {
            body.to_owned()
        } else {
            format!("# {title}\n\n{body}")
        };
        let mut resources: Vec<&Value> = vec![];
        for name in [
            "photos",
            "videos",
            "audios",
            "audio",
            "files",
            "pdfs",
            "media",
            "attachments",
            "Attachments",
            "Photos",
            "Videos",
            "Audio",
            "Files",
            "Media",
        ] {
            if let Some(list) = entry[name].as_array() {
                resources.extend(list)
            }
        }
        // Diarium exports sidecars under the entry's local wall time.
        let folder = if diarium.is_some() {
            let stamp = date.get(..19).ok_or("Invalid Diarium date")?;
            Some(
                NaiveDateTime::parse_from_str(stamp, "%Y-%m-%dT%H:%M:%S")?
                    .format("media/%Y-%m-%d_%H%M%S")
                    .to_string(),
            )
        } else {
            None
        };
        rows.push(json!({"id":id(),"title":"","body":body,"journalEntry":true,"diarium":folder,"resources":resources,"importTags":entry.get("tags").or_else(||entry.get("Tags")),"importPlace":entry["location"]["placeName"].as_str().or_else(||entry["Location"]["Name"].as_str()),"date": seconds as f64/1000.0-haru_calendar::APPLE_EPOCH as f64,"favorite":item.starred==Some(true) || item.favorite==Some(true)}));
    }
    Ok(())
}

#[test]
fn vendor_fields() {
    let mut rows = Vec::new();
    journal(r#"[{"creationDate":"2001-01-01T00:00:00Z","Date":"invalid","title":"first","Title":"other","Text":"body"}]"#,&mut rows).unwrap();
    assert_eq!(rows[0]["body"], "# first\n\nbody");
    assert!(journal(r#"[{"text":123}]"#, &mut rows)
        .unwrap_err()
        .to_string()
        .contains("entries[0].text"));
}

fn evernote(text: &str, rows: &mut Vec<Value>, files: &mut Value) -> Result<()> {
    let doc = roxmltree::Document::parse_with_options(
        text,
        roxmltree::ParsingOptions {
            allow_dtd: true,
            nodes_limit: 150_000,
            ..Default::default()
        },
    )
    .map_err(haru_model::Error::import)?;
    let root = doc.root_element();
    if !root.has_tag_name("en-export") {
        return Err("Expected Evernote ENEX".into());
    }
    for note in root.children().filter(|n| n.has_tag_name("note")) {
        let child = |key: &str| note.children().find(|n| n.has_tag_name(key));
        let title = child("title").and_then(|n| n.text()).unwrap_or_default();
        let content = child("content")
            .and_then(|n| n.text())
            .ok_or("Missing Evernote content")?
            .to_owned();
        let mut attachments = std::collections::BTreeMap::new();
        for resource in note.children().filter(|n| n.has_tag_name("resource")) {
            let data = resource
                .children()
                .find(|n| n.has_tag_name("data"))
                .ok_or("Missing ENEX resource")?;
            if data.attribute("encoding") != Some("base64") {
                return Err("Expected base64 ENEX attachment".into());
            }
            let encoded: String = data
                .text()
                .ok_or("Empty ENEX resource")?
                .split_ascii_whitespace()
                .collect();
            let bytes = haru_replica::decode(&encoded)?;
            let key = crate::media::file_key(Domain::Notes, &bytes)?;
            files[&key] = json!(encoded);
            let mime = resource
                .children()
                .find(|n| n.has_tag_name("mime"))
                .and_then(|n| n.text());
            let fallback = mime.and_then(crate::import_media::fallback);
            let name = resource
                .descendants()
                .find(|n| n.has_tag_name("file-name"))
                .and_then(|n| n.text())
                .or(fallback.as_deref())
                .unwrap_or("Attachment");
            let label = crate::import_media::safe(name);
            let digest = format!("{:x}", md5::compute(&bytes));
            let link = haru_model::markdown::attachment(&label, &key);
            if let Some((existing, _)) = attachments.insert(digest, (key.clone(), link)) {
                if existing != key {
                    return Err("Conflicting ENEX resources".into());
                }
            }
        }
        let mut body = crate::import_media::render_html(&content, |raw, _| {
            if let Some(hash) = raw.strip_prefix("en-media:") {
                return Ok(Some(
                    attachments
                        .get(&hash.to_ascii_lowercase())
                        .ok_or("Missing ENEX media resource")?
                        .1
                        .clone(),
                ));
            }
            Ok(None)
        })?;
        for (key, link) in attachments.values() {
            if !body.contains(key) {
                body.push_str(&format!("\n\n{link}"));
            }
        }
        // ENEX 4 stores task data outside ENML. The HTML contains only a
        // compatibility notice. Preserve checklist state inside the note.
        for task in note.children().filter(|n| n.has_tag_name("task")) {
            let value = |name: &str| {
                task.children()
                    .find(|n| n.has_tag_name(name))
                    .and_then(|n| n.text())
                    .unwrap_or_default()
            };
            let label = value("title").trim();
            if !label.is_empty() {
                let mark = if value("taskStatus") == "completed" {
                    'x'
                } else {
                    ' '
                };
                body.push_str(&format!(
                    "\n- [{mark}] {}",
                    label.replace(['\r', '\n'], " ")
                ));
            }
        }
        let source = child("note-attributes")
            .and_then(|n| n.children().find(|c| c.has_tag_name("source-url")))
            .and_then(|n| n.text());
        rows.push(json!({"id":id(),"format":"enex","title":title,"body":body,"html":false,"source":source,"importTags":note.children().filter(|n|n.has_tag_name("tag")).filter_map(|n|n.text()).collect::<Vec<_>>()}));
    }
    Ok(())
}

pub fn expand(domain: Domain, sources: Vec<Value>, files: &mut Value) -> Result<Vec<Value>> {
    let mut rows = Vec::new();
    for source in sources {
        let start = rows.len();
        match (domain, source["format"].as_str()) {
            (_, None | Some("plain")) => rows.push(source),
            (Domain::Notes, Some("enex")) => evernote(field(&source, "body")?, &mut rows, files)?,
            (Domain::Journal, Some("journalJSON")) => {
                journal(field(&source, "body")?, &mut rows)?;
                for row in &mut rows[start..] {
                    row["relative"] = source["relative"].clone();
                }
            }
            _ => return Err("Unsupported import for this app".into()),
        }
        if start == rows.len() {
            return Err("No entries found in export".into());
        }
        if rows.len() > haru_text::MAX_IMPORT_ITEMS {
            return Err("Import up to 5000 items at once".into());
        }
    }
    Ok(rows)
}

pub(crate) fn sources(text: &str) -> Result<Vec<Value>> {
    let sources: Vec<serde_json::Map<String, Value>> = haru_api::decode_json(text)?;
    Ok(sources.into_iter().map(Value::Object).collect())
}

pub fn plan(domain: Domain, v: &Value) -> Result<Value> {
    let sources = sources(field(v, "data")?)?;
    let mut rows = expand(domain, sources, &mut Value::Null)?;
    Ok(json!({"names":crate::import_media::apply(domain,&mut rows,v,&mut Value::Null,true)?}))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn dated_json() {
        let data = json!({"entries":[{"creationDate":"2001-01-01T09:00:00+09:00","text":"한글","starred":true},{"Date":"2001-01-02T00:00:00","Title":"Day","Text":"second","Attachments":[{}]}]});
        let source = json!({"format":"journalJSON","body":data.to_string()});
        let rows = expand(Domain::Journal, vec![source.clone()], &mut Value::Null).unwrap();
        assert_eq!(rows[0]["date"], 0.0);
        assert_eq!(rows[0]["favorite"], true);
        assert_eq!(rows[1]["date"], 86400.0);
        assert_eq!(rows[1]["resources"], json!([{}]));
        assert_ne!(rows[0]["id"], rows[1]["id"]);
        assert!(expand(Domain::Notes, vec![source], &mut Value::Null).is_err());
        assert!(expand(
            Domain::Journal,
            vec![json!({"format":"journalJSON","body":"[{}]"})],
            &mut Value::Null
        )
        .is_err());
    }
    #[test]
    fn preserve_title_only_notes_and_empty_dated_entries() {
        let batch = |format: &str, body: &str| json!({"now": 42, "data": json!([{"format":format,"body":body}]).to_string()});
        let notes = batch("enex", "<en-export><note><title>Empty</title><content><![CDATA[<en-note><div/></en-note>]]></content></note><note><title>Next</title><content><![CDATA[<en-note>Body</en-note>]]></content></note></en-export>");
        let (rows, _) = crate::portable::capture(Domain::Notes, None, &notes).unwrap();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0]["title"], "Empty");
        assert_eq!(rows[1]["body"].as_str().unwrap().trim(), "Body");
        let journal = batch(
            "journalJSON",
            r#"{"entries":[{"creationDate":"2001-01-01T00:00:00Z","starred":true}]}"#,
        );
        let (rows, _) = crate::portable::capture(Domain::Journal, None, &journal).unwrap();
        assert_eq!(rows[0]["date"], 0.0);
        assert_eq!(rows[0]["favorite"], true);
        assert_eq!(rows[0]["body"], "");
        for domain in [Domain::Notes, Domain::Journal] {
            assert!(crate::portable::capture(domain, None, &batch("plain", "")).is_err());
        }
    }

    #[test]
    fn enex() {
        let source = json!({"format":"enex","body":r#"<!DOCTYPE en-export SYSTEM "https://example.invalid/en.dtd"><en-export><note><title>A &amp; B</title><content><![CDATA[<en-note><b>Hello</b></en-note>]]></content><note-attributes><source-url>https://example.org</source-url></note-attributes><resource><data encoding="base64">AAH/</data><resource-attributes><file-name>하루.png</file-name></resource-attributes></resource></note></en-export>"#});
        let v = json!({"now":10,"data":json!([source]).to_string()});
        let (rows, files) = crate::portable::capture(Domain::Notes, None, &v).unwrap();
        assert_eq!(rows[0]["title"], "A & B");
        let body = rows[0]["body"].as_str().unwrap();
        let key = crate::media::references(body).next().unwrap();
        assert_eq!(files[key], "AAH/");
        let mut db = crate::Store::open(":memory:", Domain::Notes).unwrap();
        let mut damaged = v.clone();
        damaged["data"] = json!(v["data"].as_str().unwrap().replace("AAH/", "?"));
        assert!(db.capture(&damaged).is_err());
        assert!(db.rows().unwrap().is_empty());
        assert!(db.file(key).is_err());
        db.capture(&v).unwrap();
        assert_eq!(db.file(key).unwrap(), "AAH/");
        assert_eq!(db.rows().unwrap().len(), 1);
        assert!(body.contains("[하루.png]"));
        assert!(body.contains("Hello") && body.contains("[Source](https://example.org)"));
    }
}
