//! Text migrations produce the same inputs as interactive capture. Never resolve
//! external XML entities or follow links outside a user-selected folder.
use chrono::{DateTime, NaiveDateTime};
use haru_model::{Domain, Result, field};
use serde_json::{Value, json};
use uuid::Uuid;

fn id() -> String {
    Uuid::new_v4().to_string().to_uppercase()
}

fn journal(text: &str, rows: &mut Vec<Value>) -> Result<()> {
    let data: Value = serde_json::from_str(text)?;
    let entries = data
        .as_array()
        .or_else(|| data["entries"].as_array())
        .or_else(|| data["Entries"].as_array())
        .ok_or("Expected a journal entries array")?;
    for entry in entries {
        let get = |names: &[&str]| names.iter().find_map(|key| entry[*key].as_str());
        let date = get(&["creationDate", "date", "Date", "timestamp", "DateTime"])
            .ok_or("Missing entry date")?;
        let seconds = DateTime::parse_from_rfc3339(date)
            .map(|dt| dt.timestamp_millis())
            .or_else(|_| {
                NaiveDateTime::parse_from_str(date, "%Y-%m-%dT%H:%M:%S%.f")
                    .map(|dt| dt.and_utc().timestamp_millis())
            })
            .map_err(|_| "Expected an ISO journal date")?;
        let title = get(&["title", "Title", "heading"]).unwrap_or_default();
        let body = get(&["text", "Text", "content", "Content", "body"]).unwrap_or_default();
        let diarium = entry["html"].as_str();
        let html_text;
        let body = if let Some(html) = diarium {
            html_text = html2text::from_read(html.as_bytes(), 10000)?;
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
        rows.push(json!({"id":id(),"title":"","body":body,"journalEntry":true,"diarium":folder,"resources":resources,"importTags":entry.get("tags").or_else(||entry.get("Tags")),"importPlace":entry["location"]["placeName"].as_str().or_else(||entry["Location"]["Name"].as_str()),"date": seconds as f64/1000.0-978307200.0,"favorite":entry["starred"]==true || entry["favorite"]==true}));
    }
    Ok(())
}

fn evernote(text: &str, rows: &mut Vec<Value>, files: &mut Value) -> Result<()> {
    let doc = roxmltree::Document::parse_with_options(
        text,
        roxmltree::ParsingOptions {
            allow_dtd: true,
            nodes_limit: 150_000,
            ..Default::default()
        },
    )?;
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
            let fallback = match mime {
                Some("image/jpeg") => "Attachment.jpg",
                Some("image/png") => "Attachment.png",
                Some("application/pdf") => "Attachment.pdf",
                Some("audio/mpeg") => "Attachment.mp3",
                Some("video/mp4") => "Attachment.mp4",
                _ => "Attachment",
            };
            let name = resource
                .descendants()
                .find(|n| n.has_tag_name("file-name"))
                .and_then(|n| n.text())
                .unwrap_or(fallback);
            let safe: String = name
                .chars()
                .filter(|c| c.is_alphanumeric() || " ._-".contains(*c))
                .take(100)
                .collect();
            let label = safe.trim().trim_start_matches('.');
            let label = if label.is_empty() {
                "Attachment"
            } else {
                label
            };
            let digest = format!("{:x}", md5::compute(&bytes));
            let link = format!("[{label}](haru-file:{key})");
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
                let mark = if value("taskStatus") == "completed" { 'x' } else { ' ' };
                body.push_str(&format!("\n- [{mark}] {}", label.replace(['\r', '\n'], " ")));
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
        if rows.len() > 5000 {
            return Err("Import up to 5000 items at once".into());
        }
    }
    Ok(rows)
}

pub fn plan(domain: Domain, v: &Value) -> Result<Value> {
    let sources = serde_json::from_str(field(v, "data")?)?;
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
        assert!(
            expand(
                Domain::Journal,
                vec![json!({"format":"journalJSON","body":"[{}]"})],
                &mut Value::Null
            )
            .is_err()
        );
    }
    #[test]
    fn preserve_title_only_notes_and_empty_dated_entries() {
        let batch = |format: &str, body: &str| {
            json!({"now": 42, "data": json!([{"format":format,"body":body}]).to_string()})
        };
        let notes = batch("enex", "<en-export><note><title>Empty</title><content><![CDATA[<en-note><div/></en-note>]]></content></note><note><title>Next</title><content><![CDATA[<en-note>Body</en-note>]]></content></note></en-export>");
        let (rows, _) = crate::portable::capture(Domain::Notes, None, &notes).unwrap();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0]["title"], "Empty");
        assert_eq!(rows[1]["body"].as_str().unwrap().trim(), "Body");
        let journal = batch("journalJSON", r#"{"entries":[{"creationDate":"2001-01-01T00:00:00Z","starred":true}]}"#);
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
