//! Text exchange creates ordinary documents, including in cloud-bound libraries.
//! An archive restore has different identity and synchronization rules.
use crate::Store;
use haru_model::{field, Domain, Result};
use serde_json::{json, Value};
use std::collections::BTreeMap;

fn clean(value: &str) -> String {
    value
        .chars()
        .take(48)
        .map(|c| {
            if c.is_alphanumeric() || c == '-' {
                c
            } else {
                '_'
            }
        })
        .collect()
}

pub fn capture(
    domain: Domain,
    mut existing: Option<Value>,
    v: &Value,
) -> Result<(Vec<Value>, Value)> {
    let now = v["now"].as_f64().ok_or("Missing time")?;
    let sources: Vec<Value> = crate::imports::sources(field(v, "data")?)?;
    let rich_input = sources.iter().any(|source| source["richInput"] == true);
    let mut files = Value::Null;
    let mut sources = crate::imports::expand(domain, sources, &mut files)?;
    crate::import_media::apply(domain, &mut sources, v, &mut files, false)?;
    if sources.is_empty() || (existing.is_some() && sources.len() != 1) {
        return Err("Choose one item to append".into());
    }
    let mut rows = vec![];
    for source in sources {
        let text = field(&source, "body")?
            .trim_start_matches('\u{feff}')
            .replace("\r\n", "\n")
            .replace('\r', "\n");
        let mut text = if source["html"] == true {
            html2text::from_read(text.as_bytes(), 120).map_err(haru_model::Error::import)?
        } else {
            text
        };
        if let Some(url) = source["source"]
            .as_str()
            .map(str::trim)
            .filter(|u| !u.is_empty())
        {
            if !haru_model::writing::link(url)
                || !url.starts_with("https://") && !url.starts_with("http://")
            {
                return Err("Enter a valid source URL".into());
            }
            text.push_str(&format!("\n\n[Source]({url})"));
        }
        // A blank body can still represent a valid record in a structured export.
        let titled = source["title"]
            .as_str()
            .is_some_and(|t| !t.trim().is_empty());
        let allow_blank = existing.is_none()
            && match domain {
                Domain::Notes => source["format"] == "enex" && titled,
                Domain::Journal => source["journalEntry"] == true && source["date"].is_number(),
                Domain::Tasks => titled,
            };
        if (text.trim().is_empty() && !allow_blank) || text.contains('\0') {
            return Err("Choose nonempty text files".into());
        }
        if let Some(mut current) = existing.take() {
            if current["revision"] != v["revision"]
                || current["trashed"] != false
                || current.get("kind").is_some()
            {
                return Err(haru_model::Error::Conflict("Destination changed"));
            }
            if rich_input || matches!(current["richVersion"].as_u64(), Some(2 | 3)) {
                use haru_model::rich::Fragment;
                let mut prior = Fragment::from_row(&current)?;
                let mut added = Fragment::from_row(&json!({"body":text}))?;
                if v["prepend"] == true {
                    std::mem::swap(&mut prior, &mut added);
                }
                if !prior.body.is_empty() && !prior.body.ends_with('\n') {
                    prior.push("\n", None);
                }
                prior.append(&added);
                prior.write_document(&mut current)?;
            } else {
                let old = field(&current, "body")?;
                let (old, text) = if v["prepend"] == true {
                    (text.as_str(), old)
                } else {
                    (old, text.as_str())
                };
                current["body"] = json!(format!(
                    "{}{}{}",
                    old,
                    if old.is_empty() || old.ends_with('\n') {
                        ""
                    } else {
                        "\n"
                    },
                    text
                ));
            }
            current["revision"] = json!(current["revision"]
                .as_i64()
                .and_then(|n| n.checked_add(1))
                .ok_or("Invalid revision")?);
            current["modified"] = json!(now);
            rows.push(current);
            continue;
        }
        let id = field(&source, "id")?;
        if id.is_empty() || clean(id) != id {
            return Err("Invalid capture identity".into());
        }
        let title = field(&source, "title")?.trim();
        let mut row =
            json!({"id":id,"body":text,"revision":1,"modified":now,"links":[],"trashed":false});
        match domain {
            Domain::Journal => {
                row["date"] = json!(source["date"].as_f64().unwrap_or(now));
                if source["favorite"] == true {
                    row["favorite"] = json!(true);
                }
            }
            Domain::Tasks | Domain::Notes => {
                row["pinned"] = json!(false);
                row["title"] = json!(title);
                if domain == Domain::Tasks {
                    row["created"] = json!(source["created"].as_f64().unwrap_or(now));
                    row["project"] = json!("");
                    if title.is_empty() {
                        let (first, rest) = text.split_once('\n').unwrap_or((&text, ""));
                        if first.trim().is_empty() {
                            return Err("Start with a task title".into());
                        }
                        row["title"] = json!(first);
                        row["body"] = json!(rest);
                    }
                } else {
                    row["folder"] = json!("");
                }
            }
        }
        if domain != Domain::Tasks
            && (source["relative"].is_string() || source["importTags"].is_array())
        {
            row["_import"] = json!({"relative":source["relative"],"tags":source["importTags"]});
        }
        if domain == Domain::Journal {
            if let Some(place) = source["importPlace"].as_str().map(str::trim).filter(|s| {
                !s.is_empty() && s.chars().count() <= 128 && !s.chars().any(char::is_control)
            }) {
                row["place"] = json!(place);
            }
        }
        if rich_input {
            // Relative file links must be resolved by import_catalog before conversion.
            if row.get("_import").is_some() {
                row["_import"]["richInput"] = json!(true);
            } else {
                haru_model::rich::Fragment::from_row(&row)?.write_document(&mut row)?;
            }
        }
        rows.push(row)
    }
    Ok((rows, files))
}
impl Store {
    pub fn markdown(&self, v: &Value) -> Result<Value> {
        let version = self.version()?;
        let mut paths = BTreeMap::new();
        let mut rows = vec![];
        for target in v["targets"]
            .as_array()
            .filter(|a| !a.is_empty())
            .ok_or("Choose records to export")?
        {
            let id = field(target, "id")?;
            let row = self.get(id)?;
            if row["revision"] != target["revision"]
                || row.get("kind").is_some()
                || row["trashed"] != false
            {
                return Err(haru_model::Error::Conflict("Selection changed. Try again."));
            }
            let title = clean(row["title"].as_str().unwrap_or(self.domain().name()));
            let name = format!("{:04}-{}-{}.md", rows.len() + 1, title, clean(id));
            paths.insert(id, name);
            rows.push(row);
        }
        let mut documents = vec![];
        let mut files = BTreeMap::new();
        for row in &rows {
            let raw = haru_model::attachments::export_markdown(row);
            let raw = raw.as_str();
            let body = haru_model::markdown::rewrite(raw, |link| {
                let Some(label) = link.inline_prefix(raw) else {
                    return Ok(None);
                };
                let target = link.target.as_str();
                if let Some(key) = link.file_key() {
                    let ext = label
                        .rsplit_once('.')
                        .map(|(_, ext)| ext)
                        .filter(|s| {
                            !s.is_empty()
                                && s.len() <= 12
                                && s.bytes().all(|b| b.is_ascii_alphanumeric())
                        })
                        .unwrap_or("bin");
                    let path = format!("{key}.{ext}");
                    if !files.contains_key(&path) {
                        files.insert(path.clone(), self.file(key)?);
                    }
                    return Ok(Some(format!("{label}](media/{path})")));
                }
                if self.domain() == Domain::Notes {
                    if let Some((Domain::Notes, id)) = haru_api::links::entity(target) {
                        if let Some(path) = paths.get(id) {
                            let suffix = &target[Domain::Notes.link_prefix().len() + id.len()..];
                            return Ok(Some(format!("{label}]({path}{suffix})")));
                        }
                    }
                }
                Ok(None)
            })?;
            let title = row["title"].as_str().unwrap_or_default();
            let heading = match self.domain() {
                Domain::Tasks => format!(
                    "- [{}] {title}\n\n",
                    if row["completed"].is_number() {
                        "x"
                    } else {
                        " "
                    }
                ),
                Domain::Notes if !title.is_empty() => format!("# {title}\n\n"),
                _ => String::new(),
            };
            documents.push(json!({"name":paths[field(row,"id")?],"text":format!("{heading}{body}"),"date":row["date"]}));
        }
        if version != self.version()? {
            return Err(haru_model::Error::Conflict("Library changed during export"));
        }
        Ok(json!({"rows":documents,"media":files}))
    }
}

#[test]
fn rich_capture_and_append() {
    for domain in [Domain::Tasks, Domain::Notes, Domain::Journal] {
        let mut db = Store::open(":memory:", domain).unwrap();
        let data = json!([{"id":"one","title":"Task","body":"**Hello** 🌱","richInput":true}]);
        let rows = db
            .capture(&json!({"now":1,"data":data.to_string()}))
            .unwrap();
        let row = &rows[0];
        assert_eq!(row["body"], "Hello 🌱");
        assert_eq!(row["richVersion"], 3);
        let more = json!([{"id":"two","title":"","body":"=={blue}OK==","richInput":true}]);
        db.capture(&json!({"now":2,"id":"one","revision":row["revision"],"data":more.to_string(),"prepend":true})).unwrap();
        let result = db.get("one").unwrap();
        assert_eq!(result["body"], "OK\nHello 🌱");
        assert_eq!(
            haru_model::attachments::export_markdown(&result),
            "=={blue}OK==\n**Hello** 🌱"
        );
    }
}
