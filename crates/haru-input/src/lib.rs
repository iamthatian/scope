//! Pure capture analysis. Candidates are provided by the caller within its privacy boundary.
//! All ranges refer to the original string. Only explicit acceptance mutates a document.
mod duration;
mod time;
use chrono::{DateTime, Utc};
use haru_api::{
    input::{Candidate, Kind, Surface},
    Domain, Input,
};
use serde_json::{json, Value};
use unicode_normalization::UnicodeNormalization;
use Kind::*;

fn key(s: &str) -> String {
    s.nfc().flat_map(char::to_lowercase).collect()
}
fn initials(s: &str) -> String {
    const JAMO: [char; 19] = [
        'ㄱ', 'ㄲ', 'ㄴ', 'ㄷ', 'ㄸ', 'ㄹ', 'ㅁ', 'ㅂ', 'ㅃ', 'ㅅ', 'ㅆ', 'ㅇ', 'ㅈ', 'ㅉ', 'ㅊ',
        'ㅋ', 'ㅌ', 'ㅍ', 'ㅎ',
    ];
    s.chars()
        .filter(|c| !c.is_whitespace())
        .map(|c| {
            if ('가'..='힣').contains(&c) {
                JAMO[(c as usize - 0xac00) / 588]
            } else {
                c
            }
        })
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
        let mut it = s.chars();
        u8::from(q.chars().all(|c| it.any(|v| v == c)))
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
    let mut fence = None;
    let mut inline = false;
    for (i, c) in s.char_indices() {
        if i == 0 || s.as_bytes()[i - 1] == b'\n' {
            inline = false;
            let line = s[i..].split('\n').next().unwrap().trim_start();
            if let Some(marker) = ["```", "~~~"].into_iter().find(|m| line.starts_with(m)) {
                fence = if fence == Some(marker) {
                    None
                } else {
                    Some(marker)
                };
                inline = true;
            }
        }
        if fence.is_some() {
            continue;
        }
        if c == '`' {
            inline = !inline
        }
        if c == '\n' || (c.is_whitespace() && !quote) {
            if let Some(a) = start.take() {
                result.push((a, i))
            }
            quote = false;
        } else if !inline {
            let a = *start.get_or_insert(i);
            if c == '"' && (quote || matches!(&s[a..i], "#" | "~" | "@" | "/blocked:")) {
                quote = !quote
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
        s[..a].encode_utf16().count(),
        s[a..b].encode_utf16().count(),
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
fn complete(d: Domain, q: &Input, active: &str, options: &[&Candidate]) -> Vec<Value> {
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
        // Keep only the best eight, preserving catalog order for equal scores.
        let position = matches.partition_point(|(r, _)| *r >= rank);
        if position < 8 {
            matches.insert(
                position,
                (
                    rank,
                    json!({"kind":kind,"name":name,"id":id,"insert":insert,"domain":domain}),
                ),
            );
            matches.truncate(8);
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
        for (name, insert) in [
            ("heading", "# "),
            ("checklist", "- [ ] "),
            ("bullet", "- "),
            ("quote", "> "),
            ("code", "```\n\n```"),
            ("blocked", "/blocked:"),
            ("tomorrow", "tomorrow "),
            ("priority", "!"),
        ] {
            if (task && matches!(name, "blocked" | "tomorrow" | "priority"))
                || (!task
                    && q.surface == Surface::Body
                    && !matches!(name, "blocked" | "tomorrow" | "priority"))
            {
                offer(name, name, insert.into(), score(name, &query), d)
            }
        }
    } else {
        let mut best: Vec<(u8, &Candidate)> = Vec::with_capacity(9);
        for &c in options.iter().filter(|c| {
            c.kind == kind || (kind == Blocked && c.kind == Reference && c.domain == Domain::Tasks)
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
                if c.name.nfc().flat_map(char::to_lowercase).eq(query.chars()) {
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
            } else if kind == Reference {
                format!("[{}]({})", c.name.replace(['[', ']'], ""), c.id)
            } else {
                token(kind, &c.name)
            };
            offer(&c.id, &c.name, insert, rank, c.domain)
        }
    }
    matches.into_iter().map(|(_, v)| v).collect()
}

pub fn analyze(
    d: Domain,
    q: &Input,
    now: DateTime<Utc>,
) -> Result<Value, Box<dyn std::error::Error>> {
    let s = q.body.as_str();
    let empty = json!({"title":s,"fields":{},"matches":[],"spans":[],"suggestions":[]});
    if q.marked == Some(true) || s.is_empty() {
        return Ok(empty);
    }
    let caret = if let Some(n) = q.caret {
        let mut len = 0;
        let mut i = 0;
        for c in s.chars() {
            if len >= n {
                break;
            }
            len += c.len_utf16() as u32;
            i += c.len_utf8()
        }
        if len != n {
            return Err("Invalid UTF-16 caret".into());
        }
        i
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
        let mut fence = None;
        for line in s[..start].lines() {
            let value = line.trim_start();
            if let Some(marker) = ["```", "~~~"].into_iter().find(|m| value.starts_with(m)) {
                if fence == Some(marker) {
                    fence = None
                } else if fence.is_none() {
                    fence = Some(marker)
                }
            }
        }
        if fence.is_some() {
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
                let pos = s[..a].encode_utf16().count() as u32;
                !ranges.iter().any(|r| r.contains(&pos))
            });
        }
    }
    let mut out = empty;
    if let Some(&(a, b)) = words.iter().find(|&&(a, b)| a < caret && caret <= b) {
        let active = &s[a..caret];
        let (start, length) = span(s, a, b);
        out["start"] = json!(start);
        out["length"] = json!(length);
        out["matches"] = json!(complete(d, q, active, &options));
    }
    if q.surface == Surface::Body {
        return Ok(out);
    }
    let mut edits = vec![];
    let mut fields = json!({});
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
                let id = c.id.rsplit('/').next().unwrap();
                if !dependencies.contains(&id) {
                    dependencies.push(id)
                }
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
                "priority"
            }
            Tag if candidate.is_some() => {
                let id = &candidate.unwrap().id;
                if !tags.contains(&id) {
                    tags.push(id)
                }
                "tagIDs"
            }
            Destination if candidate.is_some() => {
                fields["collectionID"] = json!(candidate.unwrap().id);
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
        time::parse(
            s,
            &words,
            now,
            q.zone.as_deref().unwrap_or("UTC"),
            q.locale.as_deref(),
            search,
            &mut fields,
            &mut edits,
        )?;
    }
    let mut title = String::new();
    let mut cursor = 0;
    let (mut last, mut units) = (0, 0);
    edits.sort_unstable();
    for (a, b, k) in edits {
        units += s[last..a].encode_utf16().count();
        last = a;
        let (start, length) = (units, s[a..b].encode_utf16().count());
        out["spans"]
            .as_array_mut()
            .unwrap()
            .push(json!({"start":start,"length":length,"kind":k,"text":&s[a..b]}));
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
) -> Result<Value, Box<dyn std::error::Error>> {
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
                    id: format!("haru-tasks://task/{}", r["id"].as_str()?),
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
