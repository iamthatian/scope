//! Resolve only paths enumerated by the system folder picker. Document strings
//! are never used as filesystem paths, and remote links never trigger a fetch.
use haru_model::{Domain, Result};
use haru_text::filename as folded;
use lol_html::{element, html_content::ContentType, rewrite_str, RewriteStrSettings};
use serde_json::{json, Value};
use std::collections::{BTreeSet, HashMap};

fn basename(name: &str) -> &str {
    name.rsplit('/').next().unwrap_or(name)
}
fn stem(name: &str) -> &str {
    name.rsplit_once('.').map_or(name, |p| p.0)
}
pub(crate) fn safe(name: &str) -> String {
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
// Substitute short markers before text conversion so wrapping and HTML escaping
// cannot damage attachment keys. Never use a source-controlled marker.
pub(crate) fn render_html(
    html: &str,
    mut resolve: impl FnMut(&str, bool) -> Result<Option<String>>,
) -> Result<String> {
    let prefix = uuid::Uuid::new_v4().simple().to_string();
    let mut links = Vec::new();
    let mut failure = None;
    let marked = rewrite_str(
        html,
        RewriteStrSettings::new().append_element_content_handler(element!(
            "en-media,img,video,audio,source,embed,object,a",
            |el| {
                let name = el.tag_name();
                let mut markers = String::new();
                for attr in el.attributes() {
                    let hash = match (name.as_str(), attr.name().as_str()) {
                        ("en-media", "hash") => true,
                        ("img" | "video" | "audio" | "source" | "embed", "src")
                        | ("object", "data")
                        | ("a", "href")
                        | ("video", "poster") => false,
                        _ => continue,
                    };
                    let raw = attr.value();
                    let decoded = html_escape::decode_html_entities(&raw);
                    let target = if hash {
                        format!("en-media:{decoded}").into()
                    } else {
                        decoded
                    };
                    if target.starts_with('#')
                        || target.starts_with("//")
                        || target.starts_with("https:")
                        || target.starts_with("http:")
                    {
                        continue;
                    }
                    match resolve(&target, name != "a") {
                        Ok(Some(link)) => {
                            markers.push_str(&format!(" {prefix}{}X ", links.len()));
                            links.push(link);
                        }
                        Ok(None) => (),
                        Err(err) => {
                            failure = Some(err);
                            return Err("Media resolution failed".into());
                        }
                    }
                }
                if !markers.is_empty() {
                    el.before(&markers, ContentType::Text);
                    el.remove_and_keep_content();
                }
                Ok(())
            }
        )),
    );
    if let Some(err) = failure {
        return Err(err);
    }
    let marked = marked.map_err(haru_model::Error::import)?;
    let text = html2text::from_read(marked.as_bytes(), 10000).map_err(haru_model::Error::import)?;
    let mut out = String::new();
    let mut parts = text.split(&prefix);
    out.push_str(parts.next().unwrap_or(""));
    let mut seen = vec![false; links.len()];
    for part in parts {
        let (n, tail) = part.split_once('X').ok_or("Malformed media marker")?;
        let i = n.parse::<usize>()?;
        out.push_str(links.get(i).ok_or("Unknown media marker")?);
        seen[i] = true;
        out.push_str(tail);
    }
    if seen.contains(&false) {
        return Err("HTML conversion dropped an attachment".into());
    }
    Ok(out)
}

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
pub(crate) fn fallback(raw: &str) -> Option<String> {
    let mime = raw.parse::<mime::Mime>().ok()?;
    let kind = mime.essence_str();
    let ext = match kind {
        "image/jpeg" => "jpg",
        "audio/mpeg" => "mp3",
        "video/mp4" => "mp4",
        _ => mime_guess::get_mime_extensions_str(kind)?.first()?,
    };
    Some(format!("Attachment.{ext}"))
}
fn data_uri(raw: &str) -> Result<(String, String)> {
    let url = data_url::DataUrl::process(raw).map_err(|_| "Invalid embedded file")?;
    if !raw
        .split_once(',')
        .and_then(|(meta, _)| meta.rsplit_once(';'))
        .is_some_and(|(_, enc)| enc.trim().eq_ignore_ascii_case("base64"))
    {
        return Err("Expected a base64 data URL".into());
    }
    let mut bytes = Vec::new();
    let fragment = url
        .decode(|part| {
            if part.len() > haru_text::MAX_FILE_BYTES - bytes.len() {
                return Err(());
            }
            bytes.extend_from_slice(part);
            Ok(())
        })
        .map_err(|_| "Invalid or oversized embedded file")?;
    if fragment.is_some() {
        return Err("Unexpected embedded file fragment".into());
    }
    let mime = url.mime_type();
    let name = fallback(&format!("{}/{}", mime.type_, mime.subtype))
        .unwrap_or_else(|| "Attachment.bin".into());
    Ok((name, haru_replica::encode(&bytes)))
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
            if raw
                .get(..5)
                .is_some_and(|s| s.eq_ignore_ascii_case("data:"))
            {
                let (name, data) = data_uri(raw)?;
                let key = self.attach(&data)?;
                return Ok(Some(haru_model::markdown::attachment(
                    &safe(preferred.unwrap_or(&name)),
                    &key,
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
        Ok(Some(haru_model::markdown::attachment(&name, &key)))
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
            render_html(original, |raw, required| {
                self.link(base, &[raw], required, None)
            })?
        } else {
            haru_model::markdown::rewrite(original, |link| {
                let target = link.target.trim();
                if target.contains(':') && !target.starts_with("data:") {
                    return Ok(None);
                }
                let required = link.image
                    && !target.ends_with(".md")
                    && !target.starts_with("//")
                    && basename(target).contains('.');
                self.link(base, &[target], required, None)
            })?
        };
        if let Some(paths) = row["sidecars"].as_array() {
            for path in paths {
                let encoded = percent_encoding::utf8_percent_encode(
                    path.as_str().ok_or("Invalid sidecar")?,
                    percent_encoding::NON_ALPHANUMERIC,
                )
                .to_string();
                if let Some(link) = self.link("", &[&encoded], true, None)? {
                    links.push(link)
                }
            }
        }
        if let Some(items) = row["resources"].as_array() {
            for item in items {
                let mut refs = identifiers(item);
                let digest = item["md5"]
                    .as_str()
                    .filter(|h| h.len() == 32 && h.bytes().all(|c| c.is_ascii_hexdigit()));
                if let Some(hash) = digest {
                    refs.insert(0, hash)
                }
                let mut resolved = None;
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
                    resolved = Some(haru_model::markdown::attachment(
                        &safe(preferred.unwrap_or("Attachment")),
                        &key,
                    ));
                } else if let Some(link) = self.link(base, &refs, true, preferred)? {
                    resolved = Some(link)
                }
                if let Some(link) = resolved {
                    if let Some(hash) = digest.filter(|_| !self.plan) {
                        let attachment = haru_model::markdown::links(&link)
                            .next()
                            .ok_or("Invalid media link")?;
                        let key = attachment.file_key().ok_or("Invalid media link")?;
                        let bytes =
                            haru_replica::decode(self.files[key].as_str().ok_or("Missing media")?)?;
                        if !format!("{:x}", md5::compute(bytes)).eq_ignore_ascii_case(hash) {
                            return Err("Day One attachment checksum mismatch".into());
                        }
                    }
                    let mut placed = false;
                    if let Some(id) = item["identifier"].as_str().filter(|s| !s.is_empty()) {
                        for prefix in [
                            "//", "/photo/", "/video/", "/audio/", "/file/", "/pdf/", "/",
                        ] {
                            let token = format!("![](dayone-moment:{prefix}{id})");
                            if text.contains(&token) {
                                text = text.replace(&token, &link);
                                placed = true;
                            }
                        }
                    }
                    if !placed {
                        links.push(link)
                    }
                }
            }
            if text.contains("![](dayone-moment:") {
                return Err("Missing Day One inline media".into());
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
// The export associates sidecars by local timestamp, without a document ID.
// Never assign a file to multiple entries just because their dates are close.
fn assign_sidecars(rows: &mut [Value], index: &Index) -> Result<()> {
    let mut by_second = HashMap::<String, Vec<usize>>::new();
    for (i, row) in rows.iter_mut().enumerate() {
        if let Some(obj) = row.as_object_mut() {
            obj.remove("sidecars");
        }
        if let Some(folder) = row["diarium"].as_str() {
            let base = row["relative"].as_str().unwrap_or("");
            let parent = base.rsplit_once('/').map_or("", |(p, _)| p);
            by_second
                .entry(folded(format!("{parent}/{folder}").trim_start_matches('/')))
                .or_default()
                .push(i);
        }
    }
    if by_second.is_empty() {
        return Ok(());
    }
    let mut assigned = HashMap::<usize, Vec<&str>>::new();
    for (name, path) in &index.paths {
        let Some((folder, _)) = name.rsplit_once('/') else {
            continue;
        };
        let Some((second, ms)) = folder.split_at_checked(folder.len().saturating_sub(3)) else {
            continue;
        };
        if ms.len() != 3 || !ms.bytes().all(|c| c.is_ascii_digit()) {
            continue;
        }
        let Some(candidates) = by_second.get(second) else {
            continue;
        };
        let [i] = candidates.as_slice() else {
            return Err("Multiple Diarium entries match the same media folder".into());
        };
        assigned
            .entry(*i)
            .or_default()
            .push(path.as_deref().ok_or("Ambiguous Diarium file")?);
    }
    for (i, mut paths) in assigned {
        paths.sort_unstable();
        rows[i]["sidecars"] = json!(paths);
    }
    Ok(())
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
    assign_sidecars(rows, &index)?;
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
    use crate::{plan_import, Store};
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
    fn html_entities_and_data() -> Result<()> {
        let text = render_html(
            r#"<script>"<img src='ignore'>"</script><!-- <img src='ignore'> --><a title='a>b' href='a&amp;b'>label</a>"#,
            |path, required| {
                assert_eq!(path, "a&b");
                assert!(!required);
                Ok(Some("attached".into()))
            },
        )?;
        assert!(text.contains("attached") && text.contains("label"));
        assert_eq!(
            data_uri("data:image/jpeg;charset=utf-8;BASE64,AAH%2F")?,
            ("Attachment.jpg".into(), "AAH/".into())
        );
        assert!(data_uri("data:text/plain,hello").is_err());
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
