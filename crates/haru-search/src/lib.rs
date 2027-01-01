//! Deterministic local analysis. SQLite stores the output, never the source of truth.
mod analyze;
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

pub use haru_text::normalize;

fn fold(s: &str) -> String {
    let normalized = ComposingNormalizer::new_nfkc().normalize(s);
    icu_casemap::CaseMapper::new()
        .fold_string(&normalized)
        .chars()
        .map(|c| match c {
            'ァ'..='ヶ' => char::from_u32(c as u32 - 96).unwrap(),
            _ => c,
        })
        .collect::<String>()
}

fn initial(c: char) -> Option<char> {
    if ('ᄀ'..='ᄒ').contains(&c) {
        return Some(c);
    }
    char::from_u32(0x1100 + haru_text::hangul_initial_index(c)? as u32)
}

fn cjk(c: char) -> bool {
    haru_text::han(c) || haru_text::kana(c) || haru_text::hangul(c)
}

#[test]
fn full_fold() {
    assert_eq!(fold("ᾲ"), fold("ὰι"));
    assert_eq!(fold("Σς"), "σσ");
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
    analyze::aliases(source, |term, _, _| {
        out.push(' ');
        out.push_str(&term)
    });
    let s = if s.chars().any(analyze::han) {
        analyze::simplified(&s)
    } else {
        s
    };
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

pub fn warm() {
    analyze::warm();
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
    let count = query.split_whitespace().count();
    if count > 24 {
        return None;
    }
    for (i, raw) in query.split_whitespace().enumerate() {
        let part = fold(raw);
        let mut choices = Vec::new();
        if part.chars().all(cjk) {
            let prefix = if part.chars().all(|c| matches!(c, 'ᄀ'..='ᄒ')) {
                "i"
            } else {
                "g"
            };
            let converted = if part.chars().any(analyze::han) {
                analyze::simplified(&part)
            } else {
                part.clone()
            };
            let tokens = converted
                .chars()
                .map(|c| format!("{prefix}{c}"))
                .collect::<Vec<_>>();
            choices.push(format!(r#""{}""#, tokens.join(" ")));
        } else {
            let mut parts = Vec::new();
            words(&part, |w| parts.push(format!(r#""w{}""#, loose(w))));
            if parts.is_empty() {
                return None;
            }
            if i + 1 == count && part.chars().count() >= 3 {
                parts.last_mut()?.push('*')
            }
            choices.push(parts.join(" AND "));
        }
        let mut morph = Vec::new();
        analyze::aliases(raw, |term, _, _| {
            let quoted = format!(r#""{term}""#);
            if term.starts_with('s') {
                choices.push(quoted)
            } else {
                morph.push(quoted)
            }
        });
        if !morph.is_empty() && morph.len() <= 16 {
            // A single compound cannot bridge a title/body boundary. Separate
            // query words still match across columns through the outer AND.
            choices.push(morph.join(" + "))
        }
        terms.push(format!("({})", choices.join(" OR ")));
    }
    if terms.is_empty() {
        return None;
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
    let mut needle = loose(&fold(query));
    let convert = needle.chars().any(analyze::han);
    if convert {
        needle = analyze::simplified(&needle);
    }
    if needle.is_empty() {
        return vec![];
    }
    let initials = needle.chars().all(|c| matches!(c, 'ᄀ'..='ᄒ'));
    let compact = short_cjk(&needle);
    let mut text = String::new();
    let mut spans = Vec::new();
    let mut offset = 0;
    for g in source.graphemes(true) {
        let end = offset + haru_text::utf16_len(g);
        for c in loose(&fold(g)).chars() {
            if compact && c.is_whitespace() {
                continue;
            }
            spans.push((text.len(), offset, end));
            text.push(if initials { initial(c).unwrap_or(c) } else { c });
        }
        offset = end;
    }
    if convert {
        let converted = analyze::simplified(&text);
        if converted.chars().count() == spans.len() {
            for ((byte, _), span) in converted.char_indices().zip(&mut spans) {
                span.0 = byte
            }
            text = converted;
        }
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

#[test]
fn snippet_rebases_native_offsets() {
    let source = format!("{}서울 대학교{}", "🙂".repeat(60), "x".repeat(200));
    let (text, start, length) = snippet(&source, "ㅅㅇㄷ").unwrap();
    assert_eq!(ranges(&text, "ㅅㅇㄷ"), [(start, length)]);
    assert!(text.len() < source.len());
}

/// Return the original excerpt and a UTF-16 range relative to that excerpt.
pub fn snippet(source: &str, query: &str) -> Option<(String, usize, usize)> {
    if source.is_empty() || query.is_empty() {
        return None;
    }
    let q = phrase(query).unwrap_or(query);
    let mut span = source.find(q).map(|a| (a, a + q.len()));
    if span.is_none() {
        let mut terms = std::collections::HashSet::new();
        let fuzzy = fuzzy_key(query);
        if phrase(query).is_none() {
            analyze::aliases(q, |t, _, _| {
                terms.insert(t);
            });
        }
        let mut offset = 0;
        while offset < source.len() {
            let mut end = (offset + 4096).min(source.len());
            while !source.is_char_boundary(end) {
                end -= 1
            }
            let chunk = &source[offset..end];
            let mut needles = vec![q];
            if phrase(query).is_none() {
                needles.extend(q.split_whitespace().take(24))
            }
            for needle in needles {
                if let Some((pos, len)) = ranges(chunk, needle).first().copied() {
                    let byte = |n| {
                        let mut units = 0;
                        for (i, c) in chunk.char_indices() {
                            if units == n {
                                return i;
                            }
                            units += c.len_utf16()
                        }
                        chunk.len()
                    };
                    span = Some((offset + byte(pos), offset + byte(pos + len)));
                    break;
                }
            }
            if span.is_none() && (!terms.is_empty() || fuzzy.is_some()) {
                analyze::aliases(chunk, |t, a, b| {
                    if span.is_none() && terms.contains(&t) {
                        span = Some((offset + a, offset + b))
                    }
                });
                if let Some(key) = &fuzzy {
                    for (a, word) in chunk.unicode_word_indices() {
                        if near(key, &format!("w{}", loose(&fold(word)))) {
                            span = Some((offset + a, offset + a + word.len()));
                            break;
                        }
                    }
                }
            }
            if span.is_some() || end == source.len() {
                break;
            }
            offset = end - 512;
            while !source.is_char_boundary(offset) {
                offset += 1
            }
        }
    }
    let (a, b) = span?;
    let start = source[..a]
        .grapheme_indices(true)
        .rev()
        .nth(39)
        .map_or(0, |x| x.0);
    let end = source[b..]
        .grapheme_indices(true)
        .nth(80)
        .map_or(source.len(), |x| b + x.0);
    let mut text = if start == 0 {
        String::new()
    } else {
        "…".to_owned()
    };
    text.push_str(&source[start..a]);
    let pos = haru_text::utf16_len(&text);
    let marked = source[a..b]
        .grapheme_indices(true)
        .nth(96)
        .map_or(b, |x| a + x.0);
    let len = haru_text::utf16_len(&source[a..marked]);
    let end = if marked < b { marked } else { end };
    text.push_str(&source[a..end]);
    if end < source.len() {
        text.push('…')
    }
    Some((text, pos, len))
}

#[test]
fn inflected_snippets() {
    for (s, q, expected) in [
        ("🙂 어제 걸었다", "걷다", "걸"),
        ("昨日食べました", "食べる", "食べ"),
        ("she was running", "runs", "running"),
        ("會議與臺灣電腦", "台湾电脑", "臺灣電腦"),
    ] {
        let (text, pos, len) = snippet(s, q).unwrap_or_else(|| panic!("missing {q}"));
        let units = text.encode_utf16().collect::<Vec<_>>();
        assert_eq!(
            String::from_utf16(&units[pos..pos + len]).unwrap(),
            expected
        );
    }
}
