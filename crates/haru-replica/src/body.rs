use haru_model::{
    lists::{Block, Outline},
    Result,
};
use loro::{LoroText, TextDelta, ToJson};
use serde_json::{json, Value};
use std::collections::BTreeMap;

const ANCHOR: char = '\u{fffc}';
const FILE_BREAK: &str = r#"{"fileBreak":true}"#;
pub const STYLES: [&str; 3] = ["haru.item", "haru.indent", "haru.checked"];
type Attributes = [String; 3];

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
pub fn project(text: &LoroText) -> Result<String> {
    let raw = text.to_string();
    let edges = crate::inline::Runs::read(text).boundaries();
    if edges.is_empty() && !raw.contains(ANCHOR) {
        return Ok(raw);
    }
    let mut attrs = anchors(text);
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
    let mut pos = 0;
    for line in raw.split('\n') {
        if pos > 0 {
            if let Some(s) = edges.get(&(pos - 1)) {
                out.push_str(s)
            }
            out.push('\n')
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
                out.push_str(s)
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
                } else {
                    let mut item = decode(data)?;
                    out.push_str(&outline.advance(&mut item));
                }
            } else {
                previous_anchor = false;
                out.push(c)
            }
            pos += 1;
        }
        pos += 1;
    }
    if let Some(s) = edges.get(&(pos - 1)) {
        out.push_str(s)
    }
    Ok(out)
}

pub fn edit(text: &LoroText, body: &str) -> Result<()> {
    let mut plain = String::new();
    let mut runs = crate::inline::Runs::default();
    let mut desired = BTreeMap::new();
    let mut outline = Outline::default();
    let mut pos = 0;
    let mut fence = haru_model::writing::Fence::default();
    for (i, line) in body.split('\n').enumerate() {
        let code = fence.code(line);
        if i > 0 {
            // A standalone file owns its separator. Replacing the file with a
            // paragraph inserts a fresh LF, so a concurrent removal of the
            // file line cannot join the new paragraph to the preceding one.
            if !code
                && line.starts_with('[')
                && line.contains("](haru-file:u1-")
                && line.ends_with(')')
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
        if code {
            plain.push_str(content);
            pos += content.chars().count()
        } else {
            pos += runs.append(content, pos, &mut plain)
        }
    }
    text.update(&plain, Default::default())
        .map_err(|_| "Text diff timed out")?;
    runs.write(text)?;
    if !plain.contains(ANCHOR) {
        return Ok(());
    }
    let current = anchors(text);
    for (&i, old) in &current {
        if !desired.contains_key(&i) {
            for (key, value) in STYLES.iter().zip(old) {
                if !value.is_empty() {
                    text.unmark(i..i + 1, key)?;
                }
            }
        }
    }
    for (i, attrs) in desired {
        for (j, key) in STYLES.iter().enumerate() {
            if current.get(&i).map(|v| v[j].as_str()).unwrap_or("") != attrs[j] {
                if attrs[j].is_empty() {
                    text.unmark(i..i + 1, key)?;
                } else {
                    text.mark(i..i + 1, key, attrs[j].as_str())?;
                }
            }
        }
    }
    Ok(())
}
