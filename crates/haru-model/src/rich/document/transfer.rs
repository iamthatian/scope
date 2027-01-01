//! Clipboard projections share the persisted block schema and Markdown writer.
//! Only the attachment records differ: clipboard bytes are optional and local.
use super::{Block, Content, Kind, Object, Run, Table};
use crate::Result;
use serde_json::{json, Value};
use std::collections::BTreeMap;

struct Fragment {
    row: Value,
    runs: Vec<Run>,
    media: BTreeMap<usize, Value>,
}

impl Fragment {
    fn read(mut input: Value) -> Result<Self> {
        let fields = input.as_object_mut().ok_or("Expected a fragment")?;
        if fields.len() != 2 {
            return Err("Invalid fragment fields".into());
        }
        let blocks = fields.remove("richBlocks").ok_or("Missing blocks")?;
        let body: String = blocks
            .as_array()
            .ok_or("Missing blocks")?
            .iter()
            .filter_map(|b| b["text"].as_str())
            .collect();
        let mut row = json!({"richVersion":2,"body":body,"embeds":[]});
        row["richBlocks"] = blocks;
        let mut media = BTreeMap::new();
        let mut size = 0;
        let placements = input["embeds"].as_array_mut().ok_or("Missing media")?;
        for item in placements {
            let at = item["offset"].as_u64().ok_or("Missing placement")? as usize;
            let id = crate::field(item, "embedID")?;
            let key = crate::field(item, "mediaKey")?;
            let title = crate::field(item, "title")?;
            crate::field(item, "kindRaw")?;
            if !item["displayFraction"].is_number()
                || !(item["data"].is_null() || item["data"].is_string())
                || id.is_empty()
                || media.last_key_value().is_some_and(|(&prev, _)| prev >= at)
            {
                return Err("Invalid placement".into());
            }
            if let Some(data) = item["data"].as_str() {
                let content = data.trim_end_matches('=');
                let padding = data.len() - content.len();
                if data.len() % 4 != 0 || padding > 2 {
                    return Err("Invalid attachment padding".into());
                }
                let bytes = data.len() / 4 * 3 - padding;
                size += bytes;
                if bytes > 16 * 1024 * 1024
                    || size > 32 * 1024 * 1024
                    || !content
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'/'))
                {
                    return Err("Invalid attachment bytes".into());
                }
            }
            row["embeds"]
                .as_array_mut()
                .unwrap()
                .push(json!({"offset":at,"id":id}));
            if crate::attachments::parse_entity_embed(id).is_none()
                && !key.is_empty()
                && key
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
            {
                row["attachments"][id] = json!({"name":title,"key":key});
            }
            media.insert(at, item.take());
        }
        let runs = super::runs(&row)?;
        Ok(Self { row, media, runs })
    }
}

pub fn validate_fragment(input: Value) -> bool {
    Fragment::read(input).is_ok()
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

fn image_data(item: &Value) -> Option<String> {
    if item["kindRaw"] != "image" {
        return None;
    }
    let data = item["data"].as_str()?;
    let mime = if data.starts_with("iVBORw") {
        "image/png"
    } else if data.starts_with("/9j/") {
        "image/jpeg"
    } else if data.starts_with("R0lGOD") {
        "image/gif"
    } else if data.starts_with("UklGR") && data.get(11..16) == Some("XRUJQ") {
        "image/webp"
    } else {
        return None;
    };
    Some(format!("data:{mime};base64,{data}"))
}

#[derive(Default)]
struct Output {
    plain: String,
    html: String,
}

fn wrapped(mut s: String, marks: &BTreeMap<&str, &str>) -> String {
    for (kind, tag) in [
        ("code", "code"),
        ("bold", "strong"),
        ("italic", "em"),
        ("strike", "s"),
        ("underline", "u"),
        ("highlight", "mark"),
    ] {
        if marks.contains_key(kind) {
            s = format!("<{tag}>{s}</{tag}>")
        }
    }
    if let Some(tag @ ("sub" | "sup")) = marks.get("html").copied() {
        s = format!("<{tag}>{s}</{tag}>");
    }
    if let Some(url) = marks
        .get("url")
        .filter(|url| crate::clipboard::is_safe_url(url))
    {
        s = format!("<a href=\"{}\">{s}</a>", escape(url))
    }
    s
}

// Sweep sorted boundaries once. Splitting at every event also handles crossing
// inline styles without generating mismatched HTML tags.
fn inline(
    text: &str,
    marks: &[Run],
    objects: &[Object],
    base: usize,
    media: &BTreeMap<usize, Value>,
) -> Output {
    let mut out = Output::default();
    let units: Vec<_> = text.encode_utf16().collect();
    let mut edges = BTreeMap::<usize, Vec<(bool, &Run)>>::new();
    for mark in marks {
        edges.entry(mark.start).or_default().push((true, mark));
        edges
            .entry(mark.start + mark.length)
            .or_default()
            .push((false, mark));
    }
    for object in objects {
        edges.entry(object.offset).or_default();
        edges.entry(object.offset + 1).or_default();
    }
    edges.entry(units.len()).or_default();
    let mut active = BTreeMap::<&str, &str>::new();
    let mut start = 0;
    let mut next = objects.iter().peekable();
    for (end, changes) in edges {
        let end = end.min(units.len());
        if start < end {
            if let Some(obj) = next.next_if(|o| o.offset == start) {
                match &obj.content {
                    Content::Table { table } => {
                        let grid = table_output(table);
                        out.html += &grid.html;
                        out.plain += &grid.plain;
                    }
                    Content::Media { .. } => {
                        let item = &media[&(base + start)];
                        let title = item["title"].as_str().unwrap_or_default();
                        out.plain += title;
                        if let Some(src) = image_data(item) {
                            out.html += &format!("<img src=\"{src}\" alt=\"{}\">", escape(title));
                        } else {
                            out.html += &escape(title)
                        }
                    }
                    Content::Image { source } => {
                        out.plain += source;
                        if let Some(url) = active
                            .get("image")
                            .filter(|url| crate::clipboard::is_safe_url(url))
                        {
                            out.html += &format!(
                                "<img src=\"{}\" alt=\"{}\">",
                                escape(url),
                                escape(source)
                            );
                        } else {
                            out.html += &escape(source)
                        }
                    }
                    Content::Diagram { source } | Content::Equation { source } => {
                        out.plain += source;
                        if let Some(lang) = active.get("fence") {
                            out.html += &format!(
                                "<pre><code class=\"language-{}\">{}</code></pre>",
                                escape(lang),
                                escape(source)
                            );
                        } else {
                            out.html += &format!("<span class=\"math\">{}</span>", escape(source))
                        }
                    }
                }
            } else {
                let value = String::from_utf16_lossy(&units[start..end]).replace('\u{fffc}', "");
                out.plain += &value;
                out.html += &wrapped(escape(&value).replace(['\n', '\u{2028}'], "<br>"), &active);
            }
        }
        for (_, m) in changes.iter().filter(|(on, _)| !*on) {
            active.remove(m.kind.as_str());
        }
        for (_, m) in changes.iter().filter(|(on, _)| *on) {
            active.insert(m.kind.as_str(), m.value.as_str());
        }
        start = end;
    }
    out
}

fn table_output(t: &Table) -> Output {
    let mut out = Output::default();
    let empty = BTreeMap::new();
    out.html += "<table><thead>";
    for (i, row) in std::iter::once(&t.header).chain(&t.rows).enumerate() {
        let tag = if i == 0 { "th" } else { "td" };
        if i > 0 {
            out.plain.push('\n')
        }
        out.html += "<tr>";
        for (j, c) in row.cells.iter().enumerate() {
            let cell = inline(&c.text, &c.runs, &[], 0, &empty);
            if j > 0 {
                out.plain.push('\t')
            }
            out.plain += &cell.plain.replace(['\t', '\n', '\r'], " ");
            let attr = match t.alignments[j].as_str() {
                "c" => " align=\"center\"",
                "r" => " align=\"right\"",
                _ => "",
            };
            out.html += &format!("<{tag}{attr}>{}</{tag}>", cell.html)
        }
        out.html += "</tr>";
        if i == 0 {
            out.html += "</thead><tbody>"
        }
    }
    out.html += "</tbody></table>";
    out
}

pub fn export_fragment(input: Value) -> Result<Value> {
    let Fragment {
        mut row,
        media,
        runs,
    } = Fragment::read(input)?;
    let labels = media
        .values()
        .map(|item| {
            (
                item["embedID"].as_str().unwrap(),
                item["title"].as_str().unwrap(),
            )
        })
        .collect();
    let projected = super::super::export_validated(&row, &runs);
    let markdown = crate::attachments::export_markdown_with_labels(&projected, &labels)
        .replace('\u{fffc}', "");
    let blocks: Vec<Block> = serde_json::from_value(row["richBlocks"].take())?;
    let mut out = Output::default();
    let mut base = 0;
    let mut code = None;
    let mut tsv = None;
    for b in &blocks {
        let text = b.text.strip_suffix('\n').unwrap_or(&b.text);
        let mark = |key: &str| {
            b.marks
                .iter()
                .find(|m| m.kind == key && m.start == 0)
                .map(|m| m.value.as_str())
        };
        let lang = mark("fence").filter(|_| b.kind == Kind::Code && b.objects.is_empty());
        if code != lang && code.is_some() {
            out.html += "</code></pre>";
        }
        if let Some(language) = lang {
            if code == lang {
                out.html.push('\n')
            } else {
                let attr = if language.is_empty() {
                    String::new()
                } else {
                    format!(" class=\"language-{}\"", escape(language))
                };
                out.html += &format!("<pre><code{attr}>");
            }
            out.html += &escape(text);
            out.plain += text;
        } else {
            let part = inline(text, &b.marks, &b.objects, base, &media);
            out.plain += &part.plain;
            let s = part.html;
            match b.kind {
                Kind::Heading => {
                    let n = mark("heading")
                        .and_then(|v| v.parse::<u8>().ok())
                        .unwrap_or(1)
                        .clamp(1, 6);
                    out.html += &format!("<h{n}>{s}</h{n}>")
                }
                Kind::Quote => out.html += &format!("<blockquote><p>{s}</p></blockquote>"),
                Kind::Divider => out.html += "<hr>",
                Kind::Table => {
                    if blocks.len() == 1 {
                        tsv = Some(part.plain)
                    }
                    out.html += &s
                }
                Kind::List => {
                    let item = s.trim_start();
                    if let Some(label) =
                        ["• ", "- ", "* "].iter().find_map(|p| item.strip_prefix(p))
                    {
                        out.html += &format!("<ul><li>{label}</li></ul>")
                    } else if let Some((n, label)) = item
                        .split_once(". ")
                        .filter(|(n, _)| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
                    {
                        out.html += &format!("<ol start=\"{n}\"><li>{label}</li></ol>")
                    } else {
                        out.html += &format!("<ul><li>{item}</li></ul>")
                    }
                }
                _ if s.starts_with("<pre>") || s.is_empty() => out.html += &s,
                _ => out.html += &format!("<p>{s}</p>"),
            }
        }
        code = lang;
        if b.text.ends_with('\n') {
            out.plain.push('\n')
        }
        base += b.text.encode_utf16().count();
    }
    if code.is_some() {
        out.html += "</code></pre>"
    }
    Ok(json!({"markdown":markdown,"plain":out.plain,"html":out.html,"tsv":tsv}))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn native(md: &str) -> Value {
        let mut row = json!({"body":md});
        crate::rich::Fragment::from_row(&row)
            .unwrap()
            .write(&mut row);
        json!({"richBlocks":row["richBlocks"],"embeds":[]})
    }

    #[test]
    fn formats_share_inline_ranges_and_plain_labels() {
        let result =
            export_fragment(native("# 🌱 **Bold** & [link](https://example.org)")).unwrap();
        assert_eq!(result["plain"], "🌱 Bold & link");
        assert!(
            result["markdown"].as_str().unwrap().contains("**Bold**"),
            "{result}"
        );
        assert_eq!(
            result["html"],
            r#"<h1>🌱 <strong>Bold</strong> &amp; <a href="https://example.org">link</a></h1>"#
        );
    }

    #[test]
    fn typed_cells_are_plain_in_tsv_and_styled_in_html() {
        let result = export_fragment(native("| A | B |\n| --- | --- |\n| **hi** | 🌱 |")).unwrap();
        assert_eq!(result["tsv"], "A\tB\nhi\t🌱", "{result}");
        assert!(result["html"]
            .as_str()
            .unwrap()
            .contains("<td><strong>hi</strong></td>"));
        assert!(result["markdown"].as_str().unwrap().contains("**hi**"));
    }

    #[test]
    fn rejects_invalid_coordinates_and_mismatched_media() {
        assert!(!validate_fragment(json!([])));
        assert!(!validate_fragment(
            json!({"richBlocks":[], "embeds":[], "richRuns":[]})
        ));
        let mut input = native("**🌱**");
        input["richBlocks"][0]["marks"][0]["length"] = json!(1);
        assert!(!validate_fragment(input));
        let mut input = native("a\nb");
        input["richBlocks"][1]["id"] = input["richBlocks"][0]["id"].clone();
        assert!(!validate_fragment(input));
        let mut row = json!({"body":"🌱\u{fffc}","embeds":[{"offset":2,"id":"a"}]});
        crate::rich::set_runs(&mut row, vec![]);
        let mut input = json!({"richBlocks":row["richBlocks"],"embeds":[{"offset":2,"embedID":"a","mediaKey":"key","title":"p.png","kindRaw":"image","displayFraction":1.0,"data":"iVBORw=="}]});
        let result = export_fragment(input.clone()).unwrap();
        assert_eq!(result["plain"], "🌱p.png");
        assert_eq!(result["markdown"], "🌱[p.png](haru-file:key)");
        assert!(result["html"]
            .as_str()
            .unwrap()
            .contains("data:image/png;base64,iVBORw=="));
        input["embeds"][0]["mediaKey"] = json!("");
        assert_eq!(
            export_fragment(input.clone()).unwrap()["markdown"],
            "🌱p.png"
        );
        input["embeds"][0]["offset"] = json!(1);
        assert!(!validate_fragment(input));
    }
}
