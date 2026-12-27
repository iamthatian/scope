//! Platform-independent edits. Public offsets use UTF-16 for TextKit.
use crate::{
    field,
    writing::{link, Fence},
    Result,
};
use serde_json::{json, Value};

pub(crate) fn byte(text: &str, offset: usize) -> Result<usize> {
    let mut n = 0;
    for (i, c) in text.char_indices() {
        if n == offset {
            return Ok(i);
        }
        n += c.len_utf16();
        if n > offset {
            break;
        }
    }
    if n == offset {
        Ok(text.len())
    } else {
        Err("Invalid selection".into())
    }
}
fn size(s: &str) -> usize {
    s.encode_utf16().count()
}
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
    let mut code = false;
    for (i, c) in line.char_indices() {
        if escaped {
            escaped = false;
            continue;
        }
        match c {
            '\\' => escaped = true,
            '`' => code = !code,
            '|' if !code => bars.push(i),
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
    let mut fence = Fence::default();
    for line in s.split('\n') {
        if offset <= a {
            current = lines.len()
        }
        lines.push((
            offset,
            line,
            if fence.code(line) { None } else { cells(line) },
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

fn list_action(s: &str, a: usize, cmd: &str) -> Option<Value> {
    let start = s[..a].rfind('\n').map_or(0, |i| i + 1);
    let end = s[a..].find('\n').map_or(s.len(), |i| a + i);
    let line = &s[start..end];
    if cmd == "listSpace" && a - start > 128 {
        return None;
    }
    let mut fence = Fence::default();
    if s[..end].split('\n').map(|l| fence.code(l)).last()? {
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
            if !matches!(token, "*" | "**" | "~~" | "`") {
                return Err("Unsupported inline style".into());
            }
            let surrounded = s[..a].ends_with(token) && s[b..].starts_with(token);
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
                if !target.starts_with("haru-notes://note/") {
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

pub fn decorations(text: &str) -> Value {
    let mut fence = Fence::default();
    let mut spans = vec![];
    let mut offset = 0;
    for line in text.split('\n') {
        let length = size(line);
        if fence.code(line) {
            spans.push(json!({"kind":"code","start":offset,"length":length}));
            let mut pos = offset;
            for token in line.split_inclusive(|c: char| !c.is_alphanumeric() && c != '_') {
                let word = token.trim_end_matches(|c: char| !c.is_alphanumeric() && c != '_');
                if matches!(
                    word,
                    "fn" | "pub"
                        | "let"
                        | "mut"
                        | "func"
                        | "var"
                        | "struct"
                        | "class"
                        | "enum"
                        | "if"
                        | "else"
                        | "while"
                        | "for"
                        | "in"
                        | "match"
                        | "return"
                        | "def"
                        | "import"
                        | "from"
                        | "const"
                        | "function"
                        | "async"
                        | "await"
                        | "true"
                        | "false"
                        | "nil"
                        | "null"
                        | "self"
                        | "use"
                        | "impl"
                        | "switch"
                        | "case"
                ) {
                    spans.push(json!({"kind":"keyword","start":pos,"length":size(word)}))
                }
                pos += size(token)
            }
        } else if line.trim() == "---" || cells(line).is_some() {
            spans.push(json!({"kind":if line.trim()=="---"{"divider"}else{"table"},"start":offset,"length":length}))
        } else {
            let mut rest = line;
            while let Some((_, tail)) = rest.split_once("](") {
                let Some((url, end)) = tail.split_once(')') else {
                    break;
                };
                if link(url) {
                    let before = &line[..line.len() - tail.len() - 2];
                    if let Some(i) = before.rfind('[') {
                        spans.push(json!({"kind":"link","start":offset+size(&before[..i]),"length":size(&before[i..])+size(url)+3,"target":url}));
                    }
                }
                rest = end;
            }
        }
        offset += length + 1;
    }
    Value::Array(spans)
}
#[cfg(test)]
mod tests {
    use super::*;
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
        let spans = decorations("🌱[사이트](https://example.org)\n~~~\nfn x()\n~~~");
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
    let mut fence = Fence::default();
    let mut current = None;
    let mut position = 0;
    let mut anchors = std::collections::HashMap::new();
    for raw in s.split('\n') {
        let end = position + raw.len();
        let line = raw.trim_end();
        if !fence.code(line) && !line.is_empty() {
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
