//! Inline styles are independent non-expanding Loro marks. Only lower markup
//! that can be projected back byte-for-byte. Ambiguous syntax remains literal.
use haru_model::Result;
use loro::{LoroText, TextDelta, ToJson};
use std::collections::BTreeMap;
pub const KEYS: [&str; haru_model::rich::KINDS.len()] = [
    "haru.section",
    "haru.bold",
    "haru.italic",
    "haru.strike",
    "haru.code",
    "haru.url",
    "haru.highlight",
    "haru.underline",
    "haru.heading",
    "haru.quote",
    "haru.fence",
    "haru.math",
    "haru.footnote",
    "haru.term",
    "haru.definition",
    "haru.image",
    "haru.wiki",
    "haru.title",
    "haru.headingAttrs",
    "haru.rule",
    "haru.tableHeader",
    "haru.tableRow",
    "haru.html",
    "haru.payload",
    "haru.blockId",
    "haru.objectId",
];
const TOKENS: [&str; 7] = ["**", "*", "~~", "`", "[", "==", "++"];
#[derive(Default, PartialEq)]
pub struct Runs([Vec<(usize, usize, String)>; haru_model::rich::KINDS.len()]);
impl Runs {
    fn push(&mut self, k: usize, start: usize, end: usize, value: String) {
        if let Some((_, prev, old)) = self.0[k].last_mut() {
            if *prev == start && *old == value {
                *prev = end;
                return;
            }
        }
        self.0[k].push((start, end, value));
    }
    pub fn read(text: &LoroText) -> Self {
        let mut result = Self::default();
        let mut i = 0;
        for d in text.to_delta() {
            if let TextDelta::Insert { insert, attributes } = d {
                let end = i + insert.chars().count();
                if let Some(attrs) = attributes {
                    for (k, key) in KEYS.iter().enumerate() {
                        if let Some(v) = attrs.get(*key) {
                            if let Some(value) = v.to_json_value().as_str() {
                                result.push(k, i, end, value.to_owned());
                            }
                        }
                    }
                }
                i = end;
            }
        }
        result
    }
    pub fn boundaries(&self) -> BTreeMap<usize, String> {
        let mut edges = BTreeMap::<usize, Vec<(bool, usize, usize, &str)>>::new();
        for (k, runs) in self.0.iter().take(TOKENS.len()).enumerate() {
            for (a, b, v) in runs {
                edges
                    .entry(*a)
                    .or_default()
                    .push((true, usize::MAX - b, k, v));
                edges
                    .entry(*b)
                    .or_default()
                    .push((false, usize::MAX - a, KEYS.len() - 1 - k, v));
            }
        }
        edges
            .into_iter()
            .map(|(i, mut events)| {
                events.sort_unstable();
                let mut s = String::new();
                for (opening, _, key, v) in events {
                    let k = if opening { key } else { KEYS.len() - 1 - key };
                    if k == 4 && !opening {
                        s.push_str(&format!("]({v})"))
                    } else {
                        s.push_str(TOKENS[k])
                    }
                }
                (i, s)
            })
            .collect()
    }
    pub fn append(&mut self, source: &str, offset: usize, plain: &mut String) -> usize {
        if !source.contains(['*', '~', '`', '[', '=', '+']) || source.contains('\\') {
            plain.push_str(source);
            return source.chars().count();
        }
        let mut out = String::new();
        let mut local = Self::default();
        let mut n = 0;
        let mut rest = source;
        let mut links = haru_model::markdown::links(source).peekable();
        let mut stack = Vec::<(usize, usize)>::new();
        while !rest.is_empty() {
            if let Some((k, t)) = TOKENS
                .iter()
                .enumerate()
                .find(|(_, t)| rest.starts_with(**t))
            {
                let after = &rest[t.len()..];
                if k == 4 {
                    let at = source.len() - rest.len();
                    while links.peek().is_some_and(|link| link.range.start < at) {
                        links.next();
                    }
                    if let Some(link) = links.next_if(|link| link.range.start == at) {
                        if let Some(label) =
                            link.inline_prefix(source).and_then(|s| s.strip_prefix('['))
                        {
                            if !label.is_empty()
                                && !label.contains(['[', ']'])
                                && haru_model::writing::link(&link.target)
                            {
                                out.push_str(label);
                                let count = label.chars().count();
                                local.push(k, n, n + count, link.target);
                                n += count;
                                rest = &source[link.range.end..];
                                continue;
                            }
                        }
                    }
                } else if k == 3 {
                    if let Some((code, end)) = after.split_once('`') {
                        if !code.is_empty() {
                            out.push_str(code);
                            let count = code.chars().count();
                            local.push(k, n, n + count, "1".into());
                            n += count;
                            rest = end;
                            continue;
                        }
                    }
                } else if let Some(&(top, start)) = stack.last().filter(|(top, _)| *top == k) {
                    if n > start && !out.ends_with(char::is_whitespace) {
                        stack.pop();
                        local.push(top, start, n, "1".into());
                        rest = after;
                        continue;
                    }
                } else if !after.starts_with(char::is_whitespace)
                    && !stack.iter().any(|(x, _)| *x == k)
                {
                    stack.push((k, n));
                    rest = after;
                    continue;
                }
            }
            let c = rest.chars().next().unwrap();
            out.push(c);
            n += 1;
            rest = &rest[c.len_utf8()..];
        }
        let mut projected = String::new();
        let edges = local.boundaries();
        for (i, c) in out.chars().enumerate() {
            if let Some(s) = edges.get(&i) {
                projected.push_str(s)
            }
            projected.push(c);
        }
        if let Some(s) = edges.get(&n) {
            projected.push_str(s)
        }
        if projected != source {
            plain.push_str(source);
            return source.chars().count();
        }
        for (k, spans) in local.0.into_iter().enumerate() {
            for (a, b, v) in spans {
                self.push(k, a + offset, b + offset, v)
            }
        }
        plain.push_str(&out);
        n
    }
    pub fn write(self, text: &LoroText) -> Result<()> {
        let old = Self::read(text);
        for (k, key) in KEYS.iter().enumerate() {
            let previous = &old.0[k];
            let next = &self.0[k];
            if previous == next {
                continue;
            }
            // Only rewrite changed intervals. Unrelated edits must not win a
            // concurrent removal of the same style elsewhere in the document.
            let mut points = previous
                .iter()
                .chain(next)
                .flat_map(|(a, b, _)| [*a, *b])
                .collect::<Vec<_>>();
            points.sort_unstable();
            points.dedup();
            let mut before = previous.iter().peekable();
            let mut after = next.iter().peekable();
            for pair in points.windows(2) {
                let (a, b) = (pair[0], pair[1]);
                while before.peek().is_some_and(|x| x.1 <= a) {
                    before.next();
                }
                while after.peek().is_some_and(|x| x.1 <= a) {
                    after.next();
                }
                let prior = before.peek().filter(|x| x.0 <= a).map(|x| &x.2);
                let desired = after.peek().filter(|x| x.0 <= a).map(|x| &x.2);
                if prior != desired {
                    if let Some(value) = desired {
                        text.mark(a..b, key, value.as_str())
                            .map_err(haru_model::Error::replica)?;
                    } else {
                        text.unmark(a..b, key).map_err(haru_model::Error::replica)?;
                    }
                }
            }
        }
        Ok(())
    }
}

impl Runs {
    pub fn rich(text: &LoroText) -> Vec<haru_model::rich::Run> {
        let mut offsets = vec![0usize];
        for c in text.to_string().chars() {
            offsets.push(offsets.last().unwrap() + c.len_utf16());
        }
        let mut result = Vec::new();
        for (k, spans) in Self::read(text).0.into_iter().enumerate() {
            for (a, b, value) in spans {
                result.push(haru_model::rich::Run {
                    kind: haru_model::rich::KINDS[k].into(),
                    start: offsets[a],
                    length: offsets[b] - offsets[a],
                    value,
                });
            }
        }
        result.sort_by(|a, b| a.kind.cmp(&b.kind).then(a.start.cmp(&b.start)));
        result
    }
    pub fn rich_edit(text: &LoroText, row: &serde_json::Value) -> Result<()> {
        let body = haru_model::field(row, "body")?;
        let runs = haru_model::rich::replica_runs(row)?;
        let mut positions = vec![0usize];
        for (i, c) in body.chars().enumerate() {
            if c.len_utf16() == 2 {
                positions.push(i)
            }
            positions.push(i + 1)
        }
        let mut desired = Self::default();
        for run in runs {
            let k = haru_model::rich::KINDS
                .iter()
                .position(|s| *s == run.kind)
                .ok_or("Unknown style")?;
            desired.push(
                k,
                positions[run.start],
                positions[run.start + run.length],
                run.value,
            );
        }
        text.update(body, Default::default())
            .map_err(|_| "Document update failed")?;
        desired.write(text)?;
        crate::body::rich_embeds(text, row, &positions)
    }
}
