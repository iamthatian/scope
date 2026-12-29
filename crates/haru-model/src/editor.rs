//! Platform-independent edits. Public offsets use UTF-16 for TextKit.
use crate::{field, writing::link, Result};
use serde_json::{json, Value};

pub(crate) fn byte(text: &str, offset: usize) -> Result<usize> {
    haru_text::byte_at_utf16(text, offset).ok_or_else(|| "Invalid selection".into())
}
use haru_text::utf16_len as size;
fn edit(s: &str, a: usize, b: usize, insert: &str, caret: usize, len: usize) -> Value {
    json!({"body":format!("{}{insert}{}",&s[..a],&s[b..]),"location":size(&s[..a])+caret,"length":len})
}

fn cells(line: &str) -> Option<Vec<(usize, usize)>> {
    let s = line.trim();
    if !s.starts_with('|') || !s.ends_with('|') {
        return None;
    }
    let mut bars = vec![];
    let mut escaped = false;
    let mut code = haru_text::markdown::code(line).peekable();
    for (i, c) in line.char_indices() {
        while code.peek().is_some_and(|r| r.end <= i) {
            code.next();
        }
        if code.peek().is_some_and(|r| r.contains(&i)) {
            continue;
        }
        if escaped {
            escaped = false;
            continue;
        }
        match c {
            '\\' => escaped = true,
            '|' => bars.push(i),
            _ => {}
        }
    }
    if bars.len() < 3 {
        return None;
    }
    Some(
        bars.windows(2)
            .map(|p| {
                let value = &line[p[0] + 1..p[1]];
                let start = if value.trim().is_empty() {
                    p[0] + 1 + usize::from(value.starts_with(' '))
                } else {
                    p[0] + 1 + value.len() - value.trim_start().len()
                };
                (start, start + value.trim().len())
            })
            .collect(),
    )
}
fn table(s: &str, a: usize, cmd: &str) -> Option<Value> {
    let mut lines = vec![];
    let mut offset = 0;
    let mut current = 0;
    let mut fence = crate::markdown::fences(s);
    for line in s.split('\n') {
        if offset <= a {
            current = lines.len()
        }
        lines.push((
            offset,
            line,
            if fence.next().unwrap_or(false) {
                None
            } else {
                cells(line)
            },
        ));
        offset += line.len() + 1;
    }
    let width = lines[current].2.as_ref()?.len();
    let same = |i: usize| lines[i].2.as_ref().is_some_and(|v| v.len() == width);
    let mut first = current;
    let mut last = current;
    while first > 0 && same(first - 1) {
        first -= 1
    }
    while last + 1 < lines.len() && same(last + 1) {
        last += 1
    }
    if first == last {
        return None;
    }
    let (_, line, seps) = &lines[first + 1];
    if !seps.as_ref()?.iter().all(|&(start, end)| {
        let token = line[start..end].trim_matches(':');
        token.len() >= 3 && token.bytes().all(|c| c == b'-')
    }) {
        return None;
    }
    let col = lines[current]
        .2
        .as_ref()?
        .iter()
        .rposition(|(start, _)| *start + lines[current].0 <= a + 1)
        .unwrap_or(0);
    let (row, column) = match cmd {
        "row" => {
            let index = current.max(first + 1);
            let end = lines[index].0 + lines[index].1.len();
            let added = format!("\n|{}", "   |".repeat(width));
            return Some(edit(s, end, end, &added, 3, 0));
        }
        "back" if col > 0 => (current, col - 1),
        "back" if current > first => (
            if current <= first + 2 {
                first
            } else {
                current - 1
            },
            width - 1,
        ),
        "back" => return None,
        "next" if col + 1 < width && current != first + 1 => (current, col + 1),
        "column" => {
            let mut block = String::new();
            let mut target = 0;
            for (i, (_, line, _)) in lines[first..=last].iter().enumerate() {
                if i > 0 {
                    block.push('\n')
                }
                block.push_str(line.trim_end());
                if first + i == current {
                    target = size(&block) + 1
                }
                block.push_str(if i == 1 { " --- |" } else { "   |" });
            }
            return Some(edit(
                s,
                lines[first].0,
                lines[last].0 + lines[last].1.len(),
                &block,
                target,
                0,
            ));
        }
        _ => (
            if current == first {
                first + 2
            } else {
                current + 1
            },
            if cmd == "down" { col } else { 0 },
        ),
    };
    if row > last {
        let end = lines[last].0 + lines[last].1.len();
        let added = format!("\n|{}", "   |".repeat(width));
        return Some(edit(s, end, end, &added, 3 + column * 4, 0));
    }
    let (start, end) = lines[row].2.as_ref()?[column];
    let pos = lines[row].0 + start;
    Some(edit(s, pos, pos, "", 0, size(&s[pos..lines[row].0 + end])))
}

// Map both ends through marker changes, including renumbering 9. to 10.
fn paragraphs(s: &str, a: usize, b: usize, marker: &str) -> Result<Value> {
    if !matches!(
        marker,
        "" | "# "
            | "## "
            | "### "
            | "#### "
            | "##### "
            | "###### "
            | "> "
            | "• "
            | "1. "
            | "- [ ] "
    ) {
        return Err("Unsupported paragraph style".into());
    }
    fn prefix(line: &str) -> usize {
        crate::lists::Block::parse(line)
            .map(|p| p.1)
            .or_else(|| crate::writing::prefix(line).map(str::len))
            .unwrap_or(0)
    }
    let first = s[..a].matches('\n').count();
    let last = s[..b].matches('\n').count() - usize::from(b > a && s[..b].ends_with('\n'));
    let mut lines = Vec::new();
    let mut number = 0;
    for (i, (line, fenced)) in s.split('\n').zip(crate::markdown::fences(s)).enumerate() {
        if !(first..=last).contains(&i) || fenced || (first != last && line.trim().is_empty()) {
            number = 0;
            lines.push(line.to_owned());
            continue;
        }
        let item = crate::lists::Block::parse(line);
        let indent = item.as_ref().map_or("", |(block, _)| block.indent.as_str());
        let content = &line[prefix(line)..];
        let same_list = item.as_ref().is_some_and(|(block, _)| {
            matches!(
                (marker, block.kind.as_str()),
                ("1. ", "ordered") | ("• ", "bullet") | ("- [ ] ", "check")
            )
        });
        let formatted =
            if first == last && (same_list || (!marker.is_empty() && line.starts_with(marker))) {
                content.to_owned()
            } else if marker == "1. " {
                number += 1;
                format!("{indent}{number}. {content}")
            } else if same_list {
                line.to_owned()
            } else if matches!(marker, "• " | "- [ ] ") {
                format!("{indent}{marker}{content}")
            } else {
                format!("{marker}{content}")
            };
        lines.push(formatted);
    }
    let body = crate::lists::normalize(s, &lines.join("\n"));
    let project = |pos: usize| {
        let mut old = 0;
        let mut new = 0;
        for (before, after) in s.split('\n').zip(body.split('\n')) {
            if pos <= old + before.len() {
                let column = size(&before[..pos - old]);
                return new
                    + if before == after {
                        column
                    } else {
                        // Removing a heading can expose literal list-like text. Measure
                        // the actual replacement rather than parsing that text again.
                        let previous = prefix(before);
                        let inserted = after
                            .strip_suffix(&before[previous..])
                            .unwrap_or(&after[..prefix(after)]);
                        (size(inserted) + column.saturating_sub(size(&before[..previous])))
                            .min(size(after))
                    };
            }
            old += before.len() + 1;
            new += size(after) + 1;
        }
        size(&body)
    };
    let location = project(a);
    Ok(json!({"body":body,"location":location,"length":project(b).saturating_sub(location)}))
}

fn list_action(s: &str, a: usize, cmd: &str) -> Option<Value> {
    let start = s[..a].rfind('\n').map_or(0, |i| i + 1);
    let end = s[a..].find('\n').map_or(s.len(), |i| a + i);
    let line = &s[start..end];
    if cmd == "listSpace" && a - start > 128 {
        return None;
    }
    if crate::markdown::fences(&s[..end]).last()? {
        return None;
    }
    let index = s[..start].bytes().filter(|&c| c == b'\n').count();
    if cmd == "listSpace" {
        let input = format!("{} ", &s[start..a]);
        let (item, width) = crate::lists::Block::parse(&input)?;
        if width != input.len() {
            return None;
        }
        let marker = crate::lists::marker(&input);
        let display = format!("{}{}", item.indent, marker["display"].as_str()?);
        return Some(edit(s, start, a, &display, size(&display), 0));
    }
    let parsed = crate::lists::Block::parse(line);
    let (mut body, caret) = match cmd {
        "bullet" | "number" | "check" | "heading" => {
            let width = parsed
                .as_ref()
                .map(|p| p.1)
                .or_else(|| crate::writing::prefix(line).map(str::len))
                .unwrap_or(0);
            let indent = parsed.as_ref().map_or("", |p| p.0.indent.as_str());
            let prefix = match cmd {
                "bullet" => "• ",
                "number" => "1. ",
                "heading" => "# ",
                _ => "- [ ] ",
            };
            let insert = format!("{indent}{prefix}");
            (
                format!("{}{insert}{}", &s[..start], &s[start + width..]),
                size(&s[..start]) + size(&insert) + size(&s[(start + width).min(a)..a]),
            )
        }
        _ => {
            let (item, width) = parsed?;
            if a < start + width || (cmd == "listDelete" && a != start + width) {
                return None;
            }
            let empty = line[width..].trim().is_empty();
            if cmd == "indent"
                || cmd == "outdent"
                || ((empty || cmd == "listDelete") && item.depth() > 0)
            {
                let shifted = crate::lists::shift(s, index, cmd == "indent")?;
                let changed = shifted.split('\n').nth(index)?;
                let pos = size(&s[..start]) + size(changed).saturating_sub(size(&s[a..end]));
                return Some(json!({"body":shifted,"location":pos,"length":0}));
            }
            if empty || cmd == "listDelete" {
                (
                    format!(
                        "{}{}",
                        &s[..start],
                        &s[if empty { end } else { start + width }..]
                    ),
                    size(&s[..start]),
                )
            } else {
                let next = crate::lists::marker(line);
                let insert = format!("\n{}{}", item.indent, next["next"].as_str()?);
                (
                    format!("{}{insert}{}", &s[..a], &s[a..]),
                    size(&s[..a]) + size(&insert),
                )
            }
        }
    };
    body = crate::lists::normalize(s, &body);
    Some(json!({"body":body,"location":caret,"length":0}))
}
#[test]
fn native_list_keys() {
    let act =
        |s: &str, cmd: &str| command(&json!({"body":s,"command":cmd,"location":size(s)})).unwrap();
    assert_eq!(
        act("1. 가🌱", "listReturn"),
        json!({"body":"1. 가🌱\n2. ","location":10,"length":0})
    );
    assert_eq!(
        act("- [x] done", "listReturn")["body"],
        "- [x] done\n- [ ] "
    );
    assert_eq!(act("• ", "listReturn")["body"], "");
    assert_eq!(act("• a\n  • b", "outdent")["body"], "• a\n• b");
    assert_eq!(act("• a\n• b", "indent")["body"], "• a\n  • b");
    assert!(act("~~~\n1. hi", "listReturn").is_null());
    assert!(act("1. a", "listDelete").is_null());
    assert_eq!(act("-", "listSpace")["body"], "• ");
    assert!(act("- hi", "listSpace").is_null());
    assert_eq!(act("• [x]", "listSpace")["body"], "- [x] ");
    assert_eq!(act("한글", "heading")["body"], "# 한글");
}

pub fn command(v: &Value) -> Result<Value> {
    let s = field(v, "body")?;
    let cmd = field(v, "command")?;
    let loc = v["location"].as_u64().ok_or("Missing location")? as usize;
    let a = byte(s, loc)?;
    let b = byte(
        s,
        loc.checked_add(v["length"].as_u64().unwrap_or(0) as usize)
            .ok_or("Invalid range")?,
    )?;
    // Resolve the command against a virtual caret. Only the final projection
    // crosses the bridge, so undo restores the entire typed trigger.
    if let Some(action) = cmd.strip_prefix("slash.") {
        if !matches!(action, "paragraph" | "code" | "divider" | "table")
            || !s[a..b].starts_with('/')
            || s[a + 1..b].contains(['/', '\n'])
        {
            return Err("Invalid block command".into());
        }
        return command(&json!({"body":format!("{}{}", &s[..a], &s[b..]),
            "location":loc, "command":action, "label":v["label"]}));
    }
    if cmd == "paragraph" {
        return paragraphs(s, a, b, field(v, "label")?);
    }
    if matches!(cmd, "linkBlock" | "findBlock") {
        return block(v, s, a, b, cmd == "linkBlock");
    }
    if matches!(
        cmd,
        "listDelete"
            | "listSpace"
            | "listReturn"
            | "indent"
            | "outdent"
            | "bullet"
            | "number"
            | "heading"
            | "check"
    ) {
        return Ok(if a == b {
            list_action(s, a, cmd).unwrap_or(Value::Null)
        } else {
            Value::Null
        });
    }
    let selected = &s[a..b];
    if matches!(cmd, "next" | "back" | "down" | "column" | "row") {
        return Ok(table(s, a, cmd).unwrap_or(Value::Null));
    }
    let before = if a == 0 || s[..a].ends_with('\n') {
        ""
    } else {
        "\n"
    };
    let after = if s[b..].starts_with('\n') { "" } else { "\n" };
    let result = match cmd {
        "wrap" => {
            let token = field(v, "label")?;
            if !matches!(token, "*" | "**" | "~~" | "`" | "==" | "++") {
                return Err("Unsupported inline style".into());
            }
            let surrounded = if token == "*" {
                let left = s[..a].bytes().rev().take_while(|c| *c == b'*').count();
                let right = s[b..].bytes().take_while(|c| *c == b'*').count();
                left.min(right) % 2 == 1
            } else {
                s[..a].ends_with(token) && s[b..].starts_with(token)
            };
            if surrounded {
                edit(
                    s,
                    a - token.len(),
                    b + token.len(),
                    selected,
                    0,
                    size(selected),
                )
            } else {
                edit(
                    s,
                    a,
                    b,
                    &format!("{token}{selected}{token}"),
                    size(token),
                    size(selected),
                )
            }
        }
        "formula" => {
            let source = if selected.is_empty() {
                r"\frac{a}{b}"
            } else {
                selected
            };
            crate::notation::render(source)?;
            if source.contains(['\n', '\r']) {
                return Err("Use one line per formula".into());
            }
            edit(
                s,
                a,
                b,
                &format!("{before}$${source}$${after}"),
                before.len() + 2,
                size(source),
            )
        }
        "notation" => {
            if selected.is_empty() {
                return Err("Select a formula first".into());
            }
            let result = crate::notation::convert(selected)?;
            edit(s, a, b, &result, size(&result), 0)
        }
        "template" => {
            let template = field(v, "label")?;
            edit(s, a, b, template, size(template), 0)
        }
        "table" => edit(
            s,
            a,
            b,
            &format!("{before}| Heading | Heading |\n| --- | --- |\n|   |   |{after}"),
            before.len() + 2,
            7,
        ),
        "divider" => edit(
            s,
            a,
            b,
            &format!("{before}---{after}"),
            before.len() + 3 + after.len(),
            0,
        ),
        "code" => {
            let ticks = "`".repeat(
                3.max(
                    selected
                        .split(|c| c != '`')
                        .map(str::len)
                        .max()
                        .unwrap_or(0)
                        + 1,
                ),
            );
            edit(
                s,
                a,
                b,
                &format!("{before}{ticks}\n{selected}\n{ticks}{after}"),
                before.len() + ticks.len() + 1,
                size(selected),
            )
        }
        "link" | "embed" => {
            let target = field(v, "target")?;
            if !link(target) {
                return Err("Use a valid web, mail or Haru link".into());
            }
            let label = if selected.is_empty() {
                v["label"].as_str().unwrap_or(target)
            } else {
                selected
            };
            let label = label.replace(['[', ']', '\n', '\r'], " ");
            let token = if cmd == "embed" {
                if !target.starts_with(crate::Domain::Notes.link_prefix()) {
                    return Err("Only note references can be embedded".into());
                }
                format!("{before}![{label}]({target}){after}")
            } else {
                format!("[{label}]({target})")
            };
            edit(s, a, b, &token, size(&token), 0)
        }
        "footnote" => {
            let mut n = 1;
            while s.contains(&format!("[^{n}]")) {
                n += 1
            }
            let marker = format!("[^{n}]");
            let text = format!("{}{marker}{}\n\n{marker}: ", &s[..b], &s[b..]);
            json!({"body":text,"location":size(&text),"length":0})
        }
        _ => return Err("Unknown editor action".into()),
    };
    Ok(result)
}

pub struct Span {
    pub kind: &'static str,
    pub start: usize,
    pub length: usize,
    pub target: Option<String>,
    pub file_name: Option<String>,
}

impl Span {
    fn new(kind: &'static str, start: usize, length: usize) -> Self {
        Self {
            kind,
            start,
            length,
            target: None,
            file_name: None,
        }
    }
}

pub fn spans(text: &str) -> Vec<Span> {
    use pulldown_cmark::{CodeBlockKind, Event, LinkType, Tag};
    let mut spans = vec![];
    let mut blocks = vec![];
    let mut fenced: Option<(String, std::ops::Range<usize>)> = None;
    let mut tokens = Vec::new();
    let (mut cursor, mut position) = (0, 0);
    for (event, mut range) in crate::markdown::events(text) {
        let mut target = None;
        let mut file_name = None;
        let raw = &text[range.clone()];
        let kind = match event {
            Event::Text(_) if fenced.is_some() => {
                if let Some((_, content)) = &mut fenced {
                    if content.start == content.end {
                        content.start = range.start;
                    }
                    content.end = range.end;
                }
                continue;
            }
            Event::End(pulldown_cmark::TagEnd::CodeBlock) => {
                if let Some((info, content)) = fenced.take() {
                    crate::highlight::tokens(text, &info, content, &mut tokens);
                }
                continue;
            }
            Event::Text(_) if raw.contains("==") || raw.contains("++") => {
                position += size(&text[cursor..range.start]);
                cursor = range.start;
                for (token, kind) in [("==", "highlight"), ("++", "underline")] {
                    let mut start = None;
                    let mut offset = 0;
                    let mut previous = 0;
                    for (i, _) in raw.match_indices(token) {
                        offset += size(&raw[previous..i]);
                        previous = i;
                        if let Some((at, loc)) = start {
                            let value: &str = &raw[at..i];
                            if !value.is_empty()
                                && !value.ends_with(char::is_whitespace)
                                && !value.contains('\n')
                            {
                                spans.push(Span::new(kind, position + loc, offset + 2 - loc));
                                start = None;
                                continue;
                            }
                        }
                        start = (!raw[i + 2..].starts_with(char::is_whitespace))
                            .then_some((i + 2, offset));
                    }
                }
                continue;
            }
            Event::Start(Tag::CodeBlock(CodeBlockKind::Fenced(info))) => {
                fenced = Some((info.into_string(), 0..0));
                blocks.push(range);
                continue;
            }
            Event::Start(Tag::Heading { .. })
                if crate::writing::prefix(raw).is_some_and(|p| p.starts_with('#')) =>
            {
                "heading"
            }
            Event::Start(Tag::BlockQuote(_)) if raw.starts_with("> ") => "quote",
            Event::Start(Tag::Strong) => "strong",
            Event::Start(Tag::Emphasis) => "emphasis",
            Event::Start(Tag::Strikethrough) => "strike",
            Event::InlineMath(_) | Event::DisplayMath(_) => "math",
            Event::FootnoteReference(_) => "footnote",
            Event::Start(Tag::DefinitionListTitle) => "definition",
            Event::Start(Tag::TableHead) => "tableHeader",
            Event::Code(_) => "inlineCode",
            Event::TaskListMarker(true) => "checked",
            Event::TaskListMarker(false) => "unchecked",
            Event::Start(
                Tag::Link {
                    dest_url,
                    link_type: LinkType::Inline,
                    ..
                }
                | Tag::Image {
                    dest_url,
                    link_type: LinkType::Inline,
                    ..
                },
            ) if link(&dest_url) => {
                if raw.starts_with('!') {
                    range.start += 1;
                }
                if dest_url.starts_with("haru-file:") {
                    let Some(label) =
                        crate::markdown::inline_prefix(&text[range.clone()], &dest_url)
                            .and_then(|s| s.strip_prefix('['))
                    else {
                        continue;
                    };
                    file_name = Some(label.to_owned());
                }
                target = Some(dest_url.into_string());
                "link"
            }
            _ => continue,
        };
        position += size(&text[cursor..range.start]);
        cursor = range.start;
        spans.push(Span {
            kind,
            start: position,
            length: size(&text[range]),
            target,
            file_name,
        });
    }
    let mut tokens = tokens.into_iter().peekable();
    let mut blocks = blocks.into_iter().peekable();
    let mut offset = 0;
    let mut byte = 0;
    for line in text.split('\n') {
        let length = size(line);
        while blocks.peek().is_some_and(|b| b.end <= byte) {
            blocks.next();
        }
        if blocks.peek().is_some_and(|b| b.start <= byte + line.len()) {
            spans.push(Span::new("code", offset, length));
            let (mut cursor, mut pos) = (byte, offset);
            while let Some((r, kind)) = tokens.next_if(|(r, _)| r.start < byte + line.len()) {
                pos += size(&text[cursor..r.start]);
                cursor = r.start;
                spans.push(Span::new(kind, pos, size(&text[r])));
            }
        } else if line.trim() == "---" || cells(line).is_some() {
            spans.push(Span::new(
                if line.trim() == "---" {
                    "divider"
                } else {
                    "table"
                },
                offset,
                length,
            ));
        }
        offset += length + 1;
        byte += line.len() + 1;
    }
    // Apply a table line's base font before any coincident header or inline style.
    spans.sort_by_key(|s| (s.start, s.kind != "table"));
    spans
}

pub fn decorations(text: &str) -> Value {
    Value::Array(
        spans(text)
            .into_iter()
            .map(|s| {
                let mut v = json!({"kind":s.kind,"start":s.start,"length":s.length});
                if let Some(target) = s.target {
                    v["target"] = json!(target);
                }
                v
            })
            .collect(),
    )
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn table_code_pipes() {
        assert_eq!(cells(r"| a | ``x`|y`` | a\|b |").unwrap().len(), 3);
        assert_eq!(cells("| `open | next |").unwrap().len(), 2);
    }
    #[test]
    fn table_navigation() {
        let s = "🌱\n| 이름 | 값 |\n| --- | --- |\n| a\\|b | 🍀 |";
        let next =
            |location, cmd| command(&json!({"body":s,"location":location,"command":cmd})).unwrap();
        let right = next(5, "next");
        assert_eq!(right["location"], 10);
        let below = next(10, "down");
        assert_eq!(below["length"], 2);
        let back = next(below["location"].as_u64().unwrap(), "back");
        assert_eq!(back["length"], 4);
        let more = next(below["location"].as_u64().unwrap(), "next");
        assert!(more["body"].as_str().unwrap().ends_with("\n|   |   |"));
        assert!(next(5, "column")["body"]
            .as_str()
            .unwrap()
            .contains("| --- | --- | --- |"));
        assert!(command(&json!({"body":s,"location":1,"command":"next"})).is_err());
    }
    #[test]
    fn links_and_code() {
        let spans = decorations("🌱[사이트](https://example.org)\n~~~rust\nfn x()\n~~~");
        assert_eq!(spans[0]["start"], 2);
        assert_eq!(spans[3]["kind"], "keyword");
        assert!(
            command(&json!({"body":"","location":0,"command":"link","target":"javascript:x"}))
                .is_err()
        );
    }
}

#[test]
fn inline_style_survives_utf16_roundtrip() {
    let bold = |s: &str, loc: usize| {
        command(&json!({"command":"wrap","label":"**","body":s,"location":loc,"length":3})).unwrap()
    };
    let styled = bold("a한🌱b", 1);
    assert_eq!(styled, json!({"body":"a**한🌱**b","location":3,"length":3}));
    assert_eq!(
        bold(styled["body"].as_str().unwrap(), 3),
        json!({"body":"a한🌱b","location":1,"length":3})
    );
}

// A Markdown block marker lives in the replicated text. Cutting a paragraph
// moves its reference with it. Never guess between duplicate markers.
fn block(v: &Value, s: &str, a: usize, b: usize, create: bool) -> Result<Value> {
    fn valid(id: &str) -> bool {
        id.len() == 32 && id.bytes().all(|c| c.is_ascii_hexdigit())
    }
    let requested = field(v, "label")?;
    if !valid(requested) {
        return Err("Invalid block identifier".into());
    }
    let mut fence = crate::markdown::fences(s);
    let mut current = None;
    let mut position = 0;
    let mut anchors = std::collections::HashMap::new();
    for raw in s.split('\n') {
        let end = position + raw.len();
        let line = raw.trim_end();
        if !fence.next().unwrap_or(false) && !line.is_empty() {
            let marker = line.rsplit_once(" ^haru-").filter(|(_, id)| valid(id));
            if let Some((content, id)) = marker {
                let loc = (!content.trim().is_empty()).then_some((position, content.len()));
                anchors
                    .entry(id.to_ascii_lowercase())
                    .and_modify(|x| *x = None)
                    .or_insert(loc);
            }
            if create && (position..=end).contains(&a) && b <= end && cells(line).is_none() {
                current = Some((position + line.len(), marker.map(|(_, id)| id)));
            }
        }
        position = end + 1;
    }
    if create {
        let (at, existing) = current.ok_or("Place the caret in one text paragraph")?;
        let id = existing.unwrap_or(requested).to_ascii_lowercase();
        let mut body = s.to_owned();
        if existing.is_none() && !anchors.contains_key(&id) {
            body.insert_str(at, &format!(" ^haru-{id}"));
        } else if existing.is_none() || !matches!(anchors.get(&id), Some(Some(_))) {
            return Err("Duplicate or empty block".into());
        }
        return Ok(
            json!({"body":body,"anchor":id,"location":size(&s[..a]),"length":size(&s[a..b])}),
        );
    }
    let (start, len) = anchors
        .get(&requested.to_ascii_lowercase())
        .copied()
        .flatten()
        .ok_or("The linked paragraph is missing or duplicated")?;
    Ok(json!({"body":s,"location":size(&s[..start]),"length":size(&s[start..start+len])}))
}

#[test]
fn stable_block_moves_and_rejects_ambiguous_or_invalid_targets() {
    let id = "b55c2882c3c94ecc909af9cd54f33677";
    let run = |text: &str, cmd: &str, caret: usize, len: usize| {
        command(&json!({"body":text,"command":cmd,"location":caret,"length":len,"label":id}))
    };
    let first = run("🌱\n한글  \ntail", "linkBlock", 3, 2).unwrap();
    assert_eq!(first["body"], format!("🌱\n한글 ^haru-{id}  \ntail"));
    assert_eq!(
        run(first["body"].as_str().unwrap(), "linkBlock", 3, 2).unwrap(),
        first
    );
    let renamed = format!("other\n새 🌱 ^haru-{id}");
    let target = run(&renamed, "findBlock", 0, 0).unwrap();
    assert_eq!(target["location"], 6);
    assert_eq!(target["length"], 4);
    assert!(run(&format!("{renamed}\n{renamed}"), "findBlock", 0, 0).is_err());
    assert!(run(&format!("```\n{renamed}\n```"), "findBlock", 0, 0).is_err());
    assert!(run("deleted", "findBlock", 0, 0).is_err());
    for text in ["", " ", "| x | y |", "```code"] {
        assert!(run(text, "linkBlock", 0, 0).is_err());
    }
    assert!(run("a\nb", "linkBlock", 0, 3).is_err());
    assert!(run("🌱", "linkBlock", 1, 0).is_err());
}

#[test]
fn source_ranges_in_utf16() {
    let text = "🌱 **한글** `[fake](https://example.org)`\n- [x] done\n~~~\n**plain**\n~~~";
    let spans = spans(text);
    assert_eq!(
        (spans[0].kind, spans[0].start, spans[0].length),
        ("strong", 3, 6)
    );
    assert_eq!(spans[1].kind, "inlineCode");
    assert_eq!(spans[2].kind, "checked");
    assert!(spans[3..].iter().all(|s| s.kind == "code"));
}

#[test]
fn slash_commands_replace_the_trigger_and_project_the_caret() {
    let run = |text: &str, cmd: &str| {
        command(
            &json!({"command":cmd,"body":text,"location":3,"length":size(text)-3,"label":"## "}),
        )
    };
    assert_eq!(
        run("🌱\n/제목", "slash.paragraph").unwrap(),
        json!({"body":"🌱\n## ","location":6,"length":0})
    );
    assert_eq!(
        run("🌱\n/code", "slash.code").unwrap(),
        json!({"body":"🌱\n```\n\n```\n","location":7,"length":0})
    );
    let table = run("🌱\n/table", "slash.table").unwrap();
    assert_eq!(table["location"], 5);
    assert_eq!(table["length"], 7);
    assert!(run("🌱\n/usr/local", "slash.code").is_err());
    assert!(run("🌱\nchanged", "slash.paragraph").is_err());
}

#[test]
fn contextual_styles() {
    assert_eq!(
        paragraphs("🌱a\nb", 0, 7, "## ").unwrap(),
        json!({"body":"## 🌱a\n## b","location":3,"length":8})
    );
    assert_eq!(
        paragraphs("a\nb", 0, 3, "1. ").unwrap(),
        json!({"body":"1. a\n2. b","location":3,"length":6})
    );
    assert_eq!(
        paragraphs("• a", 4, 5, "• ").unwrap(),
        json!({"body":"a","location":0,"length":1})
    );
    assert_eq!(
        paragraphs("```\na\n```", 4, 5, "## ").unwrap()["body"],
        "```\na\n```"
    );
    assert_eq!(
        paragraphs("# - 🌱", 8, 8, "").unwrap(),
        json!({"body":"- 🌱","location":4,"length":0})
    );
    let italic = |s: &str, at| {
        command(&json!({"command":"wrap","label":"*","body":s,"location":at,"length":1})).unwrap()
    };
    assert_eq!(italic("**a**", 2)["body"], "***a***");
    assert_eq!(italic("***a***", 3)["body"], "**a**");
    let marks = spans("🌱==한== ++x++ `==literal==`\n```\n++literal++\n```");
    let pairs: Vec<_> = marks
        .iter()
        .filter(|m| matches!(m.kind, "highlight" | "underline"))
        .map(|m| (m.kind, m.start, m.length))
        .collect();
    assert_eq!(pairs, [("highlight", 2, 5), ("underline", 8, 5)]);
}

#[cfg(test)]
proptest::proptest! {
    #[test]
    fn unicode_offsets(prefix in "[a-z한é🌱 ]{0,40}") {
        let start = prefix.encode_utf16().count();
        let text = format!("{prefix}🙂needle");
        assert_eq!(byte(&text, start).unwrap(), prefix.len());
        assert!(byte(&text, start + 1).is_err());
        let ranges = haru_search::ranges(&text, "needle");
        assert_eq!(ranges, [(start + 2, 6)]);
        for (at, length) in ranges {
            assert_eq!(&text[byte(&text, at).unwrap()..byte(&text, at + length).unwrap()], "needle");
        }
    }
}

#[test]
fn shared_extensions_preserve_editable_source() {
    let text = "# 한글 🌱 {#topic .blue}\n\nA | B\n---|---\n1 | 2\n\nTerm\n: definition\n\nSee [^note] and $x_1$.\n\n[^note]: detail";
    let spans = spans(text);
    let units: Vec<_> = text.encode_utf16().collect();
    for (kind, value) in [
        ("tableHeader", "A | B"),
        ("definition", "Term"),
        ("footnote", "[^note]"),
        ("math", "$x_1$"),
    ] {
        assert!(
            spans.iter().any(|s| s.kind == kind
                && String::from_utf16(&units[s.start..s.start + s.length])
                    .unwrap()
                    .trim()
                    == value),
            "{kind}"
        );
    }
    assert_eq!(crate::writing::outline(text)[0]["title"], "한글 🌱");
    assert!(!self::spans("`$x$` and $unfinished")
        .iter()
        .any(|s| s.kind == "math"));
}
