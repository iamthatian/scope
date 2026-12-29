use haru_model::{
    lists::{Block, Outline},
    Result,
};
use loro::{LoroText, TextDelta, ToJson};
use serde_json::{json, Value};
use std::collections::BTreeMap;

const ANCHOR: char = '\u{fffc}';
const FILE_BREAK: &str = r#"{"fileBreak":true}"#;
pub const EMBED: &str = "haru.embed";
pub const STYLES: [&str; 3] = ["haru.item", "haru.indent", "haru.checked"];
type Attributes = [String; 3];

fn utf16_len(s: &str) -> usize {
    s.encode_utf16().count()
}
fn byte_at_utf16(s: &str, target: usize) -> Option<usize> {
    let mut seen = 0;
    for (byte, c) in s.char_indices() {
        if seen == target {
            return Some(byte);
        }
        seen += c.len_utf16();
        if seen > target {
            return None;
        }
    }
    (seen == target).then_some(s.len())
}

fn metadata(item: &Block) -> Attributes {
    [
        json!({"kind":item.kind,"start":item.start,"spelling":item.spelling}).to_string(),
        item.indent.clone(),
        item.checked.to_string(),
    ]
}
fn decode(data: &Attributes) -> Result<Block> {
    let v: Value = serde_json::from_str(&data[0])?;
    let item = Block {
        kind: v["kind"].as_str().ok_or("Missing item kind")?.into(),
        indent: data[1].clone(),
        start: v["start"].as_u64(),
        checked: data[2] == "true",
        spelling: v["spelling"].as_str().unwrap_or("").into(),
    };
    if !matches!(item.kind.as_str(), "ordered" | "bullet" | "check")
        || !item.indent.bytes().all(|c| matches!(c, b' ' | b'\t'))
        || item.spelling.contains(['\n', '\r'])
    {
        return Err("Invalid list attribute".into());
    }
    Ok(item)
}

// Loro's Rust text positions are Unicode scalars, independent of AppKit UTF-16.
fn anchors(text: &LoroText) -> BTreeMap<usize, Attributes> {
    let mut pos = 0;
    let mut result = BTreeMap::new();
    for delta in text.to_delta() {
        if let TextDelta::Insert { insert, attributes } = delta {
            if let Some(attrs) = attributes {
                let values = STYLES.map(|key| {
                    attrs
                        .get(key)
                        .and_then(|v| v.to_json_value().as_str().map(str::to_owned))
                        .unwrap_or_default()
                });
                if values.iter().any(|v| !v.is_empty()) {
                    for (i, c) in insert.chars().enumerate() {
                        if c == ANCHOR {
                            result.insert(pos + i, values.clone());
                        }
                    }
                }
            }
            pos += insert.chars().count();
        }
    }
    result
}
fn embed_anchors(text: &LoroText) -> BTreeMap<usize, String> {
    let mut pos = 0;
    let mut result = BTreeMap::new();
    for delta in text.to_delta() {
        if let TextDelta::Insert { insert, attributes } = delta {
            if let Some(attrs) = attributes {
                if let Some(id) = attrs
                    .get(EMBED)
                    .and_then(|v| v.to_json_value().as_str().map(str::to_owned))
                    .filter(|s| !s.is_empty())
                {
                    for (i, c) in insert.chars().enumerate() {
                        if c == ANCHOR {
                            result.insert(pos + i, id.clone());
                        }
                    }
                }
            }
            pos += insert.chars().count();
        }
    }
    result
}
pub fn project(text: &LoroText) -> Result<(String, Vec<Value>)> {
    let raw = text.to_string();
    let edges = crate::inline::Runs::read(text).boundaries();
    if edges.is_empty() && !raw.contains(ANCHOR) {
        return Ok((raw, Vec::new()));
    }
    let mut attrs = anchors(text);
    let embed_map = embed_anchors(text);
    let raw = if attrs.values().any(|v| v[0] == FILE_BREAK) {
        raw.chars()
            .enumerate()
            .map(|(i, c)| {
                if attrs.get(&i).is_some_and(|v| v[0] == FILE_BREAK) {
                    attrs.remove(&i);
                    '\n'
                } else {
                    c
                }
            })
            .collect()
    } else {
        raw
    };
    let mut outline = Outline::default();
    let mut out = String::new();
    let mut out_embeds = Vec::new();
    let mut utf16_pos = 0usize;
    let mut pos = 0;
    for line in raw.split('\n') {
        if pos > 0 {
            if let Some(s) = edges.get(&(pos - 1)) {
                out.push_str(s);
                utf16_pos += utf16_len(s);
            }
            out.push('\n');
            utf16_pos += 1;
        }
        if !attrs.contains_key(&pos) {
            outline.clear()
        }
        // Two offline peers can upgrade the same legacy prefix independently.
        // Adjacent marked anchors belong to one paragraph. Their replicated
        // order is deterministic, and the next local edit removes duplicates.
        let mut previous_anchor = false;
        for c in line.chars() {
            if let Some(s) = edges.get(&pos) {
                out.push_str(s);
                utf16_pos += utf16_len(s);
            }
            if let Some(data) = attrs.get(&pos).filter(|v| !v[0].is_empty()) {
                if previous_anchor {
                    pos += 1;
                    continue;
                }
                previous_anchor = true;
                let kind: Value = serde_json::from_str(&data[0])?;
                if let Some(marker) = kind["paragraph"].as_str() {
                    if haru_model::writing::prefix(marker) != Some(marker) {
                        return Err("Invalid paragraph".into());
                    }
                    outline.clear();
                    out.push_str(marker);
                    utf16_pos += utf16_len(marker);
                } else {
                    let mut item = decode(data)?;
                    let prefix = outline.advance(&mut item);
                    out.push_str(&prefix);
                    utf16_pos += utf16_len(&prefix);
                }
            } else if let Some(id) = embed_map.get(&pos) {
                previous_anchor = false;
                out.push(ANCHOR);
                out_embeds.push(json!({"offset": utf16_pos, "id": id}));
                utf16_pos += 1;
            } else {
                previous_anchor = false;
                out.push(c);
                utf16_pos += c.len_utf16();
            }
            pos += 1;
        }
        pos += 1;
    }
    if let Some(s) = edges.get(&(pos - 1)) {
        out.push_str(s);
    }
    Ok((out, out_embeds))
}

pub fn edit(text: &LoroText, body: &str, embeds: &[(usize, String)]) -> Result<()> {
    let mut embed_at_byte = BTreeMap::new();
    for (utf16_offset, id) in embeds {
        if let Some(byte) = byte_at_utf16(body, *utf16_offset) {
            if body[byte..].starts_with(ANCHOR) {
                embed_at_byte.insert(byte, id.as_str());
            }
        }
    }
    let mut plain = String::new();
    let mut runs = crate::inline::Runs::default();
    let mut desired = BTreeMap::new();
    let mut desired_embeds = BTreeMap::new();
    let mut outline = Outline::default();
    let mut pos = 0;
    let mut line_byte = 0;
    let mut fence = haru_model::markdown::fences(body);
    for (i, line) in body.split('\n').enumerate() {
        let code = fence.next().unwrap_or(false);
        if i > 0 {
            // A standalone file owns its separator. Replacing the file with a
            // paragraph inserts a fresh LF, so a concurrent removal of the
            // file line cannot join the new paragraph to the preceding one.
            if !code
                && line.starts_with('[')
                && line.contains("haru-file:")
                && haru_model::markdown::links(line).any(|link| {
                    link.range == (0..line.len())
                        && link.file_key().is_some()
                        && link.inline_prefix(line).is_some()
                })
            {
                desired.insert(pos, [FILE_BREAK.into(), String::new(), String::new()]);
                plain.push(ANCHOR);
            } else {
                plain.push('\n');
            }
            pos += 1
        }
        let content = if code {
            outline.clear();
            line
        } else if let Some(marker) = haru_model::writing::prefix(line) {
            outline.clear();
            desired.insert(
                pos,
                [
                    json!({"paragraph":marker}).to_string(),
                    String::new(),
                    String::new(),
                ],
            );
            plain.push(ANCHOR);
            pos += 1;
            &line[marker.len()..]
        } else if let Some((mut item, len)) = Block::parse(line) {
            outline.advance(&mut item);
            desired.insert(pos, metadata(&item));
            plain.push(ANCHOR);
            pos += 1;
            &line[len..]
        } else {
            outline.clear();
            line
        };
        let content_byte = line_byte + (line.len() - content.len());
        let mut line_embeds: Vec<Option<&str>> = Vec::new();
        if !embed_at_byte.is_empty() && content.contains(ANCHOR) {
            for (rel, c) in content.char_indices() {
                if c == ANCHOR {
                    line_embeds.push(embed_at_byte.get(&(content_byte + rel)).copied());
                }
            }
        }
        let plain_byte_start = plain.len();
        let plain_char_start = pos;
        if code {
            plain.push_str(content);
            pos += content.chars().count()
        } else {
            pos += runs.append(content, pos, &mut plain)
        }
        if !line_embeds.is_empty() {
            let mut iter = line_embeds.into_iter();
            for (idx, c) in plain[plain_byte_start..].chars().enumerate() {
                if c == ANCHOR {
                    if let Some(Some(id)) = iter.next() {
                        desired_embeds.insert(plain_char_start + idx, id.to_owned());
                    }
                }
            }
        }
        line_byte += line.len() + 1;
    }
    text.update(&plain, Default::default())
        .map_err(|_| "Text diff timed out")?;
    runs.write(text)?;
    let current = anchors(text);
    for (&i, old) in &current {
        if !desired.contains_key(&i) {
            for (key, value) in STYLES.iter().zip(old) {
                if !value.is_empty() {
                    text.unmark(i..i + 1, key)
                        .map_err(haru_model::Error::replica)?;
                }
            }
        }
    }
    for (i, attrs) in desired {
        for (j, key) in STYLES.iter().enumerate() {
            if current.get(&i).map(|v| v[j].as_str()).unwrap_or("") != attrs[j] {
                if attrs[j].is_empty() {
                    text.unmark(i..i + 1, key)
                        .map_err(haru_model::Error::replica)?;
                } else {
                    text.mark(i..i + 1, key, attrs[j].as_str())
                        .map_err(haru_model::Error::replica)?;
                }
            }
        }
    }
    write_embeds(text, desired_embeds)
}
fn write_embeds(text: &LoroText, desired_embeds: BTreeMap<usize, String>) -> Result<()> {
    let current_embeds = embed_anchors(text);
    for &i in current_embeds.keys() {
        if !desired_embeds.contains_key(&i) {
            text.unmark(i..i + 1, EMBED)
                .map_err(haru_model::Error::replica)?;
        }
    }
    for (i, id) in desired_embeds {
        if current_embeds.get(&i).map(String::as_str) != Some(id.as_str()) {
            text.mark(i..i + 1, EMBED, id.as_str())
                .map_err(haru_model::Error::replica)?;
        }
    }
    Ok(())
}

pub fn rich_embeds(text: &LoroText, row: &Value, positions: &[usize]) -> Result<()> {
    for (i, attrs) in anchors(text) {
        for (key, value) in STYLES.iter().zip(attrs) {
            if !value.is_empty() {
                text.unmark(i..i + 1, key)
                    .map_err(haru_model::Error::replica)?;
            }
        }
    }
    let mut next = BTreeMap::new();
    for (offset, id) in haru_model::attachments::embeds(row) {
        next.insert(*positions.get(offset).ok_or("Invalid embed")?, id);
    }
    write_embeds(text, next)
}
pub fn rich_project(text: &LoroText) -> (String, Vec<Value>) {
    let body = text.to_string();
    let mut ids = embed_anchors(text);
    let mut embeds = vec![];
    let mut offset = 0;
    for (i, c) in body.chars().enumerate() {
        if let Some(id) = ids.remove(&i) {
            embeds.push(json!({"offset":offset,"id":id}))
        }
        offset += c.len_utf16()
    }
    (body, embeds)
}
