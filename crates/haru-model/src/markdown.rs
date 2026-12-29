//! Source ranges are byte offsets. Edits replace only accepted links, never
//! round-trip the document through a renderer.
use pulldown_cmark::{Event, LinkType, Tag};
use std::ops::Range;

pub use haru_text::markdown::{events, fences};

pub struct Link {
    pub range: Range<usize>,
    pub target: String,
    pub image: bool,
    pub wiki: bool,
}

impl Link {
    /// Keep the exact source prefix, including any image marker and label formatting.
    pub fn inline_prefix<'a>(&self, text: &'a str) -> Option<&'a str> {
        inline_prefix(text.get(self.range.clone())?, &self.target)
    }

    pub fn file_key(&self) -> Option<&str> {
        file_key(&self.target)
    }
}

pub fn inline_prefix<'a>(raw: &'a str, target: &str) -> Option<&'a str> {
    raw.strip_suffix(')')?
        .strip_suffix(target)?
        .strip_suffix("](")
}

pub fn file_key(target: &str) -> Option<&str> {
    target
        .strip_prefix("haru-file:")
        .filter(|key| valid_key(key))
}

pub fn valid_key(id: &str) -> bool {
    id.len() == 67 && id.starts_with("u1-") && id[3..].bytes().all(|c| c.is_ascii_hexdigit())
}

pub fn attachment(label: &str, key: &str) -> String {
    let label = label.replace(['[', ']', '\n', '\r', '\\'], "_");
    format!("[{label}](haru-file:{key})")
}

pub fn links(text: &str) -> impl Iterator<Item = Link> + '_ {
    events(text).filter_map(|(event, range)| {
        let (image, kind, target) = match event {
            Event::Start(Tag::Link {
                link_type,
                dest_url,
                ..
            }) => (false, link_type, dest_url),
            Event::Start(Tag::Image {
                link_type,
                dest_url,
                ..
            }) => (true, link_type, dest_url),
            _ => return None,
        };
        let wiki = matches!(kind, LinkType::WikiLink { .. });
        Some(Link {
            range,
            target: target.into_string(),
            image,
            wiki,
        })
    })
}

pub fn rewrite(
    text: &str,
    mut replacement: impl FnMut(&Link) -> crate::Result<Option<String>>,
) -> crate::Result<String> {
    let mut out = String::with_capacity(text.len());
    let mut cursor = 0;
    for link in links(text) {
        if link.range.start < cursor {
            continue;
        }
        if let Some(value) = replacement(&link)? {
            out.push_str(&text[cursor..link.range.start]);
            out.push_str(&value);
            cursor = link.range.end;
        }
    }
    out.push_str(&text[cursor..]);
    Ok(out)
}

#[test]
fn mixed_links() {
    let text = r#"`[[ignored]]` [[Two|Next]] ![[picture.jpg|200]] [a](a(b).png) \[[literal]]"#;
    let values: Vec<_> = links(text).map(|l| (l.target, l.image, l.wiki)).collect();
    assert_eq!(
        values,
        vec![
            ("Two".into(), false, true),
            ("picture.jpg".into(), true, true),
            ("a(b).png".into(), false, false)
        ]
    );
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;
    proptest! {
        #[test]
        fn identity_preserves_source(text in "(?s).{0,256}") {
            let result=super::rewrite(&text,|link| Ok(Some(text[link.range.clone()].to_owned()))).unwrap();
            prop_assert_eq!(result,text);
        }
    }
}

#[test]
fn projected_document() {
    let text = "# 하루\n🌱 [A](haru-notes://note/a)\n~~~\n# hidden\n~~~\n## Next";
    let mut view = Vec::new();
    for heading in crate::writing::headings(text) {
        view.push(format!("h{} {}", heading.level, heading.title));
    }
    for link in links(text) {
        view.push(format!("{} => {}", &text[link.range], link.target));
    }
    insta::assert_snapshot!(view.join("\n"), @r"
    h1 하루
    h2 Next
    [A](haru-notes://note/a) => haru-notes://note/a
    ");
}

#[cfg(test)]
proptest::proptest! {
    #[test]
    fn files_survive_label_escaping(label in "[a-zA-Z한🌱]{1,18}") {
        let key = format!("u1-{}", "a".repeat(64));
        let source = attachment(&format!("[{label}]\n.png"), &key);
        let parsed = links(&source).next().unwrap();
        assert_eq!(parsed.file_key(), Some(key.as_str()));
        assert_eq!(parsed.range, 0..source.len());
    }
}
