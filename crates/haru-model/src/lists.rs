use serde_json::{json, Value};

/// A list item occupies one anchor in LoroText. Indentation defines its
/// parent (nearest shallower item), never the displayed sibling ordinal.
#[derive(Clone, Debug, PartialEq)]
pub struct Block {
    pub indent: String,
    pub kind: String,
    pub start: Option<u64>,
    pub checked: bool,
    pub spelling: String,
}

impl Block {
    pub fn parse(line: &str) -> Option<(Self, usize)> {
        let rest = line.trim_start_matches([' ', '\t']);
        let indent = &line[..line.len() - rest.len()];
        let (first, tail) = rest.split_once(' ')?;
        let bullet = matches!(first, "-" | "*" | "+" | "•");
        let check = if bullet { tail } else { rest };
        let mut item = Block {
            indent: indent.into(),
            kind: "bullet".into(),
            start: None,
            checked: false,
            spelling: String::new(),
        };
        let length = if let Some(token) = ["[ ] ", "[x] ", "[X] "]
            .into_iter()
            .find(|s| check.starts_with(s))
        {
            item.kind = "check".into();
            item.checked = token != "[ ] ";
            rest.len() - check.len() + token.len()
        } else if bullet {
            first.len() + 1
        } else {
            let digits = first.strip_suffix(['.', ')'])?;
            if (digits.len() > 1 && digits.starts_with('0'))
                || digits.len() > 9
                || !digits.bytes().all(|c| c.is_ascii_digit())
            {
                return None;
            }
            item.kind = "ordered".into();
            item.start = Some(digits.parse().ok()?);
            first.len() + 1
        };
        let raw = &rest[..length];
        if item.kind != "ordered" && raw != item.prefix(None) {
            item.spelling = raw.replace("[x]", "[ ]");
        }
        if item.kind == "ordered" && first.ends_with(')') {
            item.spelling = ")".into();
        }
        Some((item, indent.len() + length))
    }
    pub fn prefix(&self, number: Option<u64>) -> String {
        match self.kind.as_str() {
            "ordered" => format!(
                "{}{} ",
                number.or(self.start).unwrap_or(1),
                if self.spelling == ")" { ")" } else { "." }
            ),
            "check" => {
                let s = if self.spelling.is_empty() {
                    "- [ ] "
                } else {
                    &self.spelling
                };
                if self.checked {
                    s.replace("[ ]", "[x]")
                } else {
                    s.replace("[X]", "[ ]")
                }
            }
            _ if self.spelling.is_empty() => "• ".into(),
            _ => self.spelling.clone(),
        }
    }
    pub fn depth(&self) -> usize {
        self.indent.replace('\t', "  ").len()
    }
}

pub fn marker(line: &str) -> Value {
    let Some((item, n)) = Block::parse(line) else {
        return Value::Null;
    };
    let (display, next) = match item.kind.as_str() {
        "ordered" => {
            let n = item.start.unwrap();
            (format!("{n}. "), format!("{}. ", n + 1))
        }
        "check" => (
            (if item.checked { "- [x] " } else { "- [ ] " }).into(),
            "- [ ] ".into(),
        ),
        _ => ("• ".into(), "• ".into()),
    };
    json!({"indent":item.indent,"raw":&line[item.indent.len()..n],"display":display,"next":next})
}

#[derive(Default)]
pub struct Outline(Vec<(usize, Option<u64>)>);
impl Outline {
    pub fn clear(&mut self) {
        self.0.clear()
    }
    pub fn advance(&mut self, item: &mut Block) -> String {
        self.step(item, false)
    }
    fn step(&mut self, item: &mut Block, renumber: bool) -> String {
        let depth = item.depth();
        while self.0.last().is_some_and(|p| p.0 > depth) {
            self.0.pop();
        }
        let prev = if self.0.last().is_some_and(|p| p.0 == depth) {
            self.0.pop().unwrap().1
        } else {
            None
        };
        let ordinal = if item.kind == "ordered" {
            if let Some(n) = prev {
                if item.start == n.checked_add(1) || (renumber && item.start != Some(1)) {
                    item.start = None;
                }
                Some(item.start.unwrap_or(n.saturating_add(1)))
            } else {
                Some(item.start.unwrap_or(1))
            }
        } else {
            None
        };
        self.0.push((depth, ordinal));
        format!("{}{}", item.indent, item.prefix(ordinal))
    }
}

/// Renumber only surviving continuations. An explicit restart, pasted
/// number, or unrelated pair of year-prefixed paragraphs keeps its value.
pub fn normalize(before: &str, body: &str) -> String {
    let previous: Vec<_> = before.split('\n').collect();
    let lines: Vec<_> = body.split('\n').collect();
    let common = previous
        .iter()
        .rev()
        .zip(lines.iter().rev())
        .take_while(|(a, b)| a == b)
        .count();
    if common == 0 {
        return body.into();
    }
    let mut old = Outline::default();
    let mut continuation = vec![false; common];
    let mut history = crate::markdown::fences(before);
    for (i, line) in previous.iter().enumerate() {
        if history.next().unwrap_or(false) {
            old.clear();
            continue;
        }
        if let Some((mut item, _)) = Block::parse(line) {
            old.advance(&mut item);
            if i >= previous.len() - common {
                continuation[i - (previous.len() - common)] =
                    item.kind == "ordered" && item.start.is_none();
            }
        } else {
            old.clear()
        }
    }
    let mut outline = Outline::default();
    let mut fence = crate::markdown::fences(body);
    let boundary = lines.len() - common;
    lines
        .iter()
        .enumerate()
        .map(|(i, line)| {
            if fence.next().unwrap_or(false) {
                outline.clear();
                return line.to_string();
            }
            if let Some((mut item, n)) = Block::parse(line) {
                let renumber = i >= boundary && continuation[i - boundary];
                let prefix = outline.step(&mut item, renumber);
                if renumber {
                    return prefix + &line[n..];
                }
            } else {
                outline.clear()
            }
            line.to_string()
        })
        .collect::<Vec<String>>()
        .join("\n")
}
/// Move the item and its descendants as a unit. Rejoin an existing
/// numbered sibling sequence, or start a new child run at one.
pub fn shift(body: &str, index: usize, inward: bool) -> Option<String> {
    let mut lines: Vec<String> = body.split('\n').map(str::to_owned).collect();
    let (root, _) = Block::parse(lines.get(index)?)?;
    let depth = root.depth();
    if !inward && depth == 0 {
        return None;
    }
    let target = if inward {
        depth + 2
    } else {
        depth.saturating_sub(2)
    };
    let mut number = root.start.unwrap_or(1);
    for line in lines[..index].iter().rev() {
        let Some((item, _)) = Block::parse(line) else {
            break;
        };
        if item.depth() <= target {
            if item.depth() == target {
                number = item.start.map_or(1, |n| n + 1)
            } else {
                number = 1;
            }
            break;
        }
    }
    for (offset, line) in lines[index..].iter_mut().enumerate() {
        let Some((item, len)) = Block::parse(line) else {
            break;
        };
        if offset > 0 && item.depth() <= depth {
            break;
        }
        let indent = " ".repeat(target + item.depth() - depth);
        let prefix = if offset == 0 && item.kind == "ordered" {
            format!("{number}. ")
        } else {
            line[item.indent.len()..len].into()
        };
        *line = format!("{indent}{prefix}{}", &line[len..]);
    }
    Some(normalize(body, &lines.join("\n")))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn preserve_restarts() {
        assert_eq!(
            normalize("2020. past\n2026. now", "2020. previous\n2026. now"),
            "2020. previous\n2026. now"
        );
        assert_eq!(normalize("1. a\n2. b\n3. c", "1. a\n3. c"), "1. a\n2. c");
    }
    #[test]
    fn shortcuts() {
        for prefix in ["- ", "* ", "+ ", "• "] {
            assert_eq!(marker(prefix)["display"], "• ");
        }
        for prefix in ["[ ] ", "• [ ] ", "- [x] ", "• [X] "] {
            assert_eq!(marker(prefix)["next"], "- [ ] ");
        }
        assert_eq!(marker("  9. 안녕")["next"], "10. ");
        assert_eq!(marker("\t23) ")["display"], "23. ");
        assert_eq!(marker("\t23) ")["indent"], "\t");
        for plain in ["-", "-- ", "a - ", "1.2 ", "+1. ", ". ", "１. ", "1.abc "] {
            assert!(marker(plain).is_null());
        }
    }
}

#[cfg(test)]
proptest::proptest! {
    #[test]
    fn restore_list_depth(word in "[a-z한🌱]{1,32}") {
        let body = format!("- parent\n- {word}\n  - child");
        let nested = shift(&body, 1, true).unwrap();
        assert_eq!(shift(&nested, 1, false).unwrap(), body);
    }
}
