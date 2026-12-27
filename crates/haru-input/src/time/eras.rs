use super::lexer::Token;
use chrono::NaiveDate;
use haru_calendar::convert;
fn number(s: &str) -> u32 {
    s.parse().unwrap_or(0)
}
fn parts(w: &[&str]) -> Option<(usize, u32, u32, u32)> {
    match w {
        [m, "월", d, "DAY" | "号" | "號", ..] => Some((4, 0, number(m), number(d))),
        ["LEAP", m, "월", d, "DAY" | "号" | "號", ..] => {
            Some((5, 0, number(m).checked_add(128)?, number(d)))
        }
        [d, h, ..]
            if h.starts_with('H')
                && number(&h[1..]) > 0
                && !w.get(2).is_some_and(|y| y.len() == 4 && number(y) > 0) =>
        {
            Some((2, 0, number(&h[1..]), number(d)))
        }
        [y, "YEAR", "LEAP", m, "월", d, "DAY" | "号" | "號", ..] => {
            Some((7, number(y), number(m).checked_add(128)?, number(d)))
        }
        [y, "YEAR", m, "월", d, "DAY" | "号" | "號", ..] => {
            Some((6, number(y), number(m), number(d)))
        }
        [d, h, y, ..] if h.starts_with(['H', 'M']) && number(&h[1..]) > 0 => {
            Some((3, number(y), number(&h[1..]), number(d)))
        }
        [s, ..] => {
            let pieces: Vec<_> = s.split(['-', '/', '.']).collect();
            let [a, b, c] = pieces[..] else { return None };
            if a.len() >= 3 {
                Some((1, number(a), number(b), number(c)))
            } else {
                Some((1, number(c), number(b), number(a)))
            }
        }
        _ => None,
    }
}

pub(super) fn collapse(tokens: Vec<Token>, today: NaiveDate) -> Vec<Token> {
    if !tokens
        .iter()
        .any(|t| t.text.starts_with("CAL") || t.text.starts_with('H') && number(&t.text[1..]) > 0)
    {
        return tokens;
    }
    let words: Vec<_> = tokens.iter().map(|t| t.text.as_str()).collect();
    let mut result = Vec::new();
    let mut i = 0;
    while i < tokens.len() {
        let w = &words[i..];
        let prefix = w[0].strip_prefix("CAL");
        let mut token = Token {
            text: w[0].to_owned(),
            start: tokens[i].start,
            end: tokens[i].end,
        };
        let skip = usize::from(prefix.is_some());
        if let Some((n, y, m, d)) = parts(&w[skip..]) {
            let suffix = w.get(skip + n).and_then(|s| s.strip_prefix("CAL"));
            let implied = w
                .get(1)
                .is_some_and(|s| s.starts_with('H') && number(&s[1..]) > 0)
                && number(w[0]) > 0;
            if let Some(kind) = prefix.or(suffix).or(implied.then_some("hijri")) {
                let len = skip + n + usize::from(suffix.is_some() && prefix.is_none());
                token.end = tokens[i + len - 1].end;
                let date = if y == 0 && matches!(n, 2 | 4 | 5) {
                    haru_calendar::civil(kind, today).and_then(|(year, _, _)| {
                        (year..year + 21)
                            .filter_map(|y| convert(kind, y, m, d))
                            .find(|day| *day >= today)
                    })
                } else {
                    convert(kind, y, m, d)
                };
                token.text = date.map_or_else(
                    || "INVALID".to_string(),
                    |date| format!("CIV:{kind}:{date}"),
                );
                i += len - 1;
            }
        }
        result.push(token);
        i += 1;
    }
    result
}
