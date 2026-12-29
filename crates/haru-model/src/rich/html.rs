//! Convert HTML tokens to inert text and native marks. Never execute or load HTML.
use html5ever::tokenizer::{
    BufferQueue, StartTag, Tag, Token, TokenSink, TokenSinkResult, Tokenizer,
};
use std::cell::RefCell;
type Marks = Vec<(&'static str, usize, usize, String)>;

#[derive(Default)]
struct Sink(RefCell<Vec<Token>>);
impl TokenSink for Sink {
    type Handle = ();
    fn process_token(&self, token: Token, _: u64) -> TokenSinkResult<()> {
        self.0.borrow_mut().push(token);
        TokenSinkResult::Continue
    }
}
fn tokens(raw: &str) -> Vec<Token> {
    let input = BufferQueue::default();
    input.push_back(raw.into());
    let tokenizer = Tokenizer::new(Sink::default(), Default::default());
    let _ = tokenizer.feed(&input);
    tokenizer.end();
    tokenizer.sink.0.into_inner()
}

#[derive(Default)]
pub(super) struct Tags {
    open: Vec<(String, &'static str, usize, String)>,
    hidden: Option<(String, usize)>,
}
fn attr<'a>(tag: &'a Tag, key: &str) -> &'a str {
    tag.attrs
        .iter()
        .find(|a| a.name.local.as_ref() == key)
        .map(|a| a.value.as_ref())
        .unwrap_or("")
}
fn destination(tag: &Tag, key: &str) -> Option<String> {
    let url = attr(tag, key).trim();
    (!url.is_empty()
        && !url.contains(['\r', '\n'])
        && (crate::clipboard::is_safe_url(url)
            || url.starts_with("haru-file:")
            || (!url.contains(':') && !url.starts_with("//"))
            || (key == "src" && url.starts_with("data:image/"))))
    .then(|| url.to_string())
}
impl Tags {
    fn tag(&mut self, tag: &Tag, a: usize, b: usize, marks: &mut Marks) -> String {
        let name = tag.name.as_ref();
        let start = tag.kind == StartTag;
        if !start {
            if let Some(i) = self.open.iter().rposition(|(n, ..)| n == name) {
                let (_, kind, pos, value) = self.open.remove(i);
                if pos < a {
                    marks.push((kind, pos, a, value));
                }
            }
            return String::new();
        }
        if name == "br" {
            return "\n".into();
        }
        if name == "img" {
            let alt = attr(tag, "alt");
            let text = if alt.is_empty() { "Image" } else { alt };
            if let Some(url) = destination(tag, "src") {
                marks.push((
                    "image",
                    a,
                    if a == b {
                        a + text.encode_utf16().count()
                    } else {
                        b
                    },
                    url,
                ));
            }
            return text.into();
        }
        let style = match name {
            "b" | "strong" => ("bold", "1".into()),
            "i" | "em" => ("italic", "1".into()),
            "del" | "s" | "strike" => ("strike", "1".into()),
            "u" | "ins" => ("underline", "1".into()),
            "mark" => ("highlight", "yellow".into()),
            "code" | "kbd" => ("code", "1".into()),
            "pre" => ("fence", "".into()),
            "blockquote" => ("quote", "1".into()),
            "sub" | "sup" => ("html", name.into()),
            "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => ("heading", name[1..].into()),
            "a" => {
                if let Some(url) = destination(tag, "href") {
                    ("url", url)
                } else {
                    return String::new();
                }
            }
            _ => return String::new(),
        };
        if !tag.self_closing
            && self.open.len() < 256
            && !self.open.iter().any(|(_, kind, ..)| *kind == style.0)
        {
            self.open.push((name.into(), style.0, b, style.1));
        }
        String::new()
    }
    pub fn inline(
        &mut self,
        raw: &str,
        a: usize,
        b: usize,
        replace: &mut impl FnMut(usize, usize, &str),
        marks: &mut Marks,
    ) {
        for token in tokens(raw) {
            if let Token::TagToken(tag) = token {
                let name = tag.name.as_ref();
                if hidden(name) {
                    if tag.kind == StartTag {
                        self.hidden = Some((name.into(), a));
                    } else if let Some((_, pos)) = self.hidden.take().filter(|(n, _)| n == name) {
                        replace(pos, b, "");
                    }
                }
                replace(a, b, &self.tag(&tag, a, b, marks));
                return;
            }
        }
        replace(a, b, "");
    }
}
fn hidden(name: &str) -> bool {
    matches!(
        name,
        "head" | "script" | "style" | "object" | "iframe" | "template" | "svg" | "noscript"
    )
}
pub(super) fn block(raw: &str) -> (String, Marks) {
    let mut tags = Tags::default();
    let mut text = String::new();
    let mut pos = 0;
    let mut marks = vec![];
    for token in tokens(raw) {
        let value = match token {
            Token::CharacterTokens(s) if tags.hidden.is_none() => s.to_string(),
            Token::TagToken(tag) => {
                let name = tag.name.as_ref();
                if let Some((n, _)) = &tags.hidden {
                    if tag.kind != StartTag && n == name {
                        tags.hidden = None
                    }
                    continue;
                }
                if hidden(name) && tag.kind == StartTag && !tag.self_closing {
                    tags.hidden = Some((name.into(), pos));
                    continue;
                }
                let boundary = matches!(
                    name,
                    "p" | "div"
                        | "section"
                        | "article"
                        | "li"
                        | "tr"
                        | "pre"
                        | "h1"
                        | "h2"
                        | "h3"
                        | "h4"
                        | "h5"
                        | "h6"
                        | "blockquote"
                );
                if boundary && tag.kind == StartTag && !text.is_empty() && !text.ends_with('\n') {
                    text.push('\n');
                    pos += 1;
                }
                let mut s = tags.tag(&tag, pos, pos, &mut marks);
                if name == "li" && tag.kind == StartTag {
                    s.push_str("• ");
                }
                if matches!(name, "td" | "th")
                    && tag.kind == StartTag
                    && !text.is_empty()
                    && !text.ends_with('\n')
                {
                    s.push('\t');
                }
                s
            }
            _ => continue,
        };
        pos += value.encode_utf16().count();
        text.push_str(&value);
    }
    (text, marks)
}
