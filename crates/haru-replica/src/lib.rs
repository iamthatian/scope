//! One Loro document per entity. The local optimistic revision never travels.
mod body;
mod inline;
use base64::{engine::general_purpose::STANDARD, Engine};
use haru_model::{field, Domain, Result};
use loro::{ExportMode, LoroDoc, ToJson};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

pub fn encode(bytes: &[u8]) -> String {
    STANDARD.encode(bytes)
}
pub fn decode(encoded: &str) -> Result<Vec<u8>> {
    Ok(STANDARD.decode(encoded)?)
}
pub fn key(bytes: &[u8]) -> String {
    format!("u1-{:x}", Sha256::digest(bytes))
}
pub struct Change {
    pub snapshot: Vec<u8>,
    pub payload: Vec<u8>,
}
pub struct Document(LoroDoc);

impl Document {
    pub fn restore(snapshot: Option<&[u8]>) -> Result<Self> {
        let doc = match snapshot {
            Some(bytes) => LoroDoc::from_snapshot(bytes)?,
            None => LoroDoc::new(),
        };
        let mut styles = loro::StyleConfigMap::new();
        for key in body::STYLES.into_iter().chain(inline::KEYS) {
            styles.insert(
                key.into(),
                loro::StyleConfig {
                    expand: loro::ExpandType::None,
                },
            );
        }
        doc.config_text_style(styles);
        Ok(Self(doc))
    }
    pub fn frontier_is_empty(&self) -> bool {
        self.0.oplog_frontiers().is_empty()
    }
    pub fn frontier(&self) -> Vec<u8> {
        self.0.oplog_frontiers().encode()
    }
    pub fn project_at(
        &self,
        domain: Domain,
        id: &str,
        revision: i64,
        bytes: &[u8],
    ) -> Result<Value> {
        let frontier = loro::Frontiers::decode(bytes)?;
        Self(self.0.fork_at(&frontier)?).project(domain, id, revision)
    }
    pub fn snapshot(&self) -> Result<Vec<u8>> {
        Ok(self.0.export(ExportMode::Snapshot)?)
    }
    pub fn import(&self, update: &[u8]) -> Result<bool> {
        let status = self.0.import(update)?;
        Ok(status.pending.is_none())
    }
    pub fn project(&self, domain: Domain, id: &str, revision: i64) -> Result<Value> {
        let map = self.0.get_map("fields").get_deep_value().to_json_value();
        if map["domain"] != domain.name() || map["id"] != id {
            return Err("Loro identity mismatch".into());
        }
        let mut row =
            json!({"id":id,"revision":revision,"body":body::project(&self.0.get_text("body"))?});
        let mut tags = Vec::new();
        let mut dependencies = Vec::new();
        for (k, v) in map.as_object().ok_or("Invalid Loro fields")? {
            if let Some(card) = k.strip_prefix("b:") {
                row["board"][card] = serde_json::from_str(v.as_str().ok_or("Invalid card")?)?;
            }
            if let Some(dep) = k.strip_prefix("d:") {
                dependencies.push(dep);
            }
            if let Some(tag) = k.strip_prefix("t:") {
                tags.push(tag);
            }
            if let Some(name) = k.strip_prefix("v:") {
                if matches!(name, "id" | "revision" | "body") {
                    return Err("Invalid field".into());
                }
                row[name] = serde_json::from_str(v.as_str().ok_or("Invalid field value")?)?;
            }
        }
        if !tags.is_empty() {
            tags.sort_unstable();
            row["tagIDs"] = json!(tags);
        }
        if !dependencies.is_empty() {
            dependencies.sort_unstable();
            row["dependencies"] = json!(dependencies);
        }
        Ok(row)
    }
    pub fn edit(&self, domain: Domain, row: &Value, peer: u64) -> Result<Change> {
        self.0.set_peer_id(peer)?;
        let before = self.0.oplog_vv();
        let fields = self.0.get_map("fields");
        let old = fields.get_deep_value().to_json_value();
        let id = field(row, "id")?;
        if old.get("id").is_none() {
            fields.insert("id", id)?;
            fields.insert("domain", domain.name())?;
        } else if old["id"] != id || old["domain"] != domain.name() {
            return Err("Mismatched document".into());
        }
        // Memberships are separate keys so concurrent additions survive a merge.
        let tags: std::collections::BTreeSet<_> = row["tagIDs"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .map(|id| format!("t:{id}"))
            .chain(
                row["dependencies"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_str)
                    .map(|id| format!("d:{id}")),
            )
            .collect();
        for key in &tags {
            if old.get(key).is_none() {
                fields.insert(key, true)?;
            }
        }
        // A position and its card move atomically. Different cards merge independently.
        if let Some(cards) = row["board"].as_object() {
            for (id, card) in cards {
                let key = format!("b:{id}");
                let encoded = card.to_string();
                if old[&key] != encoded {
                    fields.insert(&key, encoded)?;
                }
            }
        }
        // Only touched fields get new operations. This preserves concurrent edits to other fields.
        for (k, value) in row.as_object().ok_or("Invalid entity")? {
            if matches!(
                k.as_str(),
                "board" | "tagIDs" | "dependencies" | "id" | "revision" | "body"
            ) {
                continue;
            }
            let name = format!("v:{k}");
            let encoded = value.to_string();
            if old[&name] != encoded {
                fields.insert(&name, encoded)?;
            }
        }
        for key in old.as_object().ok_or("Invalid attributes")?.keys() {
            if let Some(id) = key.strip_prefix("b:") {
                if row["board"].get(id).is_none() {
                    fields.delete(key)?;
                }
            }
            if (key.starts_with("t:") || key.starts_with("d:")) && !tags.contains(key) {
                fields.delete(key)?;
            }
            if let Some(name) = key.strip_prefix("v:") {
                if row.get(name).is_none() {
                    fields.delete(key)?;
                }
            }
        }
        body::edit(&self.0.get_text("body"), field(row, "body")?)?;
        self.0.commit();
        let delta = self.0.export(ExportMode::updates(&before))?;
        let payload = serde_json::to_vec(
            &json!({"format":7,"domain":domain.name(),"id":id,"delta":encode(&delta)}),
        )?;
        Ok(Change {
            snapshot: self.snapshot()?,
            payload,
        })
    }
}

pub fn unpack(domain: Domain, record: &str, bytes: &[u8]) -> Result<(String, Vec<u8>)> {
    if key(bytes) != record {
        return Err("Invalid record digest".into());
    }
    let packet: Value = serde_json::from_slice(bytes)?;
    if (packet["format"] != 1
        && packet["format"] != 2
        && packet["format"] != 3
        && packet["format"] != 4
        && packet["format"] != 5
        && packet["format"] != 6
        && packet["format"] != 7)
        || packet["domain"] != domain.name()
    {
        return Err("Unexpected update format or domain".into());
    }
    Ok((
        field(&packet, "id")?.to_owned(),
        decode(field(&packet, "delta")?)?,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    fn save(doc: &Document, domain: Domain, body: &str, peer: u64) -> Change {
        doc.edit(domain, &json!({"body":body,"id":"abc"}), peer)
            .unwrap()
    }
    fn merge(a: &Document, change: &Change, domain: Domain) {
        let (_, delta) = unpack(domain, &key(&change.payload), &change.payload).unwrap();
        assert!(a.import(&delta).unwrap());
        assert!(a.import(&delta).unwrap());
    }
    #[test]
    fn heading_and_body_merge() {
        let domain = Domain::Notes;
        let original = "# First\n> Quote\n~~~\n1. literal\n~~~";
        let base = save(&Document::restore(None).unwrap(), domain, original, 1);
        let a = Document::restore(Some(&base.snapshot)).unwrap();
        let b = Document::restore(Some(&base.snapshot)).unwrap();
        assert_eq!(
            a.0.get_text("body").to_string(),
            "\u{fffc}First\n\u{fffc}Quote\n~~~\n1. literal\n~~~"
        );
        let ca = save(&a, domain, &original.replace("# ", "## "), 2);
        let cb = save(&b, domain, &original.replace("First", "한글"), 3);
        merge(&a, &cb, domain);
        merge(&b, &ca, domain);
        for doc in [a, b] {
            assert_eq!(
                doc.project(domain, "abc", 3).unwrap()["body"],
                "## 한글\n> Quote\n~~~\n1. literal\n~~~"
            );
        }
    }
    #[test]
    fn semantic_roundtrip() {
        for domain in [Domain::Notes, Domain::Tasks, Domain::Journal] {
            let d = Document::restore(None).unwrap();
            let input = "2020. past\n2026. now\n한글🌱\n7. one\n  1. child\n  2. next\n8. two\n- [x] done\n• 끝\n\u{fffc}";
            let change = save(&d, domain, input, 1);
            let raw = d.0.get_text("body").to_string();
            assert!(!raw.contains("7.") && !raw.contains("[x]") && !raw.contains('•'));
            let opened = Document::restore(Some(&change.snapshot)).unwrap();
            assert_eq!(opened.project(domain, "abc", 2).unwrap()["body"], input);
        }
    }
    #[test]
    fn concurrent_siblings_and_checklist() {
        for domain in [Domain::Notes, Domain::Tasks, Domain::Journal] {
            let base = save(
                &Document::restore(None).unwrap(),
                domain,
                "1. abc\n2. last\n- [ ] test",
                1,
            );
            let a = Document::restore(Some(&base.snapshot)).unwrap();
            let b = Document::restore(Some(&base.snapshot)).unwrap();
            let ca = save(&a, domain, "1. abc\n2. 한국어\n3. last\n- [x] test", 2);
            let cb = save(&b, domain, "1. abc\n2. 🌱\n3. last\n- [ ] tested", 3);
            merge(&a, &cb, domain);
            merge(&b, &ca, domain);
            let row = a.project(domain, "abc", 4).unwrap();
            assert_eq!(row, b.project(domain, "abc", 4).unwrap());
            let text = row["body"].as_str().unwrap();
            assert!(
                text == "1. abc\n2. 한국어\n3. 🌱\n4. last\n- [x] tested"
                    || text == "1. abc\n2. 🌱\n3. 한국어\n4. last\n- [x] tested",
                "{text:?}"
            );
        }
    }

    #[test]
    fn concurrent_nesting_and_completion() {
        for domain in [Domain::Notes, Domain::Tasks, Domain::Journal] {
            let base = save(
                &Document::restore(None).unwrap(),
                domain,
                "• parent\n- [ ] child",
                1,
            );
            let a = Document::restore(Some(&base.snapshot)).unwrap();
            let b = Document::restore(Some(&base.snapshot)).unwrap();
            let ca = save(&a, domain, "• parent\n  - [ ] child", 2);
            let cb = save(&b, domain, "• parent\n- [x] child", 3);
            merge(&a, &cb, domain);
            merge(&b, &ca, domain);
            for doc in [a, b] {
                assert_eq!(
                    doc.project(domain, "abc", 4).unwrap()["body"],
                    "• parent\n  - [x] child"
                );
            }
        }
    }

    #[test]
    fn legacy_update_upgrades_on_next_edit() {
        let old = LoroDoc::new();
        let fields = old.get_map("fields");
        fields.insert("domain", "Notes").unwrap();
        fields.insert("id", "abc").unwrap();
        old.get_text("body").insert(0, "1. first\n2. last").unwrap();
        let bytes = old.export(ExportMode::all_updates()).unwrap();
        let payload = serde_json::to_vec(
            &json!({"format":1,"domain":"Notes","id":"abc","delta":encode(&bytes)}),
        )
        .unwrap();
        let (_, delta) = unpack(Domain::Notes, &key(&payload), &payload).unwrap();
        let a = Document::restore(None).unwrap();
        let b = Document::restore(None).unwrap();
        for doc in [&a, &b] {
            assert!(doc.import(&delta).unwrap());
            assert_eq!(
                doc.project(Domain::Notes, "abc", 1).unwrap()["body"],
                "1. first\n2. last"
            );
        }
        let left = Document::restore(Some(&a.snapshot().unwrap())).unwrap();
        let right = Document::restore(Some(&a.snapshot().unwrap())).unwrap();
        let update_a = save(&left, Domain::Notes, "1. first!\n2. last", 7);
        let update_b = save(&right, Domain::Notes, "1. first\n2. last!", 8);
        merge(&left, &update_b, Domain::Notes);
        merge(&right, &update_a, Domain::Notes);
        for d in [left, right] {
            assert_eq!(
                d.project(Domain::Notes, "abc", 3).unwrap()["body"],
                "1. first!\n2. last!"
            );
        }
        let change = save(&a, Domain::Notes, "1. first\n2. next\n3. last", 2);
        merge(&b, &change, Domain::Notes);
        assert_eq!(
            b.project(Domain::Notes, "abc", 2).unwrap()["body"],
            "1. first\n2. next\n3. last"
        );
        assert!(!b.0.get_text("body").to_string().contains("1."));
    }
}

#[test]
fn semantic_inline_merges() {
    for d in [Domain::Tasks, Domain::Journal, Domain::Notes] {
        let base = Document::restore(None)
            .unwrap()
            .edit(d, &json!({"id":"e","body":"## 한글 🌱\n• word"}), 1)
            .unwrap();
        let a = Document::restore(Some(&base.snapshot)).unwrap();
        let b = Document::restore(Some(&base.snapshot)).unwrap();
        let ca = a
            .edit(d, &json!({"id":"e","body":"## **한글** 🌱\n• word"}), 2)
            .unwrap();
        let cb = b
            .edit(d, &json!({"id":"e","body":"## 한글 🌱\n• *word*"}), 3)
            .unwrap();
        assert!(!a.0.get_text("body").to_string().contains('*'));
        for (doc, other) in [(a, cb), (b, ca)] {
            doc.import(&unpack(d, &key(&other.payload), &other.payload).unwrap().1)
                .unwrap();
            assert_eq!(
                doc.project(d, "e", 2).unwrap()["body"],
                "## **한글** 🌱\n• *word*"
            );
        }
    }
}
#[test]
fn inline_round_trip() {
    let doc = Document::restore(None).unwrap();
    for (i, line) in [
        "**한글🌱** and *italics* ~~strike~~ `code`",
        "[site](https://example.org)",
        "## **one *two* three**",
        "• *한글*",
        "~~~\n**literal**\n~~~",
        "***",
        "* **",
        "no marks",
        "**a****b**",
        "1. **a**\n2. *b*",
    ]
    .iter()
    .enumerate()
    {
        let change = doc
            .edit(Domain::Notes, &json!({"id":"e","body":line}), i as u64 + 1)
            .unwrap();
        let restored = Document::restore(Some(&change.snapshot)).unwrap();
        assert_eq!(
            restored.project(Domain::Notes, "e", 1).unwrap()["body"],
            *line
        );
    }
}

#[test]
fn concurrent_file_removal_and_replacement_keeps_line_break() {
    for domain in [Domain::Tasks, Domain::Notes, Domain::Journal] {
        let file = format!("## End\n[사진.jpg](haru-file:u1-{})", "a".repeat(64));
        let seed = Document::restore(None)
            .unwrap()
            .edit(domain, &json!({"id":"e","body":file}), 1)
            .unwrap();
        let a = Document::restore(Some(&seed.snapshot)).unwrap();
        let b = Document::restore(Some(&seed.snapshot)).unwrap();
        assert_eq!(a.project(domain, "e", 1).unwrap()["body"], file);
        let ca = a
            .edit(domain, &json!({"id":"e","body":"Start\n## End"}), 2)
            .unwrap();
        let cb = b
            .edit(domain, &json!({"id":"e","body":"## End\n끝"}), 3)
            .unwrap();
        for (doc, change) in [(a, cb), (b, ca)] {
            doc.import(
                &unpack(domain, &key(&change.payload), &change.payload)
                    .unwrap()
                    .1,
            )
            .unwrap();
            assert_eq!(
                doc.project(domain, "e", 4).unwrap()["body"],
                "Start\n## End\n끝"
            );
        }
    }
}

#[test]
fn repeated_partial_markdown_edits_preserve_source() {
    let fragments = [
        "한글",
        "🌱",
        "[",
        "]",
        "(https://example.org)",
        " ",
        "**",
        "*",
        "~~",
        "`",
        "\\",
        "a",
        "b",
        "\u{301}",
        "\n",
        "~~x~~",
        "[site](https://example.org)",
        "\u{fffc}",
    ];
    let doc = Document::restore(None).unwrap();
    let mut seed = 37u64;
    let mut next = || {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        (seed >> 32) as usize
    };
    let mut tokens = vec![];
    for revision in 1..=250 {
        if !tokens.is_empty() && (tokens.len() > 24 || next() % 3 == 0) {
            tokens.remove(next() % tokens.len());
        } else {
            tokens.insert(
                next() % (tokens.len() + 1),
                fragments[next() % fragments.len()],
            );
        }
        let value = tokens.concat();
        doc.edit(Domain::Notes, &json!({"id":"x","body":value}), 1)
            .unwrap();
        let projected = doc.project(Domain::Notes, "x", revision).unwrap();
        assert_eq!(projected["body"], value, "edit {revision}");
    }
}

#[test]
fn board_merges_independent_moves_and_deletes() -> Result<()> {
    let mut row = json!({"id":"n","body":"body","board":{
        "a":{"x":0,"y":0,"text":"one"}, "b":{"x":9,"y":1,"text":"two"}
    }});
    let a = Document::restore(None)?;
    let start = a.edit(Domain::Notes, &row, 1)?;
    let b = Document::restore(Some(&start.snapshot))?;
    let mut other = row.clone();
    row["board"]["a"]["x"] = json!(42);
    other["board"].as_object_mut().unwrap().remove("b");
    let left = a.edit(Domain::Notes, &row, 1)?;
    let right = b.edit(Domain::Notes, &other, 2)?;
    a.import(&right.snapshot)?;
    b.import(&left.snapshot)?;
    let merged = a.project(Domain::Notes, "n", 3)?;
    assert_eq!(merged, b.project(Domain::Notes, "n", 3)?);
    assert_eq!(merged["board"], json!({"a":{"x":42,"y":0,"text":"one"}}));
    assert_eq!(merged["body"], "body");
    Ok(())
}
