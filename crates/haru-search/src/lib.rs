//! Deterministic local analysis. SQLite stores the output, never the source of truth.
use icu_normalizer::ComposingNormalizer;
use icu_segmenter::WordSegmenter;
use unicode_normalization::{char::is_combining_mark, UnicodeNormalization};
use unicode_segmentation::UnicodeSegmentation;

/// Unbalanced quotes during typing remain ordinary literal characters.
pub fn phrase(query: &str) -> Option<&str> {
    query
        .strip_prefix('"')?
        .strip_suffix('"')
        .filter(|q| !q.is_empty() && !q.contains('"'))
}

pub fn normalize(s: &str) -> String {
    s.nfc().flat_map(char::to_lowercase).collect()
}

fn fold(s: &str) -> String {
    let normalized = ComposingNormalizer::new_nfkc().normalize(s);
    normalized
        .chars()
        .flat_map(char::to_lowercase)
        .map(|c| match c {
            'ァ'..='ヶ' => char::from_u32(c as u32 - 96).unwrap(),
            'ς' => 'σ',
            _ => c,
        })
        .collect::<String>()
        .replace('ß', "ss")
}

fn initial(c: char) -> Option<char> {
    match c {
        '가'..='힣' => char::from_u32(0x1100 + (c as u32 - 0xac00) / 588),
        'ᄀ'..='ᄒ' => Some(c),
        _ => None,
    }
}

fn cjk(c: char) -> bool {
    matches!(c,'가'..='힣'|'ᄀ'..='ᄒ'|'ぁ'..='ヿ'|'㐀'..='鿿'|'\u{20000}'..='\u{323af}')
}

fn words(s: &str, mut emit: impl FnMut(&str)) {
    let mut prev = 0;
    for end in WordSegmenter::new_dictionary(Default::default()).segment_str(s) {
        let w = &s[prev..end];
        prev = end;
        if w.chars().any(char::is_alphanumeric) {
            emit(w)
        }
    }
}

fn loose(word: &str) -> String {
    if word
        .chars()
        .all(|c| matches!(c,'a'..='z'|'À'..='ɏ'|'Ḁ'..='ỿ') || is_combining_mark(c))
    {
        word.nfd().filter(|&c| !is_combining_mark(c)).collect()
    } else {
        word.to_owned()
    }
}

// ASCII FTS tokenizer preserves non-ASCII bytes. Distinct namespaces keep
// words, CJK characters and Hangul initials from matching one another.
pub fn index(source: &str) -> String {
    let s = fold(source);
    let mut out = String::new();
    words(&s, |word| {
        for part in word
            .split(|c: char| c.is_ascii() && !c.is_ascii_alphanumeric())
            .filter(|s| !s.is_empty())
        {
            out.push_str(" w");
            out.push_str(&loose(part));
        }
    });
    for initials in [false, true] {
        let mut adjacent = false;
        for c in s.chars() {
            let ch = if initials {
                initial(c)
            } else {
                cjk(c).then_some(c)
            };
            if let Some(ch) = ch {
                out.push_str(if initials { " i" } else { " g" });
                out.push(ch);
                adjacent = true;
            } else if adjacent && !c.is_whitespace() {
                out.push_str(" x");
                adjacent = false;
            }
        }
    }
    out
}

pub fn short_cjk(s: &str) -> bool {
    !s.is_empty() && fold(s).chars().all(cjk)
}

pub fn lexical(query: &str) -> Option<String> {
    if query.len() > 512 {
        return None;
    }
    let s = fold(query);
    if !s
        .chars()
        .all(|c| c.is_alphanumeric() || c.is_whitespace() || is_combining_mark(c))
    {
        return None;
    }
    let mut terms = Vec::new();
    for part in s.split_whitespace() {
        if part.chars().all(cjk) {
            let prefix = if part.chars().all(|c| matches!(c, 'ᄀ'..='ᄒ')) {
                "i"
            } else {
                "g"
            };
            let tokens = part
                .chars()
                .map(|c| format!("{prefix}{c}"))
                .collect::<Vec<_>>();
            terms.push(format!("\"{}\"", tokens.join(" ")));
        } else {
            words(part, |w| terms.push(format!("\"w{}\"", loose(w))));
        }
    }
    if terms.is_empty() || terms.len() > 24 {
        return None;
    }
    if let Some(last) = terms
        .last_mut()
        .filter(|x| x.starts_with("\"w") && x.chars().count() >= 6)
    {
        last.push('*')
    }
    Some(terms.join(" AND "))
}

pub fn fuzzy_key(q: &str) -> Option<String> {
    let word = fold(q.strip_suffix('~')?);
    (word.chars().all(char::is_alphabetic) && (4..=40).contains(&word.chars().count()))
        .then(|| format!("w{}", loose(&word)))
}
pub fn near(a: &str, b: &str) -> bool {
    b.len() <= 160 && strsim::osa_distance(a, b) <= 1
}

/// A compatibility match may span multiple original UTF-16 code units.
pub fn ranges(source: &str, query: &str) -> Vec<(usize, usize)> {
    let needle = loose(&fold(query));
    if needle.is_empty() {
        return vec![];
    }
    let initials = needle.chars().all(|c| matches!(c, 'ᄀ'..='ᄒ'));
    let compact = short_cjk(&needle);
    let mut text = String::new();
    let mut spans = Vec::new();
    let mut offset = 0;
    for g in source.graphemes(true) {
        let end = offset + g.encode_utf16().count();
        for c in loose(&fold(g)).chars() {
            if compact && c.is_whitespace() {
                continue;
            }
            spans.push((text.len(), offset, end));
            text.push(if initials { initial(c).unwrap_or(c) } else { c });
        }
        offset = end;
    }
    text.match_indices(&needle)
        .map(|(pos, _)| {
            let start = spans[spans.partition_point(|x| x.0 < pos)].1;
            let end = spans[spans.partition_point(|x| x.0 < pos + needle.len()) - 1].2;
            (start, end - start)
        })
        .collect()
}

#[test]
fn source_offsets() {
    assert_eq!(ranges("🙂서울 대학교", "ㅅㅇㄷ"), [(2, 4)]);
    assert_eq!(ranges("Ａカタカナ", "かた"), [(1, 2)]);
    assert_eq!(ranges("ß", "ss"), [(0, 1)]);
    assert_eq!(ranges("🙂Café", "cafe"), [(2, 4)]);
    assert_eq!(lexical("a OR \"b"), None);
}
