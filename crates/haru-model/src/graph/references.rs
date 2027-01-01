use crate::Domain;
use haru_api::graph::Relation;
use pulldown_cmark::{Event, Tag, TagEnd};
use serde_json::Value;

pub struct Reference {
    pub domain: Domain,
    pub id: String,
    pub kind: Relation,
    pub context: Option<String>,
}

// Keep readable link labels in the card and inspector. The destination
// already travels separately, and a raw URL can dominate a short excerpt.
pub(super) fn preview(text: &str, limit: usize) -> String {
    let snippet: String = text.trim().chars().take(limit + 128).collect();
    if !snippet.contains("haru-") {
        return snippet.chars().take(limit).collect();
    }
    let plain = crate::markdown::rewrite(&snippet, |link| {
        if haru_api::links::entity(&link.target).is_none() {
            return Ok(None);
        }
        Ok(link
            .inline_prefix(&snippet)
            .and_then(|s| s.trim_start_matches('!').strip_prefix('['))
            .map(str::to_owned))
    })
    .unwrap_or(snippet);
    let mut visible = String::new();
    let mut cursor = 0;
    for (at, target) in haru_api::links::bare(&plain) {
        if at < cursor {
            continue;
        }
        let Some((domain, _)) = haru_api::links::entity(target) else {
            continue;
        };
        visible.push_str(&plain[cursor..at]);
        visible.push_str(match domain {
            Domain::Tasks => "Task",
            Domain::Notes => "Note",
            Domain::Journal => "Entry",
        });
        cursor = at + target.len();
        if plain[cursor..].starts_with(['#', '?']) {
            cursor += plain[cursor..]
                .find(|c: char| c.is_whitespace() || matches!(c, ')' | ',' | '>' | ']'))
                .unwrap_or(plain.len() - cursor);
        }
    }
    visible.push_str(&plain[cursor..]);
    visible.chars().take(limit).collect()
}

// Both Markdown destinations and pasted Haru deep links use stable IDs.
// Never infer edges from matching titles or index fenced examples.
pub fn references(row: &Value) -> Vec<Reference> {
    let mut result = Vec::new();
    for id in row["board"]
        .as_object()
        .into_iter()
        .flat_map(|board| board.values())
        .filter_map(|card| card["note"].as_str())
    {
        result.push(Reference {
            domain: Domain::Notes,
            id: id.to_owned(),
            kind: Relation::References,
            context: Some("Pinned on whiteboard".to_owned()),
        });
    }
    for link in row["links"].as_array().into_iter().flatten() {
        let target = &link["target"];
        if let (Some(domain), Some(id)) = (
            target["domain"]
                .as_str()
                .and_then(|s| Domain::parse(s).ok()),
            target["id"].as_str(),
        ) {
            result.push(Reference {
                domain,
                id: id.to_owned(),
                kind: if link["relation"] == "derivedFrom" {
                    Relation::DerivedFrom
                } else {
                    Relation::Related
                },
                context: None,
            });
        }
    }
    for prop in row["properties"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|p| p["kind"] == "reference")
    {
        if let Some(id) = prop["value"].as_str() {
            result.push(Reference {
                domain: Domain::Notes,
                id: id.to_owned(),
                kind: Relation::References,
                context: prop["name"].as_str().map(|s| s.chars().take(120).collect()),
            });
        }
    }
    for (_, embed_id) in crate::attachments::embeds(row) {
        if let Some((domain, id)) = crate::attachments::parse_entity_embed(&embed_id) {
            result.push(Reference {
                domain,
                id: id.to_owned(),
                kind: Relation::References,
                context: Some("Embedded inline".to_owned()),
            });
        }
    }
    let body = row["body"].as_str().unwrap_or_default();
    let mut add = |target: &str, at: usize| {
        let Some((domain, id)) = haru_api::links::entity(target) else {
            return;
        };
        let start = body[..at]
            .char_indices()
            .rev()
            .take(56)
            .take_while(|(_, c)| *c != '\n')
            .last()
            .map_or(at, |(i, _)| i);
        let excerpt: String = body[start..]
            .chars()
            .take(268)
            .take_while(|c| *c != '\n')
            .collect();
        result.push(Reference {
            domain,
            id: id.to_owned(),
            kind: Relation::References,
            context: Some(preview(&excerpt, 140)),
        });
    };
    if matches!(row["richVersion"].as_u64(), Some(2 | 3)) {
        let mut base = 0;
        for block in row["richBlocks"].as_array().into_iter().flatten() {
            if !body.is_char_boundary(base) {
                break;
            }
            for cell in crate::rich::table_cells(block) {
                for mark in cell["runs"].as_array().into_iter().flatten() {
                    if matches!(mark["kind"].as_str(), Some("url" | "image" | "wiki")) {
                        add(mark["value"].as_str().unwrap_or_default(), base);
                    }
                }
                for (_, target) in haru_api::links::bare(cell["text"].as_str().unwrap_or_default())
                {
                    add(target, base);
                }
            }
            base += block["text"].as_str().unwrap_or_default().len();
        }
        let runs = crate::rich::runs(row).unwrap_or_default();
        for mark in &runs {
            if matches!(mark.kind.as_str(), "url" | "image" | "wiki") {
                if let Some(at) = haru_text::byte_at_utf16(body, mark.start) {
                    add(&mark.value, at);
                }
            }
        }
        for (at, target) in haru_api::links::bare(body) {
            let pos = body[..at].encode_utf16().count();
            if !runs.iter().any(|r| {
                matches!(
                    r.kind.as_str(),
                    "url" | "image" | "wiki" | "math" | "code" | "fence"
                ) && pos >= r.start
                    && pos < r.start + r.length
            }) {
                add(target, at);
            }
        }
        return result;
    }
    if !body.contains("haru-") {
        return result;
    }
    let mut code = false;
    let mut inside_link = 0;
    for (event, range) in crate::markdown::events(body) {
        match event {
            Event::Start(Tag::CodeBlock(_)) => code = true,
            Event::End(TagEnd::CodeBlock) => code = false,
            Event::Start(Tag::Link { dest_url, .. } | Tag::Image { dest_url, .. }) => {
                inside_link += 1;
                add(&dest_url, range.start);
            }
            Event::End(TagEnd::Link | TagEnd::Image) => inside_link -= 1,
            Event::Text(_) if !code && inside_link == 0 => {
                let text = &body[range.clone()];
                for (at, url) in haru_api::links::bare(text) {
                    add(url, range.start + at);
                }
            }
            _ => {}
        }
    }
    result
}

#[test]
fn examples_are_not_edges() {
    let row = serde_json::json!({"body":"`haru-notes://note/example` [title](haru-notes://note/real#heading) and haru-tasks://task/next.\n~~~\nharu-journal://entry/ignore\n~~~"});
    let ids: Vec<_> = references(&row).into_iter().map(|r| r.id).collect();
    assert_eq!(ids, ["real", "next"]);
}
