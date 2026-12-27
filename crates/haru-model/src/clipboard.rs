//! Convert clipboard fragments without a browser, external entities or network I/O.
use crate::{writing::link, Result};
use html5ever::tokenizer::{BufferQueue, StartTag, Token, TokenSink, TokenSinkResult, Tokenizer};
use std::cell::RefCell;

#[derive(Default)]
struct Fragment {
    text: String,
    lists: Vec<Option<u32>>,
    anchors: Vec<(usize, Option<String>)>,
    hidden: Vec<String>,
    invalid: bool,
}
impl Fragment {
    fn newline(&mut self) {
        if !self.text.is_empty() && !self.text.ends_with('\n') {
            self.text.push('\n');
        }
    }
    fn consume(&mut self, token: Token) {
        if self.invalid {
            return;
        }
        let tag = match token {
            Token::CharacterTokens(s) if self.hidden.is_empty() => {
                if !(self.text.ends_with('\n') && s.trim().is_empty()) {
                    self.text.push_str(&s);
                }
                return;
            }
            Token::TagToken(tag) => tag,
            _ => return,
        };
        let name = tag.name.as_ref();
        let open = tag.kind == StartTag;
        if matches!(
            name,
            "head" | "script" | "style" | "object" | "iframe" | "template" | "svg"
        ) {
            if open && !tag.self_closing {
                self.hidden.push(name.into());
            } else if !open && self.hidden.last().is_some_and(|n| n == name) {
                self.hidden.pop();
            }
            self.invalid = self.hidden.len() > 64;
            return;
        }
        if !self.hidden.is_empty() {
            return;
        }
        let attr = |key: &str| {
            tag.attrs
                .iter()
                .find(|a| a.name.local.as_ref() == key)
                .map(|a| a.value.as_ref())
        };
        match name {
            "a" if open => self.anchors.push((
                self.text.len(),
                attr("href").filter(|s| link(s)).map(str::to_owned),
            )),
            "a" => {
                if let Some((start, Some(url))) = self.anchors.pop() {
                    if self.text.len() > start && !self.text[start..].contains([']', '\n']) {
                        self.text.insert(start, '[');
                        self.text.push_str("](");
                        self.text.push_str(&url);
                        self.text.push(')');
                    }
                }
            }
            "ul" | "ol" => {
                self.newline();
                if open {
                    self.lists.push(
                        (name == "ol")
                            .then(|| attr("start").and_then(|s| s.parse().ok()).unwrap_or(1)),
                    );
                } else {
                    self.lists.pop();
                }
            }
            "li" => {
                self.newline();
                if open {
                    self.text
                        .push_str(&"  ".repeat(self.lists.len().saturating_sub(1)));
                    if let Some(Some(n)) = self.lists.last_mut() {
                        self.text.push_str(&format!("{n}. "));
                        *n = n.saturating_add(1);
                    } else {
                        self.text.push_str("• ");
                    }
                }
            }
            "div" | "p" | "section" | "blockquote" => self.newline(),
            "br" => self.text.push('\n'),
            "strong" | "b" => self.text.push_str("**"),
            "i" | "em" => self.text.push('*'),
            "s" | "del" | "strike" => self.text.push_str("~~"),
            "code" => self.text.push('`'),
            "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                self.newline();
                if open {
                    self.text
                        .push_str(&"#".repeat((name.as_bytes()[1] - b'0') as usize));
                    self.text.push(' ');
                }
            }
            _ => (),
        }
        self.invalid =
            self.lists.len() > 32 || self.anchors.len() > 32 || self.text.len() > 4 * 1024 * 1024;
    }
}
#[derive(Default)]
struct Sink(RefCell<Fragment>);
impl TokenSink for Sink {
    type Handle = ();
    fn process_token(&self, token: Token, _: u64) -> TokenSinkResult<()> {
        self.0.borrow_mut().consume(token);
        TokenSinkResult::Continue
    }
}
pub fn markdown(html: &str) -> Result<String> {
    if html.len() > 2 * 1024 * 1024 {
        return Err("Clipboard HTML too large".into());
    }
    let input = BufferQueue::default();
    input.push_back(html.into());
    let tokenizer = Tokenizer::new(Sink::default(), Default::default());
    let _ = tokenizer.feed(&input);
    tokenizer.end();
    let result = tokenizer.sink.0.into_inner();
    if result.invalid {
        return Err("Clipboard HTML too complex".into());
    }
    Ok(result.text.trim_matches('\n').to_owned())
}
#[test]
fn clipboard_preserves_structure_and_rejects_unsafe_targets() {
    let html = r#"<head>ignore</head><h2>한글 &amp; 🌱</h2><ol start="4"><li><strong>one</strong><ul><li>nested</li></ul></li><li><a href="https://example.org">둘</a></li></ol><script>ignore</script><a href="javascript:x">text</a>"#;
    assert_eq!(
        markdown(html).unwrap(),
        "## 한글 & 🌱\n4. **one**\n  • nested\n5. [둘](https://example.org)\ntext"
    );
    assert!(markdown(&"<ol>".repeat(33)).is_err());
}
