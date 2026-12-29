//! One dialect for capture, display, import, export and replica boundaries.
use pulldown_cmark::{CodeBlockKind, Event, Options, Parser, Tag};
use std::ops::Range;

pub fn events(text: &str) -> pulldown_cmark::OffsetIter<'_> {
    Parser::new_ext(
        text,
        Options::ENABLE_WIKILINKS
            | Options::ENABLE_STRIKETHROUGH
            | Options::ENABLE_TASKLISTS
            | Options::ENABLE_TABLES
            | Options::ENABLE_FOOTNOTES
            | Options::ENABLE_MATH
            | Options::ENABLE_DEFINITION_LIST
            | Options::ENABLE_HEADING_ATTRIBUTES
            | Options::ENABLE_SUPERSCRIPT
            | Options::ENABLE_SUBSCRIPT
            | Options::ENABLE_GFM,
    )
    .into_offset_iter()
}

fn regions(text: &str, inline: bool) -> impl Iterator<Item = Range<usize>> + '_ {
    events(text).filter_map(move |(event, range)| match event {
        Event::Start(Tag::CodeBlock(CodeBlockKind::Fenced(_))) => Some(range),
        Event::Code(_) if inline => Some(range),
        _ => None,
    })
}

pub fn code(text: &str) -> impl Iterator<Item = Range<usize>> + '_ {
    regions(text, true)
}

/// One flag per LF-separated paragraph, including a trailing empty paragraph.
/// Indentation is meaningful for Haru list nesting and isn't a fence.
pub fn fences(text: &str) -> impl Iterator<Item = bool> + '_ {
    let mut blocks = regions(text, false).peekable();
    let mut start = 0;
    text.split('\n').map(move |line| {
        while blocks.peek().is_some_and(|r| r.end <= start) {
            blocks.next();
        }
        let fenced = blocks.peek().is_some_and(|r| r.start <= start + line.len());
        start += line.len() + 1;
        fenced
    })
}
