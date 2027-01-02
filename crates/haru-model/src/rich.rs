//! Markdown interchange, historical decoding and V3 native projections.
use crate::Result;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;

mod extensions;
mod html;

pub const KINDS: [&str; 26] = [
    "section",
    "bold",
    "italic",
    "strike",
    "code",
    "url",
    "highlight",
    "underline",
    "heading",
    "quote",
    "fence",
    "math",
    "footnote",
    "term",
    "definition",
    "image",
    "wiki",
    "title",
    "headingAttrs",
    "rule",
    "tableHeader",
    "tableRow",
    "html",
    "payload",
    "blockId",
    "objectId",
];
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct Run {
    pub kind: String,
    pub start: usize,
    pub length: usize,
    pub value: String,
}

pub mod compat;
mod document;
pub(crate) use document::table_cells;
pub use document::{export_fragment, replica_runs, runs, set_runs, validate_fragment};

/// Import a historical projection or plain producer input into the writable
/// model. Never publish a partial conversion, even on malformed input.
pub fn upgrade_document(row: &mut Value) -> Result<()> {
    if row["richVersion"] == 3 {
        let doc: crate::editor_v3::DocumentV3 =
            serde_json::from_value(row["richDocumentV3"].clone())?;
        return crate::editor_v3::validate(&doc);
    }
    let mut candidate = row.clone();
    if candidate.get("richVersion").is_none() {
        if candidate.get("richBlocks").is_some() || candidate.get("richRuns").is_some() {
            return Err("Unversioned rich content".into());
        }
        set_runs(&mut candidate, Vec::new());
    }
    let original = runs(&candidate)?;
    let doc = crate::editor_v3::migrate_from_v2(&candidate["richBlocks"])?;
    let blocks = crate::editor_v3::v2::project_to_v2(&doc, crate::field(&candidate, "body")?)?
        .ok_or("Document has no lossless native projection")?;
    candidate["richBlocks"] = blocks;
    candidate["richVersion"] = json!(3);
    candidate["richDocumentV3"] = serde_json::to_value(doc)?;
    if runs(&candidate)? != original {
        return Err("Native projection would change historical marks or objects".into());
    }
    *row = candidate;
    Ok(())
}

/// Explicit whole-body replacement for plain-text producers. Match the unchanged
/// edges first, so inserting a line cannot steal another paragraph's identity.
pub fn replace_plain_text(row: &mut Value, body: &str) -> Result<()> {
    if row["body"] == body && row["richVersion"] == 3 {
        return Ok(());
    }
    let mut staged = row.clone();
    staged["body"] = json!(body);
    if body.contains('\u{fffc}') || !crate::attachments::embeds(row).is_empty() {
        return Err("Replacing embedded content requires a semantic document edit".into());
    }
    set_runs(&mut staged, vec![]);
    if let Some(old) = row["richBlocks"].as_array() {
        let new = staged["richBlocks"]
            .as_array_mut()
            .ok_or("Missing native blocks")?;
        let same = |a: &Value, b: &Value| {
            a["text"].as_str().map(|s| s.trim_end_matches('\n'))
                == b["text"].as_str().map(|s| s.trim_end_matches('\n'))
        };
        let mut left = 0;
        while left < old.len().min(new.len()) && same(&old[left], &new[left]) {
            new[left]["id"] = old[left]["id"].clone();
            left += 1;
        }
        let (mut a, mut b) = (old.len(), new.len());
        while a > left && b > left && same(&old[a - 1], &new[b - 1]) {
            a -= 1;
            b -= 1;
            new[b]["id"] = old[a]["id"].clone();
        }
        for index in left..b {
            new[index]["id"] = if index < a {
                old[index]["id"].clone()
            } else {
                json!(uuid::Uuid::new_v4().to_string())
            };
        }
    }
    upgrade_document(&mut staged)?;
    *row = staged;
    Ok(())
}

// Match TeX delimiters without changing byte or UTF-16 positions. The
// Markdown parser still decides whether the pair is inside a code span.
fn tex_delimiters(source: &str) -> std::borrow::Cow<'_, str> {
    if !source.contains(r"\(") && !source.contains(r"\[") {
        return source.into();
    }
    let mut out = std::borrow::Cow::Borrowed(source);
    let mut opening = None;
    let mut chars = source.char_indices();
    while let Some((i, c)) = chars.next() {
        if c != '\\' {
            continue;
        }
        let Some((_, next)) = chars.next() else { break };
        match next {
            '(' | '[' => opening = Some((i, if next == '(' { ')' } else { ']' })),
            ')' | ']' => {
                if let Some((start, close)) = opening.take() {
                    if next == close && start + 2 < i && !source[start + 2..i].contains('\u{fffc}')
                    {
                        let text = out.to_mut();
                        text.replace_range(start..start + 2, "$$");
                        text.replace_range(i..i + 2, "$$");
                    }
                }
            }
            _ => {}
        }
    }
    out
}

pub fn input(source: &str, offsets: &[u64]) -> Value {
    use pulldown_cmark::{CodeBlockKind, Event, Tag};
    if let Some(range) = crate::tex::standalone(source) {
        let start = source[..range.start].encode_utf16().count();
        let length = source[range].encode_utf16().count();
        return json!({"body":source, "offsets":offsets,
            "richRuns":[{"kind":"math","start":start,"length":length,"value":"tex"}]});
    }
    let units: Vec<_> = source.encode_utf16().collect();
    let mut replacements = BTreeMap::new();
    let mut marks = vec![];
    let mut utf = vec![0; source.len() + 1];
    let mut pos = 0;
    for (i, c) in source.char_indices() {
        utf[i] = pos;
        pos += c.len_utf16()
    }
    utf[source.len()] = pos;
    let mut replace = |a: usize, b: usize, v: &str| {
        if a < b && b <= units.len() && !units[a..b].contains(&0xfffc) {
            replacements.insert(a, (b, v.to_owned()));
        }
    };
    let mut pending: [Option<usize>; 2] = [None, None];
    let mut in_code = false;
    let normalized = tex_delimiters(source);
    let events = crate::markdown::events(&normalized);
    let mut extra = extensions::Extensions::default();
    for (name, def) in events.reference_definitions().iter() {
        extra.references.push((
            utf[def.span.start],
            utf[def.span.end],
            name.to_owned(),
            def.dest.to_string(),
            def.title.as_deref().unwrap_or("").to_owned(),
        ));
    }
    for (event, range) in events {
        let raw = &source[range.clone()];
        let (a, b) = (utf[range.start], utf[range.end]);
        // Extension delimiters can surround emphasis and links split across events.
        match &event {
            Event::Start(Tag::CodeBlock(_)) => in_code = true,
            Event::End(pulldown_cmark::TagEnd::CodeBlock) => in_code = false,
            Event::SoftBreak | Event::HardBreak | Event::End(_) if raw.ends_with('\n') => {
                pending = [None, None]
            }
            Event::Text(_) if !in_code => {
                if raw.starts_with(|c: char| c.is_ascii_punctuation())
                    && source[..range.start]
                        .bytes()
                        .rev()
                        .take_while(|&c| c == 92)
                        .count()
                        % 2
                        == 1
                {
                    replace(a - 1, a, "");
                    marks.push(("html", a, a + 1, "escape".into()));
                }
                // Common scientific notation can have letters on both sides.
                for (i, c) in raw.match_indices(['^', '~']) {
                    let at = range.start + i;
                    if !source[..at].ends_with(char::is_alphanumeric) {
                        continue;
                    }
                    let digits = source[at + 1..]
                        .bytes()
                        .take_while(u8::is_ascii_digit)
                        .count();
                    if digits > 0 && source[at + 1 + digits..].starts_with(c) {
                        let start = utf[at];
                        replace(start, start + 1, "");
                        replace(start + digits + 1, start + digits + 2, "");
                        marks.push((
                            "html",
                            start + 1,
                            start + 1 + digits,
                            if c == "^" { "sup" } else { "sub" }.into(),
                        ));
                    }
                }
                for (slot, (token, kind)) in [("==", "highlight"), ("++", "underline")]
                    .into_iter()
                    .enumerate()
                {
                    for (offset, _) in raw.match_indices(token) {
                        let at = range.start + offset;
                        if let Some(start) = pending[slot].take() {
                            if start + 2 > at {
                                continue;
                            }
                            let inner = &source[start + 2..at];
                            if !inner.is_empty()
                                && !inner.contains(['\r', '\n'])
                                && !inner.ends_with(char::is_whitespace)
                            {
                                let mut left = utf[start] + 2;
                                let mut value = "1";
                                if kind == "highlight" {
                                    value = "yellow";
                                    for color in
                                        ["yellow", "green", "blue", "orange", "purple", "pink"]
                                    {
                                        let prefix = format!("{{{color}}}");
                                        if inner.starts_with(&prefix) {
                                            value = color;
                                            left += prefix.len();
                                            break;
                                        }
                                    }
                                }
                                if left < utf[at] {
                                    replace(utf[start], left, "");
                                    replace(utf[at], utf[at] + 2, "");
                                    marks.push((kind, left, utf[at], value.to_owned()));
                                    continue;
                                }
                            }
                        }
                        if !source[at + 2..].starts_with(char::is_whitespace) {
                            pending[slot] = Some(at);
                        }
                    }
                }
            }
            _ => {}
        }
        if !in_code && extra.convert(&event, raw, a, b, &mut replace, &mut marks) {
            continue;
        }
        let mut value = "1".to_owned();
        let (kind, left, right) = match event {
            Event::Start(Tag::Strong) => ("bold", 2, 2),
            Event::Start(Tag::Emphasis) => ("italic", 1, 1),
            Event::Start(Tag::Strikethrough) => {
                let n = if raw.starts_with("~~") { 2 } else { 1 };
                ("strike", n, n)
            }
            Event::Code(_) => {
                let n = raw.bytes().take_while(|c| *c == 96).count();
                ("code", n, n)
            }
            Event::Start(Tag::BlockQuote(alert)) if raw.starts_with('>') => {
                let mut p = a;
                if let (Some(kind), Some((label, _))) = (alert, raw.split_once('\n')) {
                    value = format!("{kind:?}").to_uppercase();
                    replace(a, a + label.encode_utf16().count() + 1, "");
                    p += label.encode_utf16().count() + 1;
                }
                for line in raw.split_inclusive('\n').skip(usize::from(p != a)) {
                    if line.starts_with('>') {
                        replace(p, p + if line.starts_with("> ") { 2 } else { 1 }, "")
                    }
                    p += line.encode_utf16().count()
                }
                ("quote", 0, 0)
            }
            Event::Start(Tag::CodeBlock(CodeBlockKind::Fenced(info))) => {
                let Some(i) = raw.find('\n') else { continue };
                let tail = raw.trim_end_matches(['\n', '\r']);
                let closing = tail.rsplit('\n').next().unwrap_or("").trim();
                let right = if tail.len() > i
                    && (closing.starts_with("~~~") || closing.starts_with("\x60\x60\x60"))
                {
                    raw[tail.rfind('\n').unwrap_or(i)..]
                        .encode_utf16()
                        .count()
                        .saturating_sub(raw.len() - tail.len())
                } else {
                    0
                };
                value = info.trim().to_owned();
                ("fence", raw[..=i].encode_utf16().count(), right)
            }
            Event::Start(Tag::Item)
                if raw.starts_with("- ") || raw.starts_with("+ ") || raw.starts_with("* ") =>
            {
                replace(a, a + 1, "•");
                continue;
            }
            Event::TaskListMarker(done) => {
                let start = if a >= 2 && matches!(units[a - 2], 45 | 43 | 42) && units[a - 1] == 32
                {
                    a - 2
                } else {
                    a
                };
                replace(start, b, if done { "☑" } else { "☐" });
                continue;
            }
            _ => continue,
        };
        if b - a <= left + right {
            continue;
        }
        replace(a, a + left, "");
        replace(b - right, b, "");
        let end = if matches!(kind, "heading" | "quote") {
            b - (raw.len() - raw.trim_end_matches(['\r', '\n']).len())
        } else {
            b - right
        };
        marks.push((kind, a + left, end, value));
    }
    let blocks = std::mem::take(&mut extra.blocks);
    extra.finish(&mut replace, &mut marks);
    let mut map = vec![0; units.len() + 1];
    let mut plain = vec![];
    let mut i = 0;
    while i < units.len() {
        map[i] = plain.len();
        if let Some((end, v)) = replacements.get(&i) {
            map[i..*end].fill(plain.len());
            plain.extend(v.encode_utf16());
            i = *end;
        } else {
            plain.push(units[i]);
            i += 1
        }
    }
    map[i] = plain.len();
    let mut runs: Vec<Run> = vec![];
    marks.sort_by_key(|m| (m.0, m.1));
    for (kind, a, b, value) in marks {
        let start = map[a];
        let end = map[b];
        if start >= end {
            continue;
        }
        if let Some(prev) = runs
            .last_mut()
            .filter(|p| p.kind == kind && p.start + p.length > start)
        {
            prev.length = prev.length.max(end - prev.start);
            continue;
        }
        runs.push(Run {
            kind: kind.into(),
            start,
            length: end - start,
            value,
        });
    }
    for (base, styles) in blocks {
        for (kind, a, b, value) in styles {
            if b > a && map[base] + b <= plain.len() {
                runs.push(Run {
                    kind: kind.into(),
                    start: map[base] + a,
                    length: b - a,
                    value,
                });
            }
        }
    }
    runs.sort_by_key(|r| (r.kind.clone(), r.start));
    let offsets: Vec<_> = offsets
        .iter()
        .map(|i| map.get(*i as usize).copied())
        .collect();
    json!({"body":String::from_utf16_lossy(&plain),"richRuns":runs,"offsets":offsets})
}

/// Compose editor operations in visible UTF-16 coordinates, including embedded objects.
#[derive(Default)]
pub struct Fragment {
    pub body: String,
    pub marks: Vec<Run>,
    pub embeds: Vec<(usize, String)>,
    len: usize,
}
impl Fragment {
    pub fn from_row(row: &Value) -> Result<Self> {
        let mut body = crate::field(row, "body")?.to_owned();
        let mut embeds = crate::attachments::embeds(row);
        let mut marks = replica_runs(row)?;
        if row.get("richVersion").is_none() {
            let doc = input(
                &body,
                &embeds.iter().map(|v| v.0 as u64).collect::<Vec<_>>(),
            );
            body = crate::field(&doc, "body")?.to_owned();
            marks = serde_json::from_value(doc["richRuns"].clone())?;
            for (i, embed) in embeds.iter_mut().enumerate() {
                embed.0 = doc["offsets"][i]
                    .as_u64()
                    .ok_or("Invalid media placement")? as usize;
            }
            document::import_objects(&mut body, &mut marks, &mut embeds)?;
        }
        Ok(Self {
            len: body.encode_utf16().count(),
            body,
            marks,
            embeds,
        })
    }
    pub fn push(&mut self, text: &str, mark: Option<(&str, &str)>) {
        let length = text.encode_utf16().count();
        if let Some((kind, value)) = mark.filter(|_| length > 0) {
            self.marks.push(Run {
                kind: kind.into(),
                value: value.into(),
                start: self.len,
                length,
            });
        }
        self.len += length;
        self.body.push_str(text);
    }
    pub fn append(&mut self, other: &Self) {
        self.extend(other, 0, other.len, &other.body);
    }
    pub fn extend(&mut self, other: &Self, start: usize, end: usize, slice: &str) {
        for r in &other.marks {
            let a = r.start.max(start);
            let b = (r.start + r.length).min(end);
            if a < b {
                self.marks.push(Run {
                    start: self.len + (a - start),
                    length: b - a,
                    ..r.clone()
                });
            }
        }
        for (offset, id) in &other.embeds {
            if (start..end).contains(offset) {
                self.embeds.push((self.len + (offset - start), id.clone()));
            }
        }
        self.push(slice, None);
    }
    /// Materialize an edited fragment as a single validated semantic commit.
    /// The native projection is staged locally so failures preserve the input.
    pub fn write_document(self, row: &mut Value) -> Result<()> {
        let mut staged = row.clone();
        self.write(&mut staged);
        upgrade_document(&mut staged)?;
        *row = staged;
        Ok(())
    }

    /// Projection-only adapter for historical imports and clipboard fixtures.
    pub fn write(self, row: &mut Value) {
        row["body"] = json!(self.body);

        if !self.embeds.is_empty() || row.get("embeds").is_some() {
            row["embeds"] = Value::Array(
                self.embeds
                    .into_iter()
                    .map(|(offset, id)| json!({"offset":offset,"id":id}))
                    .collect(),
            );
        }
        set_runs(row, self.marks);
    }
}
// Reopen crossing marks at their boundaries so Markdown stays balanced.
pub fn export(row: &Value) -> Value {
    let Ok(runs) = runs(row) else {
        return row.clone();
    };
    export_validated(row, &runs)
}

fn export_validated(row: &Value, runs: &[Run]) -> Value {
    let body = row["body"].as_str().unwrap_or_default();
    // Resolve both ends of every fence in one forward scan, even for crossing marks.
    let mut boundaries = BTreeMap::new();
    for run in runs.iter().filter(|r| r.kind == "fence") {
        boundaries.insert(run.start, body.len());
        boundaries.insert(run.start + run.length, body.len());
    }
    let mut chars = body.char_indices();
    let mut offset = 0;
    for (target, byte) in &mut boundaries {
        for (index, c) in chars.by_ref() {
            let start = offset;
            offset += c.len_utf16();
            if start == *target {
                *byte = index;
                break;
            }
        }
    }
    let mut events = BTreeMap::<usize, Vec<(bool, usize)>>::new();
    for (i, r) in runs.iter().enumerate() {
        events.entry(r.start).or_default().push((true, i));
        events
            .entry(r.start + r.length)
            .or_default()
            .push((false, i));
    }
    let titles: BTreeMap<_, _> = runs
        .iter()
        .filter(|r| r.kind == "title")
        .map(|r| ((r.start, r.length), &r.value))
        .collect();
    let tokens: Vec<_> =
        runs.iter()
            .map(|r| {
                let token = match r.kind.as_str() {
                    "bold" => "**",
                    "italic" => "*",
                    "strike" => "~~",
                    "underline" => "++",
                    "code" => "\x60",
                    "url" | "image" | "wiki" => {
                        let bang = if r.kind == "image" { "!" } else { "" };
                        if r.kind == "wiki" || (r.kind == "image" && r.value.starts_with("wiki:")) {
                            let target = if r.kind == "wiki" {
                                &r.value
                            } else {
                                &r.value[5..]
                            };
                            return (format!("{bang}[[{target}|"), "]]".into());
                        }
                        let title = titles
                            .get(&(r.start, r.length))
                            .map(|t| format!(" \"{}\"", t.replace('"', "\\\"")))
                            .unwrap_or_default();
                        let dest = if r.value.contains([' ', '(', ')']) {
                            format!("<{}>", r.value)
                        } else {
                            r.value.clone()
                        };
                        return (format!("{bang}["), format!("]({dest}{title})"));
                    }
                    "math" if r.value == "tex" => "",
                    "math" => {
                        if r.value == "2" {
                            "$$"
                        } else {
                            "$"
                        }
                    }
                    "footnote" => {
                        return (
                            "[^".into(),
                            if r.value == "definition" { "]:" } else { "]" }.into(),
                        )
                    }
                    "definition" => return (": ".into(), String::new()),
                    "headingAttrs" => return (String::new(), format!(" {}", r.value)),
                    "html" if matches!(r.value.as_str(), "sup" | "sub") => {
                        return (format!("<{}>", r.value), format!("</{}>", r.value))
                    }
                    "rule" => return ("---".into(), String::new()),
                    "tableRow" => return ("| ".into(), " |".into()),
                    "tableHeader" => {
                        if runs.iter().any(|p| {
                            p.kind == "payload" && p.start == r.start && p.length == r.length
                        }) {
                            return (String::new(), String::new());
                        }
                        let bars = r
                            .value
                            .chars()
                            .map(|v| match v {
                                'l' => ":---",
                                'r' => "---:",
                                'c' => ":---:",
                                _ => "---",
                            })
                            .collect::<Vec<_>>()
                            .join(" | ");
                        return ("| ".into(), format!(" |\n| {bars} |"));
                    }
                    "highlight" => {
                        return (
                            if r.value == "yellow" {
                                "==".into()
                            } else {
                                format!("=={{{}}}", r.value)
                            },
                            "==".into(),
                        )
                    }
                    "heading" => {
                        return (
                            format!(
                                "{} ",
                                "#".repeat(r.value.parse::<usize>().unwrap_or(1).clamp(1, 6))
                            ),
                            String::new(),
                        )
                    }
                    "quote"
                        if matches!(
                            r.value.as_str(),
                            "NOTE" | "WARNING" | "CAUTION" | "TIP" | "IMPORTANT"
                        ) =>
                    {
                        return (format!("> [!{}]\n> ", r.value), String::new())
                    }
                    "html" if r.value == "escape" => return ("\\".into(), String::new()),
                    "quote" => return ("> ".into(), String::new()),
                    "fence" => {
                        let slice = &body[boundaries[&r.start]..boundaries[&(r.start + r.length)]];
                        let mut max_ticks = 0usize;
                        let mut cur = 0usize;
                        for b in slice.bytes() {
                            if b == b'`' {
                                cur += 1;
                                if cur > max_ticks {
                                    max_ticks = cur;
                                }
                            } else {
                                cur = 0;
                            }
                        }
                        let fence = "`".repeat(max_ticks.max(2) + 1);
                        return (format!("{fence}{}\n", r.value), format!("\n{fence}"));
                    }
                    _ => "",
                };
                (token.to_owned(), token.to_owned())
            })
            .collect();
    let mut open: Vec<usize> = vec![];
    let mut out = String::new();
    let mut idx = 0;
    let mut offset = 0;
    let mut placements: BTreeMap<_, _> = crate::attachments::embeds(row).into_iter().collect();
    let mut embeds = vec![];
    let mut chars = row["body"]
        .as_str()
        .unwrap_or_default()
        .chars()
        .map(Some)
        .chain([None])
        .peekable();
    while let Some(ch) = chars.next() {
        let next_ch = chars.peek().copied().flatten();
        // TextKit coalesces adjacent attachments with identical attributes.
        // Each fenced or table payload still needs its own Markdown block.
        let previous_block = open
            .iter()
            .find(|&&i| matches!(runs[i].kind.as_str(), "fence" | "tableHeader"))
            .copied()
            .filter(|_| open.iter().any(|&i| runs[i].kind == "payload"));
        if let Some(changes) = events.get(&idx) {
            let mut next = open.clone();
            for &(on, id) in changes {
                if on {
                    next.push(id)
                } else {
                    next.retain(|i| *i != id)
                }
            }
            next.sort_by_key(|&i| {
                (
                    match runs[i].kind.as_str() {
                        "quote" => 0,
                        "tableHeader" | "tableRow" | "definition" => 1,
                        "heading" | "fence" => 2,
                        "headingAttrs" => 3,
                        "url" | "wiki" => 4,
                        "image" => 5,
                        _ => 6,
                    },
                    runs[i].start,
                    std::cmp::Reverse(runs[i].length),
                )
            });
            let same = next.iter().zip(&open).take_while(|(a, b)| a == b).count();
            for &i in open[same..].iter().rev() {
                out += &tokens[i].1;
                offset += tokens[i].1.encode_utf16().count()
            }
            let closing_collapsed_table = previous_block
                .filter(|i| runs[*i].kind == "tableHeader" && open[same..].contains(i))
                .is_some();
            let closing_legacy_table_line = !closing_collapsed_table
                && open[same..]
                    .iter()
                    .any(|&i| matches!(runs[i].kind.as_str(), "tableHeader" | "tableRow"));
            if closing_collapsed_table {
                // GFM tables require a blank line before a following paragraph so pulldown-cmark
                // does not absorb subsequent lines as additional table rows.
                match ch {
                    None => {}
                    Some('\n') => {
                        if next_ch.is_some_and(|nc| nc != '\n') {
                            out.push('\n');
                            offset += 1;
                        }
                    }
                    Some(_) => {
                        out.push_str("\n\n");
                        offset += 2;
                    }
                }
            } else if closing_legacy_table_line && ch == Some('\n') {
                let next_line_is_table = events.get(&(idx + 1)).is_some_and(|evs| {
                    evs.iter()
                        .any(|&(on, id)| on && runs[id].kind == "tableRow")
                });
                if !next_line_is_table && next_ch.is_some_and(|nc| nc != '\n') {
                    out.push('\n');
                    offset += 1;
                }
            } else if previous_block.is_some_and(|i| open[same..].contains(&i))
                && !matches!(ch, None | Some('\n'))
            {
                out.push('\n');
                offset += 1;
            }
            for &i in &next[same..] {
                if matches!(runs[i].kind.as_str(), "fence" | "tableHeader")
                    && next.iter().any(|&j| runs[j].kind == "payload")
                    && !out.is_empty()
                    && !out.ends_with('\n')
                {
                    out.push('\n');
                    offset += 1;
                }
                out += &tokens[i].0;
                offset += tokens[i].0.encode_utf16().count()
            }
            open = next;
        }
        let Some(c) = ch else { break };

        if out.ends_with('\n') {
            for &i in &open {
                if matches!(runs[i].kind.as_str(), "quote" | "heading") {
                    let prefix = if runs[i].kind == "quote" {
                        "> "
                    } else {
                        &tokens[i].0
                    };
                    out += prefix;
                    offset += prefix.len();
                }
            }
        }
        if let Some(id) = placements.remove(&idx) {
            embeds.push(json!({"offset":offset,"id":id}))
        }
        // Object replacements in native editors carry their original alt text
        // or equation as a JSON string, including any line breaks.
        if c == '\u{fffc}' {
            if let Some(source) = open.iter().find_map(|&i| {
                let r = &runs[i];
                (r.kind == "payload")
                    .then(|| document::payload(&r.value))
                    .flatten()
            }) {
                if let Some(i) = previous_block.filter(|i| open.contains(i)) {
                    let separator = format!("{}\n{}", tokens[i].1, tokens[i].0);
                    offset += separator.encode_utf16().count();
                    out.push_str(&separator);
                }
                out.push_str(&source);
                offset += source.encode_utf16().count();
                idx += 1;
                continue;
            }
        }
        if c == '─' && open.iter().any(|&i| runs[i].kind == "rule") {
            idx += 1;
            continue;
        }
        let marker = if open
            .iter()
            .any(|&i| matches!(runs[i].kind.as_str(), "tableHeader" | "tableRow"))
        {
            match c {
                '\t' => " | ",
                '|' => "\\|",
                _ => "",
            }
        } else if (idx == 0 || out.ends_with('\n'))
            && !open.iter().any(|&i| runs[i].kind == "fence")
        {
            match c {
                '☑' => "- [x]",
                '☐' => "- [ ]",
                '•' => "-",
                _ => "",
            }
        } else {
            ""
        };
        if marker.is_empty() {
            out.push(c);
            offset += c.len_utf16()
        } else {
            out += marker;
            offset += marker.len()
        }
        idx += c.len_utf16()
    }
    json!({"body":out,"embeds":embeds,"attachments":row["attachments"]})
}

#[cfg(test)]
mod tests {
    use super::*;
    fn projected(mut row: Value) -> Value {
        let marks = row.as_object_mut().unwrap().remove("richRuns").unwrap();
        set_runs(&mut row, serde_json::from_value(marks).unwrap());
        row
    }
    #[test]
    fn rich_roundtrip() {
        let source = "# Title\n- [ ] =={green}Ready 🌱==\n**Bold** [Docs](https://a.test) \u{fffc}";
        let mut row = input(source, &[source.encode_utf16().count() as u64 - 1]);
        row = projected(row);
        assert_eq!(row["body"], "Title\n☐ Ready 🌱\nBold Docs \u{fffc}");
        assert_eq!(
            row["offsets"][0],
            row["body"].as_str().unwrap().encode_utf16().count() - 1
        );
        assert_eq!(runs(&row).unwrap().len(), 4);
        assert_eq!(export(&row)["body"], source);
    }
    #[test]
    fn multiple_fences_after_non_bmp_characters() {
        let row = projected(json!({
            "body": "🌱\na```\n한글\nb````",
            "richRuns": [
                {"kind":"fence","start":3,"length":4,"value":"swift"},
                {"kind":"fence","start":11,"length":5,"value":"rust"}
            ]
        }));
        assert_eq!(
            export(&row)["body"],
            "🌱\n````swift\na```\n````\n한글\n`````rust\nb````\n`````"
        );
    }
    #[test]
    fn inline_renderer_payloads_round_trip() {
        let chart = "flowchart LR\n  A[🌱] --> B{Ready?}\n  B -->|Yes| C[Ship]";
        let formula = r"\frac{x^2}{\sqrt{y}}";
        let row = projected(json!({
            "body": "\u{fffc}\n\n\u{fffc}",
            "richRuns": [
                {"kind":"fence","start":0,"length":1,"value":"mermaid"},
                {"kind":"payload","start":0,"length":1,"value":serde_json::to_string(chart).unwrap()},
                {"kind":"math","start":3,"length":1,"value":"2"},
                {"kind":"payload","start":3,"length":1,"value":serde_json::to_string(formula).unwrap()}
            ]
        }));
        let exported = export(&row);
        let md = exported["body"].as_str().unwrap();
        assert_eq!(md, format!("```mermaid\n{chart}\n```\n\n$${formula}$$"));
        let imported = input(md, &[]);
        assert_eq!(imported["body"], format!("{chart}\n\n{formula}"));
        assert!(imported["richRuns"].as_array().unwrap().iter().any(|r| {
            r["kind"] == "fence"
                && r["value"] == "mermaid"
                && r["length"] == chart.encode_utf16().count()
        }));

        let adjacent = projected(json!({
            "body": "Before\u{fffc}\u{fffc}After",
            "richRuns": [
                {"kind":"fence","start":6,"length":2,"value":"mermaid"},
                {"kind":"payload","start":6,"length":2,"value":serde_json::to_string(chart).unwrap()}
            ]
        }));
        let block = format!("```mermaid\n{chart}\n```");
        assert_eq!(
            export(&adjacent)["body"],
            format!("Before\n{block}\n{block}\nAfter")
        );
    }

    #[test]
    fn rich_nested_and_code() {
        let source = "=={pink}**Bold**==\n> test\n> two\n~~~swift\n==raw==\n~~~";
        let mut row = input(source, &[]);
        assert_eq!(row["body"], "Bold\ntest\ntwo\n==raw==");
        row = projected(row);
        assert_eq!(runs(&row).unwrap().len(), 4);
        let exported = export(&row);
        assert_eq!(
            input(exported["body"].as_str().unwrap(), &[])["body"],
            row["body"]
        );
    }
    #[test]
    fn rich_extract_preserves_unicode_links_and_attachments() {
        let mut row = json!({"id":"source","body":"🌱 hello\n\u{fffc}","revision":1,"title":"A","trashed":false,
            "richRuns":[{"kind":"bold","value":"1","start":3,"length":5}],
            "embeds":[{"offset":9,"id":"asset"}]});
        row = projected(row);
        let request = json!({"revision":1,"location":3,"length":5,"now":2,"destination":"target"});
        let [note, original] = crate::notes::extract(row.clone(), &request).unwrap();
        assert_eq!(export(&note)["body"], "**hello**");
        assert_eq!(original["embeds"], row["embeds"]);
        assert!(crate::graph::references(&original)
            .iter()
            .any(|r| r.id == "target"));
        row["richBlocks"][0]["marks"] = json!([]);
        let doc = Fragment::from_row(&row).unwrap();
        let mut appended = Fragment::default();
        appended.push("🌱", Some(("italic", "1")));
        appended.append(&doc);
        appended.write(&mut row);
        assert_eq!(row["embeds"][0]["offset"], 11);
        assert_eq!(export(&row)["embeds"][0]["offset"], 13);
    }

    #[test]
    fn rich_reject_invalid() {
        let mut row =
            json!({"body":"🌱","richRuns":[{"kind":"bold","start":0,"length":1,"value":"1"}]});
        row = projected(row);
        assert!(runs(&row).is_err());
        row["richBlocks"][0]["marks"][0]["length"] = json!(2);
        assert!(runs(&row).is_ok());
        row["richVersion"] = json!(1);
        assert!(runs(&row).is_err());
    }

    #[test]
    fn collapsed_table_payload_exports_clean_gfm() {
        let gfm = "| Task | Condition | Actionable? |\n| :--- | :--- | :---: |\n| Implement | No blockers | **Yes** |\n| 한글 | 파이프 \\| 확인 | No |";
        let cell = |s: &str| json!({"text":s,"runs":[]});
        let payload = json!({"alignments":["l","l","c"],
            "header":{"cells":[cell("Task"),cell("Condition"),cell("Actionable?")]},
            "rows":[{"cells":[cell("Implement"),cell("No blockers"),{"text":"Yes","runs":[{"kind":"bold","start":0,"length":3,"value":"1"}]}]},
                {"cells":[cell("한글"),cell("파이프 | 확인"),cell("No")]}]}).to_string();
        let row = projected(json!({
            "body": "Intro\n\u{fffc}\nAfter",
            "richRuns": [
                {"kind": "tableHeader", "start": 6, "length": 1, "value": "llc"},
                {"kind": "payload", "start": 6, "length": 1, "value": payload}
            ]
        }));
        assert!(runs(&row).is_ok());
        let exported = export(&row);
        assert_eq!(exported["body"], format!("Intro\n{gfm}\n\nAfter"));
        // Re-importing the exported GFM must NOT swallow `After` into the table.
        let reimported = input(exported["body"].as_str().unwrap(), &[]);
        let rebody = reimported["body"].as_str().unwrap();
        let reruns: Vec<Run> = serde_json::from_value(reimported["richRuns"].clone()).unwrap();
        let after_pos = rebody.find("After").expect("After paragraph missing");
        let after_utf16 = rebody[..after_pos].encode_utf16().count();
        for run in &reruns {
            if matches!(run.kind.as_str(), "tableHeader" | "tableRow") {
                assert!(
                    run.start + run.length <= after_utf16,
                    "Re-imported table swallowed trailing paragraph: {run:?}"
                );
            }
        }
    }

    #[test]
    fn fence_containing_triple_backticks_uses_longer_fence() {
        let code = "```swift\nlet a = 1\n```";
        let row = projected(json!({
            "body": code,
            "richRuns": [
                {"kind": "fence", "start": 0, "length": code.encode_utf16().count(), "value": "markdown"}
            ]
        }));
        let exported = export(&row);
        assert_eq!(exported["body"], format!("````markdown\n{code}\n````"));
    }

    proptest::proptest! {
      #[test]
      fn rich_valid_offsets(text in "[a-z🌱한*~+ =#_\\n]{0,100}") {
        let mut row=input(&text,&[]);
        row = projected(row);
        runs(&row).unwrap();
        export(&row);
      }
    }
}
