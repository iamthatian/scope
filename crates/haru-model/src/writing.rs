use serde_json::{json, Value};

/// Markdown block prefixes stored separately from paragraph contents.
pub fn prefix(line: &str) -> Option<&str> {
    let (marker, _) = line.split_once(' ')?;
    (marker == ">" || (1..=6).contains(&marker.len()) && marker.bytes().all(|b| b == b'#'))
        .then(|| &line[..marker.len() + 1])
}

pub struct Heading {
    pub title: String,
    pub level: usize,
    pub offset: usize,
}

// Haru stores ATX markers at the start of a paragraph. Other CommonMark
// headings (e.g. setext, quoted) are not fold boundaries in the editor.
pub fn headings(body: &str) -> Vec<Heading> {
    let mut headings = Vec::new();
    let (mut cursor, mut offset) = (0, 0);
    for (event, range) in crate::markdown::events(body) {
        let pulldown_cmark::Event::Start(pulldown_cmark::Tag::Heading {
            id, classes, attrs, ..
        }) = event
        else {
            continue;
        };
        if range.start > 0 && body.as_bytes()[range.start - 1] != b'\n' {
            continue;
        }
        let line = body[range.clone()].lines().next().unwrap_or_default();
        if let Some(marker) = prefix(line).filter(|s| s.starts_with('#')) {
            let mut title = line[marker.len()..].trim();
            if id.is_some() || !classes.is_empty() || !attrs.is_empty() {
                if let Some((label, _)) = title.rsplit_once('{') {
                    title = label.trim_end();
                }
            }
            if !title.is_empty() {
                offset += haru_text::utf16_len(&body[cursor..range.start]);
                cursor = range.start;
                headings.push(Heading {
                    title: title.into(),
                    level: marker.len() - 1,
                    offset,
                });
            }
        }
    }
    headings
}

pub fn outline(body: &str) -> Value {
    Value::Array(
        headings(body)
            .into_iter()
            .map(|h| json!({"title":h.title,"level":h.level,"offset":h.offset}))
            .collect(),
    )
}
#[test]
fn utf16_offsets_and_fences() {
    let result = outline("🌱한\n## 제목\n~~~\n# ignored\n~~~\n> ok");
    assert_eq!(result, json!([{"title":"제목","level":2,"offset":4}]));
}

pub use haru_api::links::editable as link;

/// Count user-visible text, excluding list prefixes and link destinations.
pub fn statistics(body: &str) -> Value {
    use pulldown_cmark::{Event, TagEnd};
    use unicode_segmentation::UnicodeSegmentation;
    let mut visible = String::new();
    for (event, _) in crate::markdown::events(body) {
        match event {
            Event::InlineMath(s)
            | Event::DisplayMath(s)
            | Event::Text(s)
            | Event::Code(s)
            | Event::Html(s)
            | Event::InlineHtml(s) => visible.push_str(&s),
            Event::End(
                TagEnd::TableCell
                | TagEnd::DefinitionListTitle
                | TagEnd::DefinitionListDefinition
                | TagEnd::Paragraph
                | TagEnd::Item
                | TagEnd::Heading(_)
                | TagEnd::CodeBlock,
            )
            | Event::HardBreak
            | Event::SoftBreak => visible.push(' '),
            _ => {}
        }
    }
    let characters = body
        .split('\n')
        .map(|line| line.graphemes(true).count())
        .sum::<usize>()
        + body.matches('\n').count();
    json!({"words":visible.unicode_words().count(),"characters":characters})
}
#[test]
fn statistics_excludes_markup() {
    assert_eq!(
        statistics("## 하루 기록\n1. [hello](https://example.org)\n- [x] done")["words"],
        4
    );
    assert_eq!(statistics("한👩‍💻")["characters"], 2);
}

pub use haru_search::normalize;

// Match in the same coordinate space as FTS. Expand partial matches (including
// lowercase expansions) to complete graphemes in the original UTF-16 source.
pub fn occurrence(body: &str, query: &str, cursor: usize, backward: bool) -> Value {
    use unicode_segmentation::UnicodeSegmentation;
    let phrase = haru_search::phrase(query);
    let needle = normalize(phrase.unwrap_or(query));
    if needle.is_empty() {
        return Value::Null;
    }
    let haystack = normalize(body);
    if !haystack.contains(&needle) {
        if phrase.is_some() {
            return Value::Null;
        }
        let hits = haru_search::ranges(body, query);
        return json!(if backward {
            hits.iter()
                .rev()
                .find(|(start, len)| start + len <= cursor)
                .or(hits.last())
        } else {
            hits.iter()
                .find(|(start, _)| *start >= cursor)
                .or(hits.first())
        });
    }
    let mut hits = haystack.match_indices(&needle).peekable();
    let mut byte = 0;
    let mut offset = 0;
    let mut start = None;
    let mut fallback = None;
    let mut previous = None;
    for g in body.graphemes(true) {
        if hits.peek().is_none() {
            break;
        }
        byte += if g.is_ascii() {
            g.len()
        } else {
            normalize(g).len()
        };
        let end = offset + haru_text::utf16_len(g);
        while let Some(&(pos, _)) = hits.peek() {
            if pos >= byte {
                break;
            }
            let from = *start.get_or_insert(offset);
            if pos + needle.len() > byte {
                break;
            }
            let range = (from, end - from);
            if backward {
                if end <= cursor {
                    previous = Some(range)
                } else if previous.is_some() {
                    return json!(previous);
                }
                fallback = Some(range);
            } else if from >= cursor {
                return json!(range);
            } else {
                fallback.get_or_insert(range);
            }
            hits.next();
            start = None;
        }
        offset = end;
    }
    json!(previous.or(fallback))
}

pub fn sections(body: &str) -> Value {
    let mut rows: Vec<Value> = vec![];
    let mut stack: Vec<(usize, usize)> = vec![];
    let mut headings = headings(body).into_iter().peekable();
    let mut content = String::new();
    let mut offset = 0;
    for line in body.split_inclusive('\n') {
        if let Some(Heading { title, level, .. }) = headings.next_if(|h| h.offset == offset) {
            if let Some(last) = rows.last_mut() {
                last["body"] = json!(content);
            } else if !content.is_empty() {
                rows.push(json!({"title":"","level":0,"offset":0,"body":content,"parents":[]}));
            }
            content.clear();
            while stack.last().is_some_and(|(l, _)| *l >= level) {
                stack.pop();
            }
            rows.push(json!({"title":title,"level":level,"offset":offset,"parents":stack.iter().map(|(_,p)|p).collect::<Vec<_>>()}));
            stack.push((level, offset));
            offset += haru_text::utf16_len(line);
            continue;
        }
        content.push_str(line);
        offset += haru_text::utf16_len(line);
    }
    if let Some(last) = rows.last_mut() {
        last["body"] = json!(content);
    } else {
        rows.push(json!({"title":"","level":0,"offset":0,"body":content,"parents":[]}));
    }
    for row in &mut rows {
        let mut parts = vec![];
        let mut fence = crate::markdown::fences(row["body"].as_str().unwrap_or_default());
        let mut plain = String::new();
        for line in row["body"]
            .as_str()
            .unwrap_or_default()
            .split_inclusive('\n')
        {
            if !fence.next().unwrap_or(false) {
                if let Some(math) = line
                    .trim()
                    .strip_prefix("$$")
                    .and_then(|s| s.strip_suffix("$$"))
                    .and_then(|s| crate::notation::render(s).ok())
                {
                    if !plain.is_empty() {
                        parts.push(json!({"text":plain}));
                        plain.clear();
                    }
                    parts.push(json!({"math":math}));
                    continue;
                }
                let trimmed = line.trim();
                let embed = trimmed
                    .starts_with("![")
                    .then(|| {
                        crate::markdown::links(trimmed).find(|link| {
                            link.image
                                && link.range == (0..trimmed.len())
                                && link.inline_prefix(trimmed).is_some()
                        })
                    })
                    .flatten();
                if let Some((crate::Domain::Notes, id)) = embed
                    .as_ref()
                    .and_then(|link| haru_api::links::entity(&link.target))
                {
                    if !plain.is_empty() {
                        parts.push(json!({"text":plain}));
                        plain.clear();
                    }
                    parts.push(json!({"note":id}));
                    continue;
                }
            }
            plain.push_str(line);
        }
        if !plain.is_empty() {
            parts.push(json!({"text":plain}));
        }
        drop(fence);
        row["parts"] = Value::Array(parts);
    }
    Value::Array(rows)
}
#[test]
fn reading_and_navigation() {
    let body = "🌱e\u{301} É";
    assert_eq!(occurrence(body, "é", 0, false), json!([2, 2]));
    assert_eq!(occurrence(body, "é", 4, false), json!([5, 1]));
    assert_eq!(occurrence(body, "é", 0, true), json!([5, 1]));
    assert_eq!(occurrence(body, "é", 5, true), json!([2, 2]));
    assert_eq!(occurrence("한글", "한", 0, false), json!([0, 3]));
    let s = sections("🌱\n# a\n~~~\n# code\n~~~\n## b\n# c");
    assert_eq!(s[2]["parents"], json!([3]));
    assert_eq!(s[3]["parents"], json!([]));
}

#[test]
fn embedded_notes_ignore_fences() {
    let s = sections("![first](haru-notes://note/a)\n~~~\n![second](haru-notes://note/b)\n~~~");
    assert_eq!(s[0]["parts"][0]["note"], "a");
    assert!(s[0]["parts"][1]["text"].is_string());
}

/// Half-open UTF-16 paragraph range under the heading containing the caret.
/// The heading stays visible. Fenced headings are ordinary paragraph content.
pub fn fold(body: &str, caret: usize) -> Value {
    let headings = outline(body);
    let list = headings.as_array().unwrap();
    let index = list.partition_point(|h| h["offset"].as_u64().unwrap() as usize <= caret);
    if index == 0 {
        return Value::Null;
    }
    let h = &list[index - 1];
    let header = h["offset"].as_u64().unwrap() as usize;
    let level = h["level"].as_u64();
    let end = list[index..]
        .iter()
        .find(|x| x["level"].as_u64() <= level)
        .map(|x| x["offset"].as_u64().unwrap() as usize)
        .unwrap_or_else(|| haru_text::utf16_len(body));
    let Some(start) = body
        .encode_utf16()
        .enumerate()
        .skip(header)
        .find_map(|(n, c)| (c == 10).then_some(n + 1))
    else {
        return Value::Null;
    };
    if start >= end {
        return Value::Null;
    }
    json!({"header":header,"start":start,"end":end})
}
#[test]
fn nested_fold_offsets() {
    let s = "🌱\n# a\ntext\n## b\n~~~\n# c\n~~~\n# d";
    assert_eq!(fold(s, 4), json!({"header":3,"start":7,"end":29}));
    assert_eq!(fold(s, 23), json!({"header":12,"start":17,"end":29}));
    assert!(fold(s, 30).is_null());
}
