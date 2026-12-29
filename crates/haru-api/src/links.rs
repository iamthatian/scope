//! Only canonical entity URLs identify graph nodes. File keys are opaque.
use crate::Domain;
use url::Url;

impl Domain {
    pub fn link_prefix(self) -> &'static str {
        match self {
            Self::Notes => "haru-notes://note/",
            Self::Tasks => "haru-tasks://task/",
            Self::Journal => "haru-journal://entry/",
        }
    }

    pub fn link(self, id: &str) -> String {
        let mut url = Url::parse(self.link_prefix()).expect("static entity URL");
        url.path_segments_mut().unwrap().pop_if_empty().push(id);
        url.into()
    }
}

pub fn entity(target: &str) -> Option<(Domain, &str)> {
    let domain = Domain::ALL
        .into_iter()
        .find(|d| target.starts_with(d.link_prefix()))?;
    let url = Url::parse(target).ok()?;
    let id = target[domain.link_prefix().len()..]
        .split(['?', '#'])
        .next()?;
    if id.is_empty()
        || id.len() > 128
        || !id.bytes().all(id_byte)
        || url.path().strip_prefix('/')? != id
    {
        return None;
    }
    Some((domain, id))
}

pub fn editable(target: &str) -> bool {
    if target.contains(['(', ')', '<', '>', '"'])
        || target.contains(char::is_whitespace)
        || target.contains(char::is_control)
    {
        return false;
    }
    if target.starts_with("haru-") && !target.starts_with("haru-file:") {
        return entity(target).is_some();
    }
    let Ok(url) = Url::parse(target) else {
        return false;
    };
    match url.scheme() {
        "http" | "https" => url.has_host() && target.starts_with(&format!("{}://", url.scheme())),
        "mailto" | "haru-file" => !url.path().is_empty(),
        _ => false,
    }
}

#[test]
fn canonical_links() {
    for d in Domain::ALL {
        assert_eq!(entity(&d.link("item_1-a")), Some((d, "item_1-a")));
    }
    for bad in [
        "https://",
        "haru-notes://note/a/../b",
        "haru-tasks://task/",
        "javascript:alert",
    ] {
        assert!(!editable(bad));
    }
}

pub fn bare(text: &str) -> impl Iterator<Item = (usize, &str)> {
    text.match_indices("haru-").filter_map(|(at, _)| {
        let rest = &text[at..];
        let prefix = Domain::ALL
            .into_iter()
            .map(Domain::link_prefix)
            .find(|p| rest.starts_with(p))?;
        let n = rest[prefix.len()..]
            .bytes()
            .take_while(|c| id_byte(*c))
            .count();
        (n > 0 && n <= 128).then_some((at, &rest[..prefix.len() + n]))
    })
}

fn id_byte(c: u8) -> bool {
    c.is_ascii_alphanumeric() || matches!(c, b'-' | b'_')
}
