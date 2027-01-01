//! Compatibility decoders and lossless migrations for historical rich-document formats.
//! Historical readers live at persistence boundaries so runtime models stay canonical.
use super::{document, json, Result, Run, Value};

/// The 23 run kinds supported by rich-document V1 (prior to block/object identities).
const V1_KINDS: [&str; 23] = [
    "bold",
    "italic",
    "strike",
    "code",
    "url",
    "highlight",
    "underline",
    "heading",
    "quote",
    "fence",
    "math",
    "footnote",
    "term",
    "definition",
    "image",
    "wiki",
    "title",
    "headingAttrs",
    "rule",
    "tableHeader",
    "tableRow",
    "html",
    "payload",
];

/// Returns true if a stored JSON row uses the V1 rich-document format.
pub fn is_v1(row: &Value) -> bool {
    row.get("richVersion").and_then(Value::as_i64) == Some(1)
        || (row.get("richRuns").is_some()
            && row.get("richVersion").and_then(Value::as_i64) != Some(2))
}

/// Validates and decodes V1 global UTF-16 `richRuns` using exact V1 semantics.
pub fn decode_v1_runs(row: &Value) -> Result<Vec<Run>> {
    if row.get("richVersion").is_none() && row.get("richRuns").is_none() {
        return Ok(vec![]);
    }
    if row["richVersion"] != 1 {
        return Err("Unsupported rich document version".into());
    }
    let mut runs: Vec<Run> = serde_json::from_value(row["richRuns"].clone())?;
    validate_v1_runs(crate::field(row, "body")?, &mut runs)?;
    Ok(runs)
}

fn validate_v1_runs(text: &str, runs: &mut [Run]) -> Result<()> {
    let mut boundaries = vec![true];
    for c in text.chars() {
        if c.len_utf16() == 2 {
            boundaries.push(false);
        }
        boundaries.push(true);
    }
    runs.sort_by(|a, b| a.kind.cmp(&b.kind).then(a.start.cmp(&b.start)));
    let mut last = ("", 0);
    for r in runs.iter() {
        let end = r
            .start
            .checked_add(r.length)
            .ok_or("Invalid document range")?;
        if !V1_KINDS.contains(&r.kind.as_str())
            || r.length == 0
            || end >= boundaries.len()
            || !boundaries[r.start]
            || !boundaries[end]
            || (last.0 == r.kind && r.start < last.1)
            || r.value.contains(['\n', '\r'])
        {
            return Err("Invalid rich document run".into());
        }
        last = (&r.kind, end);
    }
    Ok(())
}

/// Converts a V1 collapsed-table GFM string payload into a validated V2 Table JSON payload.
fn upgrade_v1_table_payload(gfm: &str) -> Option<String> {
    let parsed = super::input(gfm, &[]);
    let mut body = parsed["body"].as_str()?.to_owned();
    let mut runs: Vec<Run> = serde_json::from_value(parsed["richRuns"].clone()).ok()?;
    let mut embeds = Vec::new();
    document::import_objects(&mut body, &mut runs, &mut embeds).ok()?;
    runs.into_iter()
        .find(|r| r.kind == "payload")
        .map(|r| r.value)
}

/// Losslessly upgrades a row's V1 global runs (from either a V1 JSON row or a V1 Loro snapshot)
/// into canonical V2 block-based representation in place, preserving all entity metadata,
/// attachments, embeds, and deterministic block/object identities.
pub fn migrate_v1_runs(row: &mut Value, mut runs: Vec<Run>) -> Result<()> {
    let mut body = crate::field(row, "body")?.to_owned();
    validate_v1_runs(&body, &mut runs)?;

    // In V1, collapsed table payloads stored a JSON-encoded GFM string rather than
    // a V2 structured Table object. Upgrade those payloads before building V2 blocks.
    let table_ranges: Vec<(usize, usize)> = runs
        .iter()
        .filter(|r| r.kind == "tableHeader")
        .map(|r| (r.start, r.start + r.length))
        .collect();
    for run in runs.iter_mut().filter(|r| r.kind == "payload") {
        let is_table = table_ranges
            .iter()
            .any(|&(s, e)| run.start >= s && run.start + run.length <= e);
        if is_table {
            if let Ok(gfm) = serde_json::from_str::<String>(&run.value) {
                if let Some(table_json) = upgrade_v1_table_payload(&gfm) {
                    run.value = table_json;
                }
            }
        }
    }

    let had_embeds = row.get("embeds").is_some();
    let mut embeds = crate::attachments::embeds(row);
    document::import_objects(&mut body, &mut runs, &mut embeds)?;

    row["body"] = json!(body);
    if !embeds.is_empty() || had_embeds {
        row["embeds"] = Value::Array(
            embeds
                .into_iter()
                .map(|(offset, id)| json!({"offset": offset, "id": id}))
                .collect(),
        );
    }
    if let Some(obj) = row.as_object_mut() {
        obj.remove("richRuns");
    }
    document::set_runs(row, runs);
    // Verify the migrated V2 document satisfies all canonical V2 invariants.
    document::runs(row)?;
    Ok(())
}

/// Losslessly migrates a V1 JSON entity row to V2 without modifying identity,
/// revision, timestamps, hierarchy, links, attachments, or workflow state.
pub fn migrate_v1(row: &Value) -> Result<Value> {
    let runs = decode_v1_runs(row)?;
    let mut migrated = row.clone();
    migrate_v1_runs(&mut migrated, runs)?;
    Ok(migrated)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn migrates_v1_unicode_marks_and_embeds_losslessly() {
        let v1 = json!({
            "id": "TASK-1",
            "revision": 7,
            "modified": 12345.0,
            "title": "한글 작업",
            "project": "proj-1",
            "parentID": "parent-1",
            "dependencies": ["dep-1"],
            "links": ["https://example.com"],
            "body": "🌱 Hello 한글\nSecond line \u{fffc}",
            "richVersion": 1,
            "richRuns": [
                {"kind": "bold", "start": 3, "length": 5, "value": "1"},
                {"kind": "highlight", "start": 9, "length": 2, "value": "green"}
            ],
            "embeds": [{"offset": 24, "id": "att-1"}],
            "attachments": {"att-1": {"name": "photo.png", "mime": "image/png", "size": 42}}
        });
        assert!(is_v1(&v1));
        let v2 = migrate_v1(&v1).unwrap();
        assert!(!is_v1(&v2));
        assert_eq!(v2["richVersion"], 2);
        assert!(v2.get("richRuns").is_none());
        assert_eq!(v2["id"], v1["id"]);
        assert_eq!(v2["revision"], v1["revision"]);
        assert_eq!(v2["modified"], v1["modified"]);
        assert_eq!(v2["project"], v1["project"]);
        assert_eq!(v2["parentID"], v1["parentID"]);
        assert_eq!(v2["dependencies"], v1["dependencies"]);
        assert_eq!(v2["links"], v1["links"]);
        assert_eq!(v2["attachments"], v1["attachments"]);
        assert_eq!(v2["embeds"], v1["embeds"]);
        assert_eq!(
            super::super::export(&v2)["body"],
            "🌱 **Hello** =={green}한글==\nSecond line \u{fffc}"
        );
    }

    #[test]
    fn migrates_v1_collapsed_table_mermaid_and_math_payloads() {
        let chart = "flowchart LR\n  A[🌱] --> B[Ship]";
        let formula = r"\frac{x^2}{\sqrt{y}}";
        let gfm = "| Task | Status |\n| :--- | :---: |\n| Build | **Done** |\n| 한글 | OK |";
        let v1 = json!({
            "id": "note-1",
            "body": "\u{fffc}\n\u{fffc}\n\u{fffc}",
            "richVersion": 1,
            "richRuns": [
                {"kind": "fence", "start": 0, "length": 1, "value": "mermaid"},
                {"kind": "payload", "start": 0, "length": 1, "value": serde_json::to_string(chart).unwrap()},
                {"kind": "math", "start": 2, "length": 1, "value": "2"},
                {"kind": "payload", "start": 2, "length": 1, "value": serde_json::to_string(formula).unwrap()},
                {"kind": "tableHeader", "start": 4, "length": 1, "value": "lc"},
                {"kind": "payload", "start": 4, "length": 1, "value": serde_json::to_string(gfm).unwrap()}
            ]
        });
        let v2 = migrate_v1(&v1).unwrap();
        assert_eq!(v2["richVersion"], 2);
        let blocks = v2["richBlocks"].as_array().unwrap();
        assert_eq!(blocks.len(), 3);
        assert_eq!(blocks[0]["kind"], "diagram");
        assert_eq!(blocks[1]["kind"], "equation");
        assert_eq!(blocks[2]["kind"], "table");
        let exported = super::super::export(&v2)["body"]
            .as_str()
            .unwrap()
            .to_owned();
        assert!(exported.contains("```mermaid"));
        assert!(exported.contains(formula));
        assert!(exported.contains("| **Done** |"));
        assert!(exported.contains("| 한글 | OK |"));
    }

    #[test]
    fn migrates_v1_uncollapsed_table_and_remaps_embed_offsets() {
        let md = "| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter \u{fffc}";
        let mut v1 = super::super::input(md, &[md.encode_utf16().count() as u64 - 1]);
        let embed_offset = v1["offsets"][0].as_u64().unwrap();
        v1["id"] = json!("note-2");
        v1["richVersion"] = json!(1);
        v1["embeds"] = json!([{"offset": embed_offset, "id": "file-1"}]);
        v1["attachments"] = json!({"file-1": {"name": "a.png", "mime": "image/png", "size": 1}});
        v1.as_object_mut().unwrap().remove("offsets");

        let v2 = migrate_v1(&v1).unwrap();
        assert_eq!(v2["richVersion"], 2);
        let body = v2["body"].as_str().unwrap();
        let new_offset = v2["embeds"][0]["offset"].as_u64().unwrap() as usize;
        let units: Vec<u16> = body.encode_utf16().collect();
        assert_eq!(units[new_offset], 0xfffc);
        let blocks = v2["richBlocks"].as_array().unwrap();
        assert_eq!(blocks[0]["kind"], "table");
        assert_eq!(blocks.last().unwrap()["objects"][0]["attachment"], "file-1");
    }
}
