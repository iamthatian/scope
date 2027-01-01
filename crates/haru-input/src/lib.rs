//! Pure capture analysis. Candidates are provided by the caller within its privacy boundary.
//! All ranges refer to the original string. Only explicit acceptance mutates a document.
mod duration;
mod time;
use chrono::{DateTime, Utc};
use haru_api::{
    input::{Candidate, Kind, Surface},
    Domain, Input,
};
use haru_text::normalize as key;
use serde_json::{json, Value};
use Kind::*;

fn initials(s: &str) -> String {
    const JAMO: [char; 19] = [
        'ㄱ', 'ㄲ', 'ㄴ', 'ㄷ', 'ㄸ', 'ㄹ', 'ㅁ', 'ㅂ', 'ㅃ', 'ㅅ', 'ㅆ', 'ㅇ', 'ㅈ', 'ㅉ', 'ㅊ',
        'ㅋ', 'ㅌ', 'ㅍ', 'ㅎ',
    ];
    s.chars()
        .filter(|c| !c.is_whitespace())
        .map(|c| haru_text::hangul_initial_index(c).map_or(c, |i| JAMO[i]))
        .collect()
}
fn score(s: &str, q: &str) -> u8 {
    if s == q {
        5
    } else if s.starts_with(q) {
        4
    } else if initials(s).starts_with(q) {
        3
    } else if s.contains(q) {
        2
    } else {
        // Reuse the matcher scratch space across a picker pass. The query
        // and candidate have already been normalized by Haru.
        use nucleo_matcher::{Config, Matcher, Utf32Str};
        thread_local! {
            static MATCHER: std::cell::RefCell<Matcher> = std::cell::RefCell::new({
                let mut config = Config::DEFAULT;
                config.ignore_case = false;
                config.normalize = false;
                Matcher::new(config)
            });
        }
        MATCHER.with(|matcher| {
            let (mut a, mut b) = (Vec::new(), Vec::new());
            u8::from(
                matcher
                    .borrow_mut()
                    .fuzzy_match_greedy(Utf32Str::new(s, &mut a), Utf32Str::new(q, &mut b))
                    .is_some(),
            )
        })
    }
}
const PRIORITIES: [(&str, &str, &str, i32); 4] = [
    ("high", "높음", "1", 3),
    ("medium", "보통", "2", 2),
    ("low", "낮음", "3", 1),
    ("none", "없음", "0", 0),
];
fn trigger(s: &str, task: bool) -> Option<(Kind, &str)> {
    if task {
        if let Some(q) = s.strip_prefix("/blocked:") {
            return Some((Blocked, q.trim_matches('"')));
        }
    }
    if let Some(q) = s.strip_prefix("[[") {
        let q = q.trim_matches('"').trim();
        return (!q.contains(']')).then_some((Reference, q));
    }
    let q = s.get(1..)?;
    Some((
        match s.as_bytes()[0] {
            b'#' if !(q.starts_with(|c: char| c.is_ascii_digit())
                || (matches!(q.len(), 6 | 8) && q.bytes().all(|b| b.is_ascii_hexdigit()))) =>
            {
                Tag
            }
            b'~' if !q.starts_with(['~', '/']) => Destination,
            b'!' if task => Priority,
            b'@' => Person,
            b'/' if !q.contains('/') => Command,
            _ => return None,
        },
        q.trim_matches('"'),
    ))
}
fn words(s: &str) -> Vec<(usize, usize)> {
    let mut result = vec![];
    let mut start = None;
    let mut quote = false;
    let mut wiki = false;
    let mut code = haru_text::markdown::code(s).peekable();
    for (i, c) in s.char_indices() {
        while code.peek().is_some_and(|range| range.end <= i) {
            code.next();
        }
        if code.peek().is_some_and(|range| range.contains(&i)) {
            if let Some(a) = start.take() {
                result.push((a, i));
            }
            quote = false;
            wiki = false;
            continue;
        }
        if c == '\n' || (c.is_whitespace() && !quote && !wiki) {
            if let Some(a) = start.take() {
                result.push((a, i))
            }
            quote = false;
            wiki = false;
        } else {
            let token_start = start.is_none();
            let a = *start.get_or_insert(i);
            if c == '"' && (quote || matches!(&s[a..i], "#" | "~" | "@" | "/blocked:" | "[[")) {
                quote = !quote
            }
            if token_start && s[i..].starts_with("[[") {
                wiki = true;
            }
            if wiki && s[i..].starts_with("]]") {
                wiki = false;
            }
        }
    }
    if let Some(a) = start {
        result.push((a, s.len()))
    }
    result
}
fn span(s: &str, a: usize, b: usize) -> (usize, usize) {
    (
        haru_text::utf16_len(&s[..a]),
        haru_text::utf16_len(&s[a..b]),
    )
}
fn token(k: Kind, name: &str) -> String {
    let prefix = match k {
        Tag => "#",
        Destination => "~",
        Person => "@",
        Priority => "!",
        Command => "/",
        _ => "",
    };
    if name.contains(char::is_whitespace) {
        format!("{prefix}\"{name}\"")
    } else {
        format!("{prefix}{name}")
    }
}
fn complete(
    now: DateTime<Utc>,
    d: Domain,
    q: &Input,
    active: &str,
    options: &[&Candidate],
) -> Vec<Value> {
    let task = d == Domain::Tasks && q.surface != Surface::Body;
    let Some((kind, query)) = trigger(active, task) else {
        return vec![];
    };
    let query = key(query);
    let mut matches = vec![];
    let mut offer = |id: &str, name: &str, insert: String, rank: u8, domain: Domain| {
        if rank == 0 {
            return;
        }
        // The block picker scrolls through the full catalog.
        let limit = if kind == Command && q.surface == Surface::Body {
            usize::MAX
        } else {
            8
        };
        let position = matches.partition_point(|(r, _)| *r >= rank);
        if position < limit {
            matches.insert(
                position,
                (
                    rank,
                    json!({"kind":kind,"name":name,"id":id,"insert":insert,"domain":domain}),
                ),
            );
            matches.truncate(limit);
        }
    };
    if kind == Priority {
        for (name, ko, n, _) in PRIORITIES {
            offer(
                name,
                name,
                token(kind, name),
                [name, ko, n]
                    .iter()
                    .map(|s| score(s, &query))
                    .max()
                    .unwrap(),
                d,
            )
        }
    } else if kind == Command {
        if q.surface == Surface::Body {
            let mut block = |name: &str, alias: &str, ko: &str, insert: &str| {
                let rank = score(&key(name), &query)
                    .max(score(alias, &query))
                    .max(score(ko, &query));
                offer(alias, name, insert.into(), rank, d);
            };
            block("Text", "body", "본문", "");
            for level in 1..=3 {
                block(
                    &format!("Heading {level}"),
                    &format!("h{level}"),
                    &format!("제목{level}"),
                    &format!("{} ", "#".repeat(level)),
                );
            }
            block("Checklist", "todo", "체크리스트", "- [ ] ");
            block("Bulleted list", "ul", "글머리", "• ");
            block("Numbered list", "ol", "번호", "1. ");
            block("Quote", "blockquote", "인용", "> ");
            block("Divider", "hr", "구분선", "---\n");
            let zone = q
                .zone
                .as_deref()
                .and_then(|z| z.parse().ok())
                .unwrap_or(chrono_tz::UTC);
            block(
                "Date",
                "date",
                "날짜",
                &now.with_timezone(&zone).date_naive().to_string(),
            );
            block("Embed task", "task", "작업", "");
            block("Embed note", "note", "노트", "");
            block("Embed journal entry", "journal", "일기", "");
            match d {
                Domain::Notes => {
                    block("Code block", "fence", "코드", "```\n\n```");
                    block(
                        "Table",
                        "table",
                        "표",
                        "| Heading | Heading |\n| --- | --- |\n|   |   |",
                    );
                    block("Link to note", "reference", "노트", "[[");
                }
                Domain::Journal => {
                    block("Prompt", "prompt", "질문", "What stayed with me today?\n");
                    block("Gratitude", "gratitude", "감사", "I’m grateful for ");
                    block(
                        "Reflection",
                        "reflection",
                        "회고",
                        "What did I learn today?\n",
                    );
                    block("Mood", "mood", "기분", "Today I feel ");
                }
                Domain::Tasks => {
                    block("Task reference", "reference", "작업", "[[");
                    block("Label", "label", "태그", "#");
                }
            }
            for level in 4..=6 {
                block(
                    &format!("Heading {level}"),
                    &format!("h{level}"),
                    &format!("제목{level}"),
                    &format!("{} ", "#".repeat(level)),
                );
            }
        } else if task {
            for (name, insert) in [
                ("blocked", "/blocked:"),
                ("tomorrow", "tomorrow "),
                ("priority", "!"),
            ] {
                offer(name, name, insert.into(), score(name, &query), d)
            }
        }
    } else {
        let mut best: Vec<(u8, &Candidate)> = Vec::with_capacity(9);
        for &c in options.iter().filter(|c| {
            c.kind == kind
                || (kind == Blocked && c.kind == Reference && c.domain == Domain::Tasks)
                || (kind == Person && matches!(c.kind, Reference | Destination))
        }) {
            // A full prefix shortlist can only be improved by an exact match.
            // Most candidates already use composed names. Avoid allocating a folded
            // string and formatting Markdown for every possible result.
            let rank = if c.name == query {
                5
            } else if c
                .name
                .strip_prefix(&query)
                .is_some_and(|suffix| suffix.starts_with(|c: char| c.is_ascii()))
            {
                4
            } else if best.len() == 8 && best[7].0 >= 4 {
                if haru_text::key_chars(&c.name).eq(query.chars()) {
                    5
                } else {
                    continue;
                }
            } else {
                score(&key(&c.name), &query)
            };
            if rank == 0 {
                continue;
            }
            let pos = best.partition_point(|(r, _)| *r >= rank);
            if pos < 8 {
                best.insert(pos, (rank, c));
                best.truncate(8);
            }
        }
        for (rank, c) in best {
            let insert = if kind == Blocked {
                format!("/blocked:\"{}\"", c.name.replace('"', ""))
            } else if c.kind == Reference {
                format!("[{}]({})", c.name.replace(['[', ']'], ""), c.id)
            } else if kind == Person && c.kind == Destination {
                format!("@{}", c.name)
            } else {
                token(c.kind, &c.name)
            };
            let emitted_kind = if kind == Person && c.kind != Person {
                c.kind
            } else {
                kind
            };
            let position = matches.partition_point(|(r, _)| *r >= rank);
            if position < 8 {
                matches.insert(
                    position,
                    (
                        rank,
                        json!({"kind":emitted_kind,"name":c.name,"id":c.id,"insert":insert,"domain":c.domain}),
                    ),
                );
                matches.truncate(8);
            }
        }
    }
    matches.into_iter().map(|(_, v)| v).collect()
}

pub fn analyze(d: Domain, q: &Input, now: DateTime<Utc>) -> Result<Value, haru_api::Error> {
    let s = q.body.as_str();
    let empty = json!({"title":s,"fields":{},"matches":[],"spans":[],"suggestions":[]});
    if q.marked == Some(true) || s.is_empty() {
        return Ok(empty);
    }
    let caret = if let Some(n) = q.caret {
        haru_text::byte_at_utf16(s, n as usize).ok_or("Invalid UTF-16 caret")?
    } else {
        s.len()
    };
    let options: Vec<_> = q
        .candidates
        .iter()
        .flatten()
        .filter(|c| {
            c.domain == d
                || (c.kind == Reference && c.domain != Domain::Journal && d != Domain::Journal)
        })
        .collect();
    let mut words = if q.surface == Surface::Body {
        // Only tokenize the caret line. Fence state is the sole dependency on preceding lines.
        let start = s[..caret].rfind('\n').map_or(0, |at| at + 1);
        let end = s[caret..].find('\n').map_or(s.len(), |n| caret + n);
        if haru_text::markdown::fences(&s[..end])
            .last()
            .unwrap_or(false)
        {
            return Ok(empty);
        }
        words(&s[start..end])
            .into_iter()
            .map(|(a, b)| (start + a, start + b))
            .collect()
    } else {
        words(s)
    };
    if let Some(ignored) = &q.dismissed {
        // Ignore the entire previous phrase, including nested date tokens.
        if !ignored.is_empty() {
            let mut full = q.clone();
            full.dismissed = None;
            let prior = analyze(d, &full, now)?;
            let ranges: Vec<_> = prior["spans"]
                .as_array()
                .unwrap()
                .iter()
                .filter_map(|v| {
                    let a = v["start"].as_u64()? as u32;
                    ignored
                        .contains(&a)
                        .then(|| a..a + v["length"].as_u64().unwrap() as u32)
                })
                .collect();
            words.retain(|&(a, _)| {
                let pos = haru_text::utf16_len(&s[..a]) as u32;
                !ranges.iter().any(|r| r.contains(&pos))
            });
        }
    }
    let mut out = empty;
    if let Some(&(a, b)) = words.iter().find(|&&(a, b)| a < caret && caret <= b) {
        let active = &s[a..caret];
        if q.surface == Surface::Body
            && active.starts_with('/')
            && (caret != b
                || !s[..a]
                    .rsplit('\n')
                    .next()
                    .unwrap_or_default()
                    .trim()
                    .is_empty())
        {
            return Ok(out);
        }
        let (start, length) = span(s, a, b);
        out["start"] = json!(start);
        out["length"] = json!(length);
        out["matches"] = json!(complete(now, d, q, active, &options));
    }
    if q.surface == Surface::Body {
        return Ok(out);
    }
    let mut edits = vec![];
    let mut fields = json!({});
    let mut partial_fields: std::collections::HashMap<(usize, usize), Value> =
        std::collections::HashMap::new();
    let mut tags = vec![];
    let mut dependencies = vec![];
    let task = d == Domain::Tasks;
    let search = q.surface == Surface::Search;
    for &(a, b) in &words {
        let word = &s[a..b];
        let Some((kind, name)) = trigger(word, task) else {
            continue;
        };
        // Reference, person and slash-command completions insert text. They never
        // need a second catalog pass to resolve task metadata.
        if !matches!(kind, Tag | Destination | Priority | Blocked) {
            continue;
        }
        if name.is_empty() || word.matches('"').count() == 1 {
            continue;
        }
        let norm = key(name);
        if kind == Blocked && !search {
            let mut tasks = options.iter().filter(|c| {
                c.kind == Reference && c.domain == Domain::Tasks && key(&c.name) == norm
            });
            if let Some(c) = tasks.next().filter(|_| tasks.next().is_none()) {
                let id = c.id.rsplit('/').next().unwrap().to_string();
                if !dependencies.contains(&id) {
                    dependencies.push(id.clone())
                }
                partial_fields.insert((a, b), json!({"dependencies": [id]}));
                edits.push((a, b, "dependencies"));
            }
            continue;
        }
        let mut exact = options
            .iter()
            .filter(|c| c.kind == kind && key(&c.name) == norm);
        let candidate = exact.next().filter(|_| exact.next().is_none());
        let k = match kind {
            Priority if !search => {
                let Some((_, _, _, v)) = PRIORITIES
                    .iter()
                    .find(|(en, ko, n, _)| [*en, *ko, *n].contains(&norm.as_str()))
                else {
                    continue;
                };
                fields["priority"] = json!(v);
                partial_fields.insert((a, b), json!({"priority": v}));
                "priority"
            }
            Tag if candidate.is_some() => {
                let id = candidate.unwrap().id.clone();
                if !tags.contains(&id) {
                    tags.push(id.clone())
                }
                partial_fields.insert((a, b), json!({"tagIDs": [id]}));
                "tagIDs"
            }
            Destination if candidate.is_some() => {
                let id = candidate.unwrap().id.clone();
                fields["collectionID"] = json!(id);
                partial_fields.insert((a, b), json!({"collectionID": id}));
                "collectionID"
            }
            _ => continue,
        };
        edits.push((a, b, k));
    }
    if !dependencies.is_empty() {
        fields["dependencies"] = json!(dependencies)
    }
    if !tags.is_empty() {
        fields["tagIDs"] = json!(tags)
    }
    if task || search {
        let explicit_edits = edits.len();
        time::parse(q, &words, now, search, &mut fields, &mut edits)?;
        // Each scheduling span can be accepted on its own. Reparse just that
        // span so partial acceptance never inherits unrelated aggregate fields.
        for &(a, b, _) in &edits[explicit_edits..] {
            let body = &s[a..b];
            let mut part = q.clone();
            part.body = body.to_string();
            part.caret = None;
            part.dismissed = None;
            let mut part_fields = json!({});
            let mut part_edits = vec![];
            if time::parse(
                &part,
                &[(0, body.len())],
                now,
                search,
                &mut part_fields,
                &mut part_edits,
            )
            .is_ok()
                && part_fields
                    .as_object()
                    .is_some_and(|values| !values.is_empty())
            {
                partial_fields.insert((a, b), part_fields);
            }
        }
    }
    let mut title = String::new();
    let mut cursor = 0;
    let (mut last, mut units) = (0, 0);
    edits.sort_unstable();
    for (a, b, k) in edits {
        units += haru_text::utf16_len(&s[last..a]);
        last = a;
        let (start, length) = (units, haru_text::utf16_len(&s[a..b]));
        let mut span = json!({"start":start,"length":length,"kind":k,"text":&s[a..b]});
        if let Some(parsed) = partial_fields.get(&(a, b)) {
            span["fields"] = parsed.clone();
        }
        out["spans"].as_array_mut().unwrap().push(span);
        if a >= cursor {
            title.push_str(&s[cursor..a]);
            cursor = b;
            if s[b..].starts_with(' ') {
                cursor += 1
            }
        }
    }
    title.push_str(&s[cursor..]);
    out["title"] = json!(title.trim());
    out["fields"] = fields;
    if !search && title.trim().chars().count() >= 3 && out["matches"].as_array().unwrap().is_empty()
    {
        let title = key(title.trim());
        let mut suggestions = vec![];
        for c in options
            .iter()
            .filter(|c| c.kind == Reference && c.domain == d)
        {
            let n = key(&c.name);
            let common = title
                .split_whitespace()
                .filter(|w| w.chars().count() >= 2 && n.split_whitespace().any(|v| v == *w))
                .count();
            if common > 0 || n == title.trim() {
                suggestions.push((common, n == title.trim(), c));
            }
        }
        suggestions.sort_by_key(|&(count, exact, _)| std::cmp::Reverse((exact, count)));
        let mut seen = std::collections::HashSet::new();
        for (_, exact, c) in suggestions.into_iter().take(3) {
            let kind = if exact && task { Duplicate } else { Related };
            let list = out["suggestions"].as_array_mut().unwrap();
            list.push(json!({"kind":kind,"name":c.name,"id":c.id,"insert":c.id,"domain":d}));
            for meta in options.iter().filter(|m| {
                m.domain == d
                    && ((m.kind == Tag && c.tags.as_ref().is_some_and(|ids| ids.contains(&m.id)))
                        || (m.kind == Destination && c.destination.as_ref() == Some(&m.id)))
            }) {
                if seen.insert(&meta.id) {
                    list.push(json!({"kind":meta.kind,"name":meta.name,"id":meta.id,"insert":token(meta.kind,&meta.name),"domain":d}))
                }
            }
        }
    }
    Ok(out)
}

/// Resolve names against a caller-authorized, local task snapshot.
pub fn task(
    body: &str,
    zone: &str,
    locale: Option<&str>,
    items: &[Value],
    groups: &[Value],
    dismissed: Option<Vec<u32>>,
    now: DateTime<Utc>,
) -> Result<Value, haru_api::Error> {
    let mut candidates: Vec<_> = groups
        .iter()
        .filter_map(|group| {
            if group["removed"] == true
                || group["retired"] == true
                || !group["mergedInto"].is_null()
            {
                return None;
            }
            let kind = match group["kind"].as_str()? {
                "tag" => Kind::Tag,
                "project" => Kind::Destination,
                _ => return None,
            };
            Some(Candidate {
                kind,
                domain: Domain::Tasks,
                id: group["id"].as_str()?.into(),
                name: group["name"].as_str()?.into(),
                tags: None,
                destination: None,
            })
        })
        .collect();
    candidates.extend(
        items
            .iter()
            .filter(|r| r["trashed"] != true)
            .filter_map(|r| {
                Some(Candidate {
                    kind: Kind::Reference,
                    domain: Domain::Tasks,
                    id: haru_api::Domain::Tasks.link(r["id"].as_str()?),
                    name: r["title"].as_str()?.into(),
                    tags: serde_json::from_value(r["tagIDs"].clone()).ok(),
                    destination: r["collectionID"].as_str().map(String::from),
                })
            }),
    );

    let q = Input {
        body: body.into(),
        zone: Some(zone.into()),
        locale: locale.map(str::to_owned),
        surface: Surface::Capture,
        caret: None,
        marked: None,
        candidates: Some(candidates),
        dismissed,
    };
    analyze(Domain::Tasks, &q, now)
}
