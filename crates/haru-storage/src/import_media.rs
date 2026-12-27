//! Resolve only paths enumerated by the system folder picker. Document strings
//! are never used as filesystem paths, and remote links never trigger a fetch.
use haru_model::{Domain, Result};
use html5ever::tokenizer::{BufferQueue, StartTag, Token, TokenSink, TokenSinkResult, Tokenizer};
use regex::Regex;
use serde_json::{Value, json};
use std::{
    cell::RefCell,
    collections::{BTreeSet, HashMap},
    sync::LazyLock,
};
use unicode_normalization::UnicodeNormalization;

fn folded(name: &str) -> String {
    name.nfc().collect::<String>().to_lowercase()
}
fn basename(name: &str) -> &str {
    name.rsplit('/').next().unwrap_or(name)
}
fn stem(name: &str) -> &str {
    name.rsplit_once('.').map_or(name, |p| p.0)
}
fn safe(name: &str) -> String {
    let label: String = basename(name)
        .chars()
        .filter(|c| !c.is_control() && !matches!(c, '[' | ']' | '\\' | ':'))
        .take(180)
        .collect();
    let label = label.trim().trim_start_matches('.');
    if label.is_empty() {
        "Attachment".into()
    } else {
        label.into()
    }
}
#[derive(Default)]
struct Index {
    paths: HashMap<String, Option<String>>,
    short: HashMap<String, Option<String>>,
}
impl Index {
    fn add(&mut self, path: &str) {
        let name = basename(path);
        for (table, key) in [(&mut self.paths, path), (&mut self.short, name)] {
            table
                .entry(folded(key))
                .and_modify(|v| *v = None)
                .or_insert(Some(path.to_string()));
        }
        if stem(name) != name {
            self.short
                .entry(folded(stem(name)))
                .and_modify(|v| *v = None)
                .or_insert(Some(path.to_string()));
        }
    }
    fn find(&self, base: &str, raw: &str) -> Result<Option<&str>> {
        let plain = raw.split(['?', '#']).next().unwrap_or("");
        let decoded = percent_encoding::percent_decode_str(plain)
            .decode_utf8()?
            .replace('\\', "/");
        if decoded.contains(':') || decoded.starts_with('/') || decoded.contains('\0') {
            return Ok(None);
        }
        let mut parts: Vec<_> = base.split('/').collect();
        parts.pop();
        for part in decoded.split('/') {
            match part {
                "" | "." => {}
                ".." => {
                    if parts.pop().is_none() {
                        return Err("Attachment escapes the export folder".into());
                    }
                }
                _ => parts.push(part),
            }
        }
        let candidate = [
            self.paths.get(&folded(&parts.join("/"))),
            self.paths.get(&folded(&decoded)),
            self.short.get(&folded(basename(&decoded))),
        ]
        .into_iter()
        .flatten()
        .next();
        candidate
            .map(|c| {
                c.as_deref()
                    .ok_or_else(|| format!("Ambiguous media reference: {raw}").into())
            })
            .transpose()
    }
}
#[derive(Default)]
struct Html(RefCell<Vec<(String, bool)>>);
impl TokenSink for Html {
    type Handle = ();
    fn process_token(&self, token: Token, _: u64) -> TokenSinkResult<()> {
        if let Token::TagToken(tag) = token {
            if tag.kind == StartTag {
                for attr in tag.attrs {
                    let (name, key) = (tag.name.as_ref(), attr.name.local.as_ref());
                    if matches!(
                        (name, key),
                        ("img" | "video" | "audio" | "source" | "embed", "src")
                            | ("object", "data")
                            | ("a", "href")
                            | ("video", "poster")
                    ) {
                        self.0
                            .borrow_mut()
                            .push((attr.value.to_string(), name != "a"));
                    }
                }
            }
        }
        TokenSinkResult::Continue
    }
}
fn html_links(text: &str) -> Vec<(String, bool)> {
    let input = BufferQueue::default();
    input.push_back(text.into());
    let tokenizer = Tokenizer::new(Html::default(), Default::default());
    let _ = tokenizer.feed(&input);
    tokenizer.end();
    tokenizer.sink.0.into_inner()
}
static MARKDOWN: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"!?\[\[([^\]|\n]+)(?:\|[^\]\n]*)?\]\]|!?\[[^\]\n]*\]\((<[^>\n]*>|[^)\n]+)\)"#)
        .unwrap()
});

fn identifiers(item: &Value) -> Vec<&str> {
    if let Some(s) = item.as_str() {
        return vec![s];
    }
    [
        "path",
        "Path",
        "relativePath",
        "filePath",
        "FilePath",
        "filename",
        "Filename",
        "fileName",
        "FileName",
        "md5",
        "identifier",
        "uuid",
        "id",
        "Id",
        "Name",
        "name",
    ]
    .iter()
    .filter_map(|k| item[k].as_str())
    .collect()
}
fn data_uri(raw: &str) -> Result<(String, String)> {
    let (meta, b64) = raw.split_once(',').ok_or("Invalid embedded file")?;
    if !meta.ends_with(";base64") {
        return Err("Expected a base64 data URL".into());
    }
    let ext = meta
        .split(';')
        .next()
        .and_then(|m| m.rsplit_once('/'))
        .map_or("bin", |p| p.1);
    Ok((
        format!("Attachment.{ext}"),
        b64.split_ascii_whitespace().collect(),
    ))
}
struct Resources<'a> {
    domain: Domain,
    index: Index,
    media: &'a Value,
    files: &'a mut Value,
    needed: BTreeSet<String>,
    keys: HashMap<String, String>,
    plan: bool,
}
impl Resources<'_> {
    fn link(
        &mut self,
        base: &str,
        refs: &[&str],
        required: bool,
        preferred: Option<&str>,
    ) -> Result<Option<String>> {
        let mut found = None;
        for raw in refs {
            if raw.starts_with("data:") {
                let (name, data) = data_uri(raw)?;
                let key = self.attach(&data)?;
                return Ok(Some(format!(
                    "[{}](haru-file:{key})",
                    safe(preferred.unwrap_or(&name))
                )));
            }
            if let Some(path) = self.index.find(base, raw)? {
                found = Some(path.to_owned());
                break;
            }
        }
        let Some(path) = found else {
            if required {
                return Err(format!(
                    "Missing media {}. Choose the extracted export folder with its original files.",
                    refs.first().unwrap_or(&"reference")
                )
                .into());
            }
            return Ok(None);
        };
        self.needed.insert(path.clone());
        let key = if self.plan {
            String::new()
        } else if let Some(key) = self.keys.get(&path) {
            key.clone()
        } else {
            let data = self.media[&path]
                .as_str()
                .ok_or("Referenced file was not supplied")?;
            let key = self.attach(data)?;
            self.keys.insert(path.clone(), key.clone());
            key
        };
        let name = safe(preferred.filter(|s| s.contains('.')).unwrap_or(&path));
        Ok(Some(format!("[{name}](haru-file:{key})")))
    }
    fn attach(&mut self, b64: &str) -> Result<String> {
        if self.plan {
            return Ok(String::new());
        }
        let data = haru_replica::decode(b64)?;
        let key = crate::media::file_key(self.domain, &data)?;
        self.files[&key] = json!(b64);
        Ok(key)
    }
    fn apply(&mut self, row: &mut Value) -> Result<()> {
        let base = row["relative"].as_str().unwrap_or("");
        let original = row["body"].as_str().ok_or("Missing body")?;
        let mut links = Vec::new();
        let mut text = if row["html"] == true {
            for (raw, required) in html_links(original) {
                if raw.starts_with("https:")
                    || raw.starts_with("http:")
                    || raw.starts_with("//")
                    || raw.starts_with('#')
                {
                    continue;
                }
                if let Some(link) = self.link(base, &[&raw], required, None)? {
                    links.push(link)
                }
            }
            html2text::from_read(original.as_bytes(), 120)?
        } else {
            let mut out = String::new();
            let mut fence = None;
            for line in original.split_inclusive('\n') {
                let trimmed = line.trim_start();
                if trimmed.starts_with("```") || trimmed.starts_with("~~~") {
                    let marker = &trimmed[..3];
                    if fence == Some(marker) {
                        fence = None
                    } else if fence.is_none() {
                        fence = Some(marker)
                    }
                    out.push_str(line);
                    continue;
                }
                if fence.is_some() {
                    out.push_str(line);
                    continue;
                }
                let mut pos = 0;
                for cap in MARKDOWN.captures_iter(line) {
                    let full = cap.get(0).unwrap();
                    let target = cap
                        .get(1)
                        .or_else(|| cap.get(2))
                        .unwrap()
                        .as_str()
                        .trim()
                        .trim_matches(['<', '>']);
                    if target.contains(':') && !target.starts_with("data:") {
                        continue;
                    }
                    let required = full.as_str().starts_with('!')
                        && !target.ends_with(".md")
                        && !target.starts_with("//")
                        && basename(target).contains('.');
                    if let Some(link) = self.link(base, &[target], required, None)? {
                        out.push_str(&line[pos..full.start()]);
                        out.push_str(&link);
                        pos = full.end();
                    }
                }
                out.push_str(&line[pos..]);
            }
            out
        };
        if let Some(items) = row["resources"].as_array() {
            for item in items {
                let refs = identifiers(item);
                let preferred = [
                    "fileName", "filename", "FileName", "Filename", "name", "Name",
                ]
                .iter()
                .find_map(|k| item[*k].as_str());
                if let Some(data) = ["base64", "Base64", "Data", "data"]
                    .iter()
                    .find_map(|k| item[*k].as_str())
                {
                    let key = self.attach(&data.split_ascii_whitespace().collect::<String>())?;
                    links.push(format!(
                        "[{}](haru-file:{key})",
                        safe(preferred.unwrap_or("Attachment"))
                    ));
                } else if let Some(link) = self.link(base, &refs, true, preferred)? {
                    links.push(link)
                }
            }
        }
        for link in links {
            if !text.contains(&link) {
                text.push_str("\n\n");
                text.push_str(&link)
            }
        }
        row["body"] = json!(text);
        row["html"] = json!(false);
        Ok(())
    }
}
pub(crate) fn apply(
    domain: Domain,
    rows: &mut [Value],
    v: &Value,
    files: &mut Value,
    plan: bool,
) -> Result<BTreeSet<String>> {
    let mut index = Index::default();
    if let Some(names) = v["names"].as_array() {
        for path in names {
            index.add(path.as_str().ok_or("Invalid export path")?)
        }
    }
    let mut resources = Resources {
        domain,
        index,
        media: &v["media"],
        files,
        needed: BTreeSet::new(),
        keys: HashMap::new(),
        plan,
    };
    for row in rows {
        if row["relative"].is_string() || row["resources"].is_array() {
            resources.apply(row)?
        }
    }
    Ok(resources.needed)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Store, plan_import};
    fn input(rows: Value) -> Value {
        json!({"now":100.0,"data":rows.to_string(),"names":["photos/ab123.jpg","assets/하루 clip.mp4","unused.pdf"],"media":{"photos/ab123.jpg":"AAH/","assets/하루 clip.mp4":"BAUG"}})
    }
    #[test]
    fn json_media_roundtrip() -> Result<()> {
        let entries = json!({"entries":[{"creationDate":"2001-01-01T00:00:00Z","text":"Day One","photos":[{"md5":"ab123","filename":"snow.jpg"}]},{"Date":"2001-01-02T00:00:00Z","Text":"Diarium","Attachments":[{"FileName":"하루 clip.mp4"}]}]});
        let mut v = input(json!([{"format":"journalJSON","body":entries.to_string()}]));
        let domain = Domain::Journal;
        let planned = plan_import(domain, &v)?;
        assert_eq!(
            planned["names"],
            json!(["assets/하루 clip.mp4", "photos/ab123.jpg"])
        );
        let mut db = Store::open(":memory:", domain)?;
        let rows = db.capture(&v)?;
        for (row, name, encoded) in [
            (&rows[0], "snow.jpg", "AAH/"),
            (&rows[1], "하루 clip.mp4", "BAUG"),
        ] {
            let text = row["body"].as_str().unwrap();
            assert!(text.contains(name));
            let key = crate::media::references(text).next().unwrap();
            assert_eq!(db.file(key)?, encoded);
        }
        v["media"]["assets/하루 clip.mp4"] = Value::Null;
        assert!(db.capture(&v).is_err());
        assert_eq!(db.rows()?.len(), 2);
        Ok(())
    }
    #[test]
    fn markdown_html_and_inline() -> Result<()> {
        let rows = json!([
            {"id":"one","relative":"notes/one.md","title":"one","body":"![[ab123.jpg|200]]\n![clip](../assets/하루%20clip.mp4)\n```\n![[missing.png]]\n```"},
            {"id":"two","relative":"two.html","title":"two","html":true,"body":"<p>second</p><video src='assets/하루%20clip.mp4'></video><img src='data:image/png;base64,AAH/'><a href='https://example.org'>web</a>"}
        ]);
        let mut db = Store::open(":memory:", Domain::Notes)?;
        let saved = db.capture(&input(rows))?;
        for row in saved {
            let body = row["body"].as_str().unwrap();
            assert_eq!(crate::media::references(body).count(), 2, "{body}");
        }
        Ok(())
    }
    #[test]
    fn restricted_resolution() {
        let mut index = Index::default();
        index.add("A/pic.jpg");
        index.add("B/pic.jpg");
        assert!(index.find("doc.md", "pic.jpg").is_err());
        assert_eq!(
            index.find("A/doc.md", "pic.jpg").unwrap(),
            Some("A/pic.jpg")
        );
        assert!(index.find("A/doc.md", "%2e%2e/../B/pic.jpg").is_err());
        assert_eq!(index.find("doc.md", "file:///A/pic.jpg").unwrap(), None);
        assert_eq!(
            index.find("doc.md", "https://host/A/pic.jpg").unwrap(),
            None
        );
    }
}
