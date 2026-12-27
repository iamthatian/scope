//! Match whole words and multiword phrases. In scripts without mandatory spaces,
//! retain source boundaries for each recognized component of a compact phrase.
use super::Edit;
use std::{collections::HashMap, sync::LazyLock};
use unicode_normalization::UnicodeNormalization;

#[derive(Debug)]
pub(super) struct Token {
    pub text: String,
    pub start: usize,
    pub end: usize,
}
impl Token {
    pub fn edit(&self, last: &Self, kind: &'static str) -> Edit {
        (self.start, last.end, kind)
    }
}

struct Vocabulary {
    words: HashMap<String, String>,
    compact: HashMap<char, Vec<String>>,
    phrases: HashMap<String, Vec<(Vec<String>, String)>>,
}
impl Vocabulary {
    fn register(&mut self, alias: &str, code: &str) {
        let alias = normalize(&alias.replace('_', " "));
        if alias.contains(' ') {
            let mut pieces = alias.split_whitespace();
            let head = pieces.next().unwrap().to_owned();
            self.phrases
                .entry(head)
                .or_default()
                .push((pieces.map(str::to_owned).collect(), code.to_owned()));
        } else {
            let first = alias.chars().next().unwrap();
            if joined(first) {
                self.compact.entry(first).or_default().push(alias.clone())
            }
            self.words.entry(alias).or_insert_with(|| code.to_owned());
        }
    }
    fn load() -> Self {
        let mut v = Self {
            words: HashMap::new(),
            compact: HashMap::new(),
            phrases: HashMap::new(),
        };
        for line in [
            include_str!("calendar.txt"),
            include_str!("clock.txt"),
            include_str!("repeat.txt"),
            include_str!("numbers.txt"),
            include_str!("eras.txt"),
            include_str!("conversation.txt"),
        ]
        .into_iter()
        .flat_map(str::lines)
        {
            if line.starts_with('#') || line.is_empty() {
                continue;
            }
            let (code, values) = line.split_once(' ').unwrap();
            if matches!(code, "@week" | "@month") {
                let month = code == "@month";
                assert_eq!(
                    values.split_whitespace().count(),
                    if month { 12 } else { 7 }
                );
                for (i, item) in values.split_whitespace().enumerate() {
                    let label = if month {
                        format!("M{}", i + 1)
                    } else {
                        format!("W{i}")
                    };
                    for name in item.split('|') {
                        v.register(name, &label)
                    }
                }
            } else {
                for name in values.split('|') {
                    v.register(name, code)
                }
            }
        }
        for name in haru_calendar::NAMES.keys() {
            v.register(name, &format!("FEST:{name}"));
        }
        for (i, c) in "一二三四五六日".chars().enumerate() {
            for prefix in ["每周", "每週", "每星期", "每个星期"] {
                v.register(&format!("{prefix}{c}"), &format!("EW{i}"));
            }
        }
        for unit in [
            "분",
            "시간",
            "分",
            "分钟",
            "分鐘",
            "時間",
            "小时",
            "小時",
            "นาที",
            "ชั่วโมง",
        ] {
            v.register(unit, unit);
        }
        for list in v.compact.values_mut() {
            list.sort_by_key(|s| std::cmp::Reverse(s.len()))
        }
        for list in v.phrases.values_mut() {
            list.sort_by_key(|(s, _)| std::cmp::Reverse(s.len()))
        }
        v
    }
}
static LEX: LazyLock<Vocabulary> = LazyLock::new(Vocabulary::load);

fn joined(c: char) -> bool {
    matches!(c,'\u{3040}'..='\u{30ff}'|'\u{3400}'..='\u{9fff}'|'가'..='힣'|'\u{0e00}'..='\u{0e7f}')
}
fn normalize(word: &str) -> String {
    word.replace('İ', "i")
        .nfkc()
        .flat_map(char::to_lowercase)
        .map(|c| match c {
            '’' | '‘' => '\'',
            '٠'..='٩' | '۰'..='۹' | '०'..='९' | '๐'..='๙' => {
                char::from_digit(crate::duration::digit(c).unwrap(), 10).unwrap()
            }
            _ => c,
        })
        .collect()
}

fn raw(word: &str, start: usize, end: usize, tokens: &mut Vec<Token>) {
    let normalized = normalize(word);
    let emit = |tokens: &mut Vec<Token>, text: String| tokens.push(Token { text, start, end });
    if LEX.words.contains_key(&normalized)
        || !normalized.chars().any(joined)
        || normalized.starts_with(['#', '~', '@', '!', '/', '[', '\\'])
        || normalized.contains("://")
    {
        emit(tokens, normalized);
        return;
    }
    // A compact string must be fully recognized. Avoid consuming a date inside
    // a name, an identifier, or an inflected noun that only starts like a date.
    let mut rest = normalized.as_str();
    let initial = tokens.len();
    while !rest.is_empty() {
        let c = rest.chars().next().unwrap();
        let part = if c.is_ascii_digit() {
            let n = rest
                .find(|v: char| !v.is_ascii_digit() && v != ':' && v != '/' && v != '-')
                .unwrap_or(rest.len());
            let extra = [
                "時間",
                "小时",
                "小時",
                "시간",
                "分钟",
                "分鐘",
                "分間",
                "분",
                "分",
                "นาที",
                "ชั่วโมง",
            ]
            .into_iter()
            .find(|u| rest[n..].starts_with(u))
            .map_or(0, str::len);
            Some(&rest[..n + extra])
        } else if rest.starts_with('月') && tokens.len() > initial && !rest.starts_with("月曜") {
            Some("月")
        } else {
            LEX.compact
                .get(&c)
                .and_then(|parts| parts.iter().find(|p| rest.starts_with(p.as_str())))
                .map(String::as_str)
        };
        let Some(part) = part else {
            // East Asian titles can immediately follow a clock. Only separate
            // a prefix with a complete time marker, and only at a verified byte
            // boundary in the original spelling.
            let consumed = normalized.len() - rest.len();
            let clock_end = tokens[initial..].iter().any(|t| {
                matches!(t.text.as_str(), "時" | "点" | "點" | "เวลา") || t.text.contains(':')
            });
            if clock_end && normalized == word && start + consumed <= end {
                for token in &mut tokens[initial..] {
                    token.end = start + consumed
                }
                tokens.push(Token {
                    text: rest.into(),
                    start: start + consumed,
                    end,
                });
                return;
            }
            tokens.truncate(initial);
            emit(tokens, normalized);
            return;
        };
        emit(tokens, part.to_owned());
        rest = &rest[part.len()..];
    }
}

pub(super) fn tokens(s: &str, words: &[(usize, usize)]) -> Vec<Token> {
    let mut pieces = vec![];
    for &(a, b) in words {
        let text = &s[a..b];
        let word = text.trim_end_matches([',', '،', '。', '、', ';']);
        raw(if word.is_empty() { text } else { word }, a, b, &mut pieces)
    }
    let mut result = vec![];
    let mut i = 0;
    while i < pieces.len() {
        let token = &pieces[i];
        let mut n = 1;
        let name = &token.text;
        let phrase = LEX.phrases.get(name).and_then(|choices| {
            choices.iter().find(|(rest, _)| {
                rest.len() + i < pieces.len()
                    && rest
                        .iter()
                        .enumerate()
                        .all(|(j, p)| p == &pieces[i + j + 1].text)
            })
        });
        let code = if let Some((rest, code)) = phrase {
            n += rest.len();
            code.clone()
        } else {
            LEX.words.get(name).cloned().unwrap_or_else(|| name.clone())
        };
        let next = pieces.get(i + 1).map(|p| p.text.as_str()).unwrap_or("");
        let code = match (name.as_str(), next) {
            ("en", _)
                if n == 1
                    && !result
                        .last()
                        .is_some_and(|t: &Token| t.text.starts_with('W')) =>
            {
                "IN".into()
            }
            ("ore", _)
                if result
                    .last()
                    .is_some_and(|t: &Token| t.text.parse::<u32>().is_ok()) =>
            {
                name.clone()
            }
            ("uur" | "giờ" | "saat" | "jam", _)
                if result
                    .last()
                    .is_some_and(|p: &Token| p.text.parse::<u32>().is_ok())
                    && (result.iter().rev().nth(1).is_some_and(|p| p.text == "IN")
                        || matches!(next, "nữa" | "sonra" | "lagi")) =>
            {
                name.clone()
            }
            ("al", "mediodía") | ("ao", "meio-dia") => "AT".into(),
            ("due", "ore" | "giorni" | "settimane" | "minuti" | "mesi" | "anni") => "2".into(),
            ("năm", "phút" | "giờ" | "ngày" | "tuần") => "5".into(),
            ("um", "minuto" | "dia" | "mês" | "ano") => "1".into(),
            ("am", _) if i > 0 && pieces[i - 1].text.starts_with(|c: char| c.is_ascii_digit()) => {
                "AM".into()
            }
            ("alle", "zwei" | "drei" | "vier") => "EVERY".into(),
            ("minggu", _)
                if n == 1 && result.last().is_some_and(|p| p.text.parse::<u32>().is_ok()) =>
            {
                "WEEK".into()
            }
            ("a", _) if n == 1 && next.parse::<u32>().is_ok() => name.clone(),
            _ => code,
        };
        if matches!(code.as_str(), "TONIGHT" | "THISAM") {
            for part in [
                "D0",
                if code == "TONIGHT" {
                    "EVENING"
                } else {
                    "MORNING"
                },
            ] {
                result.push(Token {
                    text: part.into(),
                    start: token.start,
                    end: pieces[i + n - 1].end,
                });
            }
        } else if let Some(day) = code.strip_prefix("EW") {
            result.push(Token {
                text: "EVERY".into(),
                start: token.start,
                end: token.end,
            });
            result.push(Token {
                text: format!("W{day}"),
                start: token.start,
                end: token.end,
            });
        } else {
            result.push(Token {
                text: code,
                start: token.start,
                end: pieces[i + n - 1].end,
            });
        }
        i += n
    }
    result
}
