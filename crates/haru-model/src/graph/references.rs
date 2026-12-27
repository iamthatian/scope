use crate::{writing::Fence, Domain};
use haru_api::graph::Relation;
use serde_json::Value;

pub struct Reference {
    pub domain: Domain,
    pub id: String,
    pub kind: Relation,
    pub context: Option<String>,
}

// Both Markdown destinations and pasted Haru deep links use stable IDs.
// Never infer edges from matching titles or index fenced examples.
pub fn references(row: &Value) -> Vec<Reference> {
    let mut result = Vec::new();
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
    let mut fence = Fence::default();
    let body = row["body"].as_str().unwrap_or_default();
    if !body.contains("haru-") {
        return result;
    }
    for line in body.lines().filter(|l| !fence.code(l)) {
        for (prefix, domain) in [
            ("haru-notes://note/", Domain::Notes),
            ("haru-tasks://task/", Domain::Tasks),
            ("haru-journal://entry/", Domain::Journal),
        ] {
            for (at, _) in line.match_indices(prefix) {
                let id: String = line[at + prefix.len()..]
                    .chars()
                    .take_while(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
                    .take(128)
                    .collect();
                if id.is_empty() {
                    continue;
                }
                let start = line[..at]
                    .char_indices()
                    .rev()
                    .nth(55)
                    .map_or(0, |(i, _)| i);
                let context = line[start..].trim().chars().take(140).collect();
                result.push(Reference {
                    domain,
                    id,
                    kind: Relation::References,
                    context: Some(context),
                });
            }
        }
    }
    result
}
