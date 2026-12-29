//! Lower source-only punctuation before mapping the editor's UTF-16 offsets.
use pulldown_cmark::{Alignment, Event, LinkType, Tag};
use std::collections::HashSet;

type Marks = Vec<(&'static str, usize, usize, String)>;
type Reference = (usize, usize, String, String, String);
#[derive(Default)]
pub(super) struct Extensions {
    pub references: Vec<Reference>,
    used: HashSet<String>,
    alignment: String,
    html: super::html::Tags,
    pub blocks: Vec<(usize, Marks)>,
}

fn len(s: &str) -> usize {
    s.encode_utf16().count()
}

impl Extensions {
    pub fn finish(self, replace: &mut impl FnMut(usize, usize, &str), marks: &mut Marks) {
        // Resolved links now carry their own destination. Retain unused definitions
        // as named links so the user can still reach the original resource.
        for (a, b, name, dest, title) in self.references {
            if self.used.contains(&name.to_lowercase()) {
                replace(a, b, "");
            } else if !dest.contains(['\n', '\r']) {
                replace(a, b, &name);
                marks.push(("url", a, b, dest));
                if !title.is_empty() {
                    marks.push(("title", a, b, title.replace(['\r', '\n'], " ")));
                }
            }
        }
    }

    pub fn convert(
        &mut self,
        event: &Event<'_>,
        raw: &str,
        a: usize,
        b: usize,
        replace: &mut impl FnMut(usize, usize, &str),
        marks: &mut Marks,
    ) -> bool {
        let line = raw.trim_end_matches(['\r', '\n']);
        let end = b - (raw.len() - line.len());
        match event {
            Event::Start(Tag::Heading {
                level,
                id,
                classes,
                attrs,
            }) => {
                let mut text = line;
                if text.ends_with('}') && (id.is_some() || !classes.is_empty() || !attrs.is_empty())
                {
                    if let Some((title, attributes)) = text.rsplit_once('{') {
                        text = title.trim_end();
                        marks.push((
                            "headingAttrs",
                            a,
                            end,
                            format!("{{{attributes}").replace(['\r', '\n'], " "),
                        ));
                    }
                }
                if let Some((title, underline)) = text.rsplit_once('\n') {
                    let bar = underline.trim();
                    if !bar.is_empty()
                        && (bar.bytes().all(|c| c == 45) || bar.bytes().all(|c| c == 61))
                    {
                        text = title.trim_end();
                    }
                } else {
                    let rest = text.trim_start_matches('#').trim_start();
                    replace(a, a + len(text) - len(rest), "");
                    let title = text.trim_end().trim_end_matches('#');
                    if title.ends_with(char::is_whitespace) {
                        text = title.trim_end();
                    }
                }
                replace(a + len(text), end, "");
                marks.push(("heading", a, end, (*level as u8).to_string()));
            }
            Event::Start(
                Tag::Link {
                    link_type,
                    dest_url,
                    title,
                    id,
                }
                | Tag::Image {
                    link_type,
                    dest_url,
                    title,
                    id,
                },
            ) => {
                let image = matches!(event, Event::Start(Tag::Image { .. }));
                let wiki = matches!(link_type, LinkType::WikiLink { .. });
                let dest = dest_url.replace(['\r', '\n'], " ");
                let kind = if image {
                    "image"
                } else if wiki {
                    "wiki"
                } else {
                    "url"
                };
                let skip = usize::from(image);
                let (left, right) = match link_type {
                    LinkType::Autolink | LinkType::Email => (1, 1),
                    LinkType::WikiLink { has_pothole } => {
                        let left = if *has_pothole {
                            raw.split_once('|')
                                .map(|(s, _)| len(s) + 1)
                                .unwrap_or(skip + 2)
                        } else {
                            skip + 2
                        };
                        (left, 2)
                    }
                    _ => {
                        if !id.is_empty() {
                            self.used.insert(id.to_lowercase());
                        }
                        // The end of the label precedes the destination, which may itself contain brackets.
                        let mut depth = 0usize;
                        let mut escaped = false;
                        let mut close = None;
                        for (i, c) in raw.char_indices().skip(skip) {
                            if escaped {
                                escaped = false;
                                continue;
                            }
                            match c {
                                '\\' => escaped = true,
                                '[' => depth += 1,
                                ']' => {
                                    depth = depth.saturating_sub(1);
                                    if depth == 0 {
                                        close = Some(i);
                                        break;
                                    }
                                }
                                _ => {}
                            }
                        }
                        let Some(i) = close else {
                            return false;
                        };
                        (skip + 1, len(&raw[i..]))
                    }
                };
                if left + right >= b - a {
                    let fallback = if image { "Image" } else { &dest };
                    replace(a, b, fallback);
                } else {
                    replace(a, a + left, "");
                    replace(b - right, b, "");
                }
                let value = if matches!(link_type, LinkType::Email) {
                    format!("mailto:{dest}")
                } else if image && wiki {
                    format!("wiki:{dest}")
                } else {
                    dest
                };
                marks.push((kind, a, b, value));
                if !title.is_empty() {
                    marks.push(("title", a, b, title.replace(['\r', '\n'], " ")));
                }
            }
            Event::Start(Tag::Superscript | Tag::Subscript) => {
                replace(a, a + 1, "");
                replace(b - 1, b, "");
                marks.push((
                    "html",
                    a,
                    b,
                    if matches!(event, Event::Start(Tag::Superscript)) {
                        "sup"
                    } else {
                        "sub"
                    }
                    .into(),
                ));
            }
            Event::InlineMath(_) | Event::DisplayMath(_) => {
                let n = if matches!(event, Event::DisplayMath(_)) {
                    2
                } else {
                    1
                };
                if b - a > 2 * n {
                    replace(a, a + n, "");
                    replace(b - n, b, "");
                    let mode = if raw.starts_with(r"\(") { 1 } else { n };
                    marks.push(("math", a, b, mode.to_string()));
                }
            }
            Event::FootnoteReference(_) | Event::Start(Tag::FootnoteDefinition(_)) => {
                if let Some(close) = raw.find(']') {
                    let last = a + len(&raw[..close]);
                    let definition = matches!(event, Event::Start(_));
                    replace(a, a + 2, "");
                    replace(last, last + if definition { 2 } else { 1 }, "");
                    marks.push((
                        "footnote",
                        a,
                        last,
                        if definition {
                            "definition"
                        } else {
                            "reference"
                        }
                        .into(),
                    ));
                }
            }
            Event::Start(Tag::DefinitionListTitle) => marks.push(("term", a, end, "1".into())),
            Event::Start(Tag::DefinitionListDefinition) => {
                if let Some(rest) = raw.strip_prefix(':') {
                    replace(
                        a,
                        a + 1 + rest.len() - rest.trim_start_matches([' ', '\t']).len(),
                        "",
                    );
                }
                marks.push(("definition", a, end, "1".into()));
            }
            Event::Rule => {
                replace(a, end, "────────────");
                marks.push(("rule", a, end, "1".into()));
            }
            Event::Start(Tag::Table(columns)) => {
                self.alignment = columns
                    .iter()
                    .map(|c| match c {
                        Alignment::None => 'n',
                        Alignment::Left => 'l',
                        Alignment::Center => 'c',
                        Alignment::Right => 'r',
                    })
                    .collect();
                if let Some((head, rest)) = raw.split_once('\n') {
                    let start = a + len(head) + 1;
                    replace(
                        start,
                        start + len(rest.split_inclusive('\n').next().unwrap_or_default()),
                        "",
                    );
                }
            }
            Event::Start(Tag::TableHead | Tag::TableRow) => {
                let header = matches!(event, Event::Start(Tag::TableHead));
                marks.push((
                    if header { "tableHeader" } else { "tableRow" },
                    a,
                    end,
                    self.alignment.clone(),
                ));
                let mut pos = a;
                let mut escaped = false;
                let mut space = a;
                let mut after_pipe = false;
                for c in line.chars() {
                    if c == '|' && !escaped {
                        replace(space, pos, "");
                        let edge = space == a || pos + 1 == end;
                        replace(pos, pos + 1, if edge { "" } else { "\t" });
                        after_pipe = true;
                        space = pos + 1;
                    } else if matches!(c, ' ' | '\t') {
                        if after_pipe {
                            replace(pos, pos + 1, "");
                        }
                    } else {
                        after_pipe = false;
                        space = pos + c.len_utf16();
                    }
                    escaped = c == '\\' && !escaped;
                    pos += c.len_utf16();
                }
            }
            Event::Text(text)
                if raw.starts_with('&')
                    && raw.ends_with(';')
                    && raw != text.as_ref()
                    && !text.contains('\u{fffd}') =>
            {
                replace(a, b, text)
            }
            Event::Start(Tag::HtmlBlock) if !raw.contains('\u{fffc}') => {
                let (text, styles) = super::html::block(raw);
                replace(a, b, &text);
                self.blocks.push((a, styles));
            }
            Event::InlineHtml(_) => self.html.inline(raw, a, b, replace, marks),
            _ => return false,
        }
        true
    }
}
