//! Local bookmarks into the durable Loro operation log. They never enter the
//! sync stream. Restoring content uses the ordinary optimistic write path.
use crate::Store;
use haru_model::{field, Result};
use haru_replica::Document;
use rusqlite::{params, Transaction};
use serde_json::{json, Value};

pub(crate) fn remember(tx: &Transaction, id: &str, rev: i64, frontier: &[u8]) -> Result<()> {
    if rev <= 0 {
        return Ok(());
    }
    tx.execute(
        "INSERT INTO history(entity,rev,at,frontier) VALUES(?,?,unixepoch(),?)",
        params![id, rev, frontier],
    )?;
    // Retain recent typing and the last version of each of 48 active hours.
    tx.execute("DELETE FROM history WHERE entity=?1 AND rev<=?2-30 AND rev NOT IN (SELECT rev FROM rich_original WHERE entity=?1) AND rev NOT IN
        (SELECT max(rev) FROM history WHERE entity=?1 GROUP BY at/3600 ORDER BY max(rev) DESC LIMIT 48)",params![id,rev])?;
    Ok(())
}
// A bounded preview keeps large documents restorable even when comparing
// them interactively would be expensive.
fn changes(old: &str, new: &str) -> Option<String> {
    if old.len() + new.len() > 256 * 1024 {
        return None;
    }
    let diff = similar::TextDiff::configure()
        .timeout(std::time::Duration::from_millis(80))
        .diff_lines(old, new);
    Some(diff.unified_diff().context_radius(2).to_string())
}

impl Store {
    pub fn versions(&self, req: &Value) -> Result<Value> {
        let id = field(req, "id")?;
        let current = self.get(id)?;
        if current.get("kind").is_some() {
            return Err("Expected an item".into());
        }
        let mut query = self
            .db
            .prepare("SELECT rev,at FROM history WHERE entity=? ORDER BY rev DESC")?;
        let rows = query
            .query_map([id], |row| {
                Ok(json!({"id":row.get::<_,i64>(0)?,"date":row.get::<_,i64>(1)?-haru_calendar::APPLE_EPOCH}))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(json!({"rows":rows}))
    }
    pub fn version_content(&mut self, req: &Value, restore: bool) -> Result<Value> {
        let id = field(req, "id")?;
        let rev = req["version"].as_i64().ok_or("Choose a version")?;
        let mut current = self.get(id)?;
        if current.get("kind").is_some() || current["revision"] != req["revision"] {
            return Err(haru_model::Error::Conflict("Item changed. Reopen history."));
        }
        let (snapshot,frontier):(Vec<u8>,Vec<u8>)=self.db.query_row("SELECT d.snapshot,h.frontier FROM documents d INNER JOIN history h ON d.id=h.entity WHERE h.entity=? AND h.rev=?",params![id,rev],|row|Ok((row.get(0)?,row.get(1)?)))?;
        let past = Document::restore(Some(&snapshot))?.project_at_with_v3(
            self.domain,
            id,
            rev,
            &frontier,
            self.editor_v3_enabled,
        )?;
        if !restore {
            let compare = |key: &str| {
                changes(
                    past[key].as_str().unwrap_or_default(),
                    current[key].as_str().unwrap_or_default(),
                )
            };
            return Ok(json!({"rows":[{"title":past["title"],"body":past["body"],
                "titleChanges": compare("title"), "bodyChanges": compare("body")}]}));
        }
        if current["trashed"] != false {
            return Err("Restore the item from Trash first".into());
        }
        for key in [
            "body",
            "richVersion",
            "richBlocks",
            "richDocumentV3",
            "embeds",
        ] {
            if let Some(value) = past.get(key) {
                current[key] = value.clone();
            } else {
                current.as_object_mut().unwrap().remove(key);
            }
        }
        // Preserve current files and recover references needed by past inline embeds.
        for (_, file) in haru_model::attachments::embeds(&past) {
            if current["attachments"].get(&file).is_none()
                && past["attachments"].get(&file).is_some()
            {
                current["attachments"][&file] = past["attachments"][&file].clone();
            }
        }
        if self.domain != haru_model::Domain::Journal {
            current["title"] = past["title"].clone();
        }
        current["modified"] = json!(req["now"].as_f64().ok_or("Missing time")?);
        current["revision"] = json!(current["revision"]
            .as_i64()
            .and_then(|r| r.checked_add(1))
            .ok_or("Invalid revision")?);
        self.save(&current)?;
        Ok(json!({}))
    }
}

#[test]
fn compare_versions() {
    assert_eq!(changes("same", "same").unwrap(), "");
    let diff = changes("first\n이전\n", "first\n이후\n").unwrap();
    assert!(diff.contains("-이전\n+이후"));
    assert!(changes("", &"a".repeat(262145)).is_none());
}

#[test]
fn rich_original_survives_pruning() {
    let mut db = Store::open(":memory:", haru_model::Domain::Notes).unwrap();
    let old = "**Hello** 🌱\n=={green}ok==";
    let first = json!([{"id":"one","title":"test","body":old}]);
    db.capture(&json!({"now":1,"data":first.to_string()}))
        .unwrap();
    let mut row = db.get("one").unwrap();
    let original = row["revision"].as_i64().unwrap();
    let input = haru_model::rich::input(old, &[]);
    row["body"] = input["body"].clone();
    haru_model::rich::set_runs(
        &mut row,
        serde_json::from_value(input["richRuns"].clone()).unwrap(),
    );
    for n in 1..=40 {
        row["revision"] = json!(original + n);
        row["modified"] = json!(n + 1);
        row["title"] = json!(format!("Test {n}"));
        db.save(&row).unwrap();
    }
    let current = db.get("one").unwrap();
    assert_eq!(haru_model::attachments::export_markdown(&current), old);
    db.version_content(
        &json!({"id":"one","version":original,"revision":original+40,"now":50}),
        true,
    )
    .unwrap();
    let restored = db.get("one").unwrap();
    assert_eq!(restored["body"], old);
    assert!(restored.get("richVersion").is_none());
}
