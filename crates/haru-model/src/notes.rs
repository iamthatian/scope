use crate::{field, writing::normalize, Result};
use serde_json::{json, Value};
use std::collections::{BTreeSet, HashSet};

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct BoardEdit {
    #[serde(default)]
    put: std::collections::BTreeMap<String, Value>,
    #[serde(default)]
    positions: std::collections::BTreeMap<String, [f64; 2]>,
    #[serde(default)]
    remove: BTreeSet<String>,
}

/// Each ID has one operation. Moving an ink stroke preserves all its samples
/// and any fields written by a newer client.
pub fn edit_board(
    mut note: Value,
    revision: i64,
    changes: &Value,
    now: f64,
) -> Result<(Value, serde_json::Map<String, Value>)> {
    if note["revision"] != revision || note["trashed"] == true || note.get("kind").is_some() {
        return Err(crate::Error::Conflict("Note changed. Try again."));
    }
    let edit: BoardEdit = serde_json::from_value(changes.clone())?;
    if note["board"].is_null() {
        note["board"] = json!({});
    }
    let board = note["board"].as_object_mut().ok_or("Invalid board")?;
    let mut prior = serde_json::Map::new();
    for (key, card) in edit.put {
        if edit.positions.contains_key(&key) || edit.remove.contains(&key) {
            return Err("Conflicting board operations".into());
        }
        if board.get(&key) != Some(&card) {
            let old = board.insert(key.clone(), card).unwrap_or(Value::Null);
            prior.insert(key, old);
        }
    }
    for (key, [x, y]) in edit.positions {
        if edit.remove.contains(&key) {
            return Err("Conflicting board operations".into());
        }
        let card = board.get_mut(&key).ok_or("Missing board card")?;
        if card["x"].as_f64() != Some(x) || card["y"].as_f64() != Some(y) {
            prior.insert(key, card.clone());
            card["x"] = json!(x);
            card["y"] = json!(y);
        }
    }
    for key in &edit.remove {
        prior.insert(key.clone(), board.remove(key).ok_or("Missing board card")?);
    }
    if !edit.remove.is_empty() {
        for (key, card) in board.iter_mut() {
            if card["target"]
                .as_str()
                .is_some_and(|id| edit.remove.contains(id))
            {
                prior.entry(key.clone()).or_insert_with(|| card.clone());
                card.as_object_mut().ok_or("Invalid card")?.remove("target");
            }
        }
    }
    if prior.is_empty() {
        return Err("Empty board edit".into());
    }
    if board.is_empty() {
        note.as_object_mut().ok_or("Invalid note")?.remove("board");
    }
    note["revision"] = json!(revision.checked_add(1).ok_or("Invalid revision")?);
    note["modified"] = json!(now);
    // The storage commit validates the complete note before writing it.
    Ok((note, prior))
}

pub fn validate(row: &Value) -> Result<()> {
    if let Some(board) = row.get("board").filter(|v| !v.is_null()) {
        for (key, card) in board.as_object().ok_or("Invalid board")? {
            let valid_id = |s: &str| {
                !s.is_empty()
                    && s.len() <= 64
                    && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
            };
            if !card["drawing"].is_null()
                && (card["image"].is_null() || !crate::markdown::valid_key(field(card, "drawing")?))
            {
                return Err("Invalid board drawing".into());
            }
            if !card["image"].is_null()
                && (!crate::markdown::valid_key(field(card, "image")?)
                    || !card["note"].is_null()
                    || !card["ink"].is_null())
            {
                return Err("Invalid board image".into());
            }
            if !card["pressure"].is_null() {
                let pressure = card["pressure"].as_array().ok_or("Invalid pressure")?;
                if !card["ink"]
                    .as_array()
                    .is_some_and(|points| points.len() == pressure.len())
                    || pressure
                        .iter()
                        .any(|v| !v.as_f64().is_some_and(|f| (0.0..=1.0).contains(&f)))
                {
                    return Err("Pressure must match stroke samples".into());
                }
            }
            if !card["ink"].is_null() {
                let points = card["ink"].as_array().ok_or("Invalid stroke")?;
                if !card["note"].is_null()
                    || !(2..=32768).contains(&points.len())
                    || !card["weight"]
                        .as_f64()
                        .is_some_and(|w| (0.5..=32.).contains(&w))
                    || !matches!(
                        card["pigment"].as_str(),
                        Some("ink" | "blue" | "red" | "green")
                    )
                    || points.iter().any(|p| {
                        !p.as_array().is_some_and(|xy| {
                            xy.len() == 2
                                && xy.iter().all(|c| {
                                    c.as_f64().is_some_and(|v| (0.0..=100000.).contains(&v))
                                })
                        })
                    })
                {
                    return Err("Invalid whiteboard stroke".into());
                }
            }
            if (!card["scale"].is_null()
                || !card["rotation"].is_null()
                || !card["groupID"].is_null())
                && ((!card["groupID"].is_null() && !card["groupID"].is_string())
                    || (!card["scale"].is_null() && !card["scale"].is_number())
                    || (!card["rotation"].is_null() && !card["rotation"].is_number())
                    || !crate::canvas::valid_placement(
                        card["groupID"].as_str(),
                        card["scale"].as_f64(),
                        card["rotation"].as_f64(),
                    ))
            {
                return Err("Invalid board transform".into());
            }
            if !valid_id(key)
                || field(card, "text")?.len() > 65536
                || ["x", "y"].iter().any(|k| {
                    !card[*k]
                        .as_f64()
                        .is_some_and(|v| (0.0..=100000.0).contains(&v))
                })
                || ["note", "target"]
                    .iter()
                    .any(|k| !card[*k].is_null() && !card[*k].as_str().is_some_and(valid_id))
                || card["target"] == key.as_str()
            {
                return Err("Invalid whiteboard card".into());
            }
        }
    }
    if !row["manualRank"].is_null() && row["manualRank"].as_u64().is_none() {
        return Err("Invalid note order".into());
    }
    if let Some(list) = row.get("aliases") {
        let mut seen = HashSet::new();
        for v in list.as_array().ok_or("Invalid aliases")? {
            let alias = v.as_str().ok_or("Invalid alias")?.trim();
            if alias.is_empty() || alias.contains(['\n', '\r']) || !seen.insert(normalize(alias)) {
                return Err("Use distinct, nonempty aliases".into());
            }
        }
    }
    if let Some(list) = row.get("properties") {
        let mut names = HashSet::new();
        for prop in list.as_array().ok_or("Invalid properties")? {
            let name = field(prop, "name")?.trim();
            let value = field(prop, "value")?;
            let valid = match field(prop, "kind")? {
                "text" => true,
                "number" => value.parse::<f64>().is_ok_and(f64::is_finite),
                "date" => chrono::NaiveDate::parse_from_str(value, "%Y-%m-%d").is_ok(),
                "reference" => !value.is_empty() && value != field(row, "id")?,
                _ => false,
            };
            if !valid || name.is_empty() || !names.insert(normalize(name)) {
                return Err("Check property names and values".into());
            }
        }
    }
    Ok(())
}
pub fn title_index(row: &Value) -> String {
    let mut title = row["title"].as_str().unwrap_or_default().to_owned();
    for alias in row["aliases"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
    {
        title.push('\n');
        title.push_str(alias);
    }
    normalize(&title)
}
fn references(row: &Value) -> BTreeSet<String> {
    crate::graph::references(row)
        .into_iter()
        .filter(|r| r.domain == crate::Domain::Notes)
        .map(|r| r.id.to_uppercase())
        .collect()
}
pub fn related(row: &Value, rows: &[Value]) -> Result<Value> {
    let id = field(row, "id")?.to_uppercase();
    let body = normalize(field(row, "body")?.trim());
    let title = normalize(field(row, "title")?.trim());
    let targets = references(row);
    let terms = title_index(row)
        .lines()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect::<Vec<_>>();
    let mut mentions = vec![];
    let (mut outgoing, mut incoming, mut duplicates) = (vec![], vec![], vec![]);
    for other in rows
        .iter()
        .filter(|r| r["id"] != row["id"] && r["trashed"] == false && r.get("kind").is_none())
    {
        let key = field(other, "id")?;
        if targets.contains(&key.to_uppercase()) {
            outgoing.push(key)
        }
        if references(other).contains(&id) {
            incoming.push(key)
        } else {
            let source = field(other, "body")?;
            if source
                .lines()
                .zip(crate::markdown::fences(source))
                .filter_map(|(line, code)| (!code).then_some(line))
                .any(|line| {
                    let text = normalize(line);
                    terms.iter().any(|term| {
                        text.match_indices(term).any(|(at, _)| {
                            let word = |c: char| c.is_alphanumeric() || c == '_';
                            !text[..at].chars().next_back().is_some_and(word)
                                && !text[at + term.len()..].chars().next().is_some_and(word)
                        })
                    })
                })
            {
                mentions.push(key)
            }
        }
        if (!body.is_empty() || !title.is_empty())
            && normalize(field(other, "title")?.trim()) == title
            && normalize(field(other, "body")?.trim()) == body
        {
            duplicates.push(key)
        }
    }
    Ok(json!({"outgoing":outgoing,"incoming":incoming,"duplicates":duplicates,"mentions":mentions}))
}
pub fn order(v: &Value) -> Result<Value> {
    let mode = field(v, "mode")?;
    let mut entries = vec![];
    for item in v["rows"].as_array().ok_or("Missing notes")? {
        let id = field(item, "id")?;
        let rank = if mode == "manual" {
            item["manualRank"].as_u64().unwrap_or(u64::MAX)
        } else {
            0
        };
        let title = if mode == "title" {
            normalize(field(item, "title")?)
        } else {
            String::new()
        };
        let date = item["modified"].as_f64().unwrap_or_default();
        entries.push((
            item["pinned"] != true,
            rank,
            title,
            if mode == "oldest" { date } else { -date },
            id,
        ));
    }
    entries.sort_by(|a, b| {
        a.0.cmp(&b.0)
            .then_with(|| a.1.cmp(&b.1))
            .then_with(|| a.2.cmp(&b.2))
            .then_with(|| a.3.total_cmp(&b.3))
            .then_with(|| a.4.cmp(b.4))
    });
    Ok(json!(entries.into_iter().map(|e| e.4).collect::<Vec<_>>()))
}

/// Extraction replaces a selection and creates its destination in one write.
/// Body offsets come from TextKit; a split surrogate is an invalid selection.
pub fn extract(mut row: Value, v: &Value) -> Result<[Value; 2]> {
    if row.get("kind").is_some() || row["trashed"] != false || row["revision"] != v["revision"] {
        return Err(crate::Error::Conflict("This note has changed"));
    }
    let start = v["location"].as_u64().ok_or("Missing offset")? as usize;
    let end = start
        .checked_add(v["length"].as_u64().ok_or("Missing length")? as usize)
        .ok_or("Invalid range")?;
    let body = field(&row, "body")?;
    let a = crate::editor::byte(body, start)?;
    let b = crate::editor::byte(body, end)?;
    let text = &body[a..b];
    if text.trim().is_empty() {
        return Err("Select some text to extract".into());
    }
    let dest = field(v, "destination")?;
    if dest.is_empty() || !dest.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
        return Err("Invalid note ID".into());
    }
    let title: String = text
        .trim()
        .lines()
        .next()
        .unwrap_or_default()
        .chars()
        .take(80)
        .collect();
    let now = v["now"].as_f64().ok_or("Missing timestamp")?;
    let mut note = json!({"id":dest,"title":"","body":text,"folder":row["folder"],"collectionID":row["collectionID"],"links":[],"revision":1,"modified":now,"pinned":false,"trashed":false});
    if row["tagIDs"].is_array() {
        note["tagIDs"] = row["tagIDs"].clone();
    }
    let label = title.replace(['[', ']'], " ");
    if matches!(row["richVersion"].as_u64(), Some(2 | 3)) {
        use crate::rich::Fragment;
        let doc = Fragment::from_row(&row)?;
        let mut selected = Fragment::default();
        selected.extend(&doc, start, end, text);
        for (_, id) in &selected.embeds {
            if let Some(file) = row["attachments"].get(id) {
                note["attachments"][id] = file.clone();
            }
        }
        selected.write_document(&mut note)?;
        let mut rest = Fragment::default();
        rest.extend(&doc, 0, start, &body[..a]);
        rest.push(&label, Some(("url", &crate::Domain::Notes.link(dest))));
        rest.extend(&doc, end, usize::MAX, &body[b..]);
        rest.write_document(&mut row)?;
    } else {
        row["body"] = json!(format!(
            "{}[{label}]({}){}",
            &body[..a],
            crate::Domain::Notes.link(dest),
            &body[b..]
        ));
    }
    row["modified"] = json!(now);
    row["revision"] = json!(row["revision"]
        .as_i64()
        .and_then(|r| r.checked_add(1))
        .ok_or("Invalid revision")?);
    Ok([note, row])
}

#[test]
fn unlinked_mentions() {
    let notes = json!([{"id":"a","title":"Haru","aliases":["하루"],"body":"","trashed":false},
 {"id":"b","title":"","body":"a HARU note","trashed":false},
 {"id":"c","title":"","body":"haruko\n~~~\n하루\n~~~","trashed":false},
 {"id":"d","title":"","body":"하루!","trashed":false},
 {"id":"e","title":"","body":"[Haru](haru-notes://note/a)","trashed":false}]);
    let report = related(&notes[0], notes.as_array().unwrap()).unwrap();
    assert_eq!(report["mentions"], json!(["b", "d"]));
    assert_eq!(report["incoming"], json!(["e"]));
}

#[test]
fn board_rejects_invalid_geometry_and_self_links() {
    let mut row = json!({"board":{"a":{"x":0,"y":1,"text":"","target":"b"}}});
    assert!(validate(&row).is_ok());
    row["board"]["a"]["x"] = json!(-1);
    assert!(validate(&row).is_err());
    row["board"]["a"]["x"] = json!(1);
    row["board"]["a"]["target"] = json!("a");
    assert!(validate(&row).is_err());
}
