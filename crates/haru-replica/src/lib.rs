//! One Loro document per entity. The local optimistic revision never travels.
mod body;
pub mod editor_session;
pub mod editor_tree;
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
    STANDARD.decode(encoded).map_err(haru_model::Error::replica)
}
pub fn key(bytes: &[u8]) -> String {
    format!("u1-{:x}", Sha256::digest(bytes))
}

fn v3_bootstrap_peer(domain: Domain, id: &str) -> u64 {
    let digest = Sha256::digest(format!("haru-v3-bootstrap:{}:{id}", domain.name()));
    let mut bytes = [0u8; 8];
    bytes.copy_from_slice(&digest[..8]);
    u64::from_be_bytes(bytes) | (1 << 63)
}
pub struct Change {
    pub snapshot: Vec<u8>,
    pub payload: Vec<u8>,
}
pub struct Document(LoroDoc);

/// Packet format 12 carries a V3 semantic tree update inside the standard
/// domain/entity/delta envelope. Formats 1–11 remain readable for history and
/// migration.
const PACKET_FORMAT_V3: i64 = 12;

impl Document {
    pub fn restore(snapshot: Option<&[u8]>) -> Result<Self> {
        let doc = match snapshot {
            Some(bytes) => LoroDoc::from_snapshot(bytes).map_err(haru_model::Error::replica)?,
            None => LoroDoc::new(),
        };
        editor_tree::configure_styles(&doc);
        Ok(Self(doc))
    }
    pub fn rich_version(&self) -> Option<i64> {
        self.0
            .get_map("fields")
            .get("v:richVersion")
            .map(|v| v.get_deep_value().to_json_value())
            .as_ref()
            .and_then(Value::as_str)
            .and_then(|s| s.parse::<i64>().ok())
    }
    pub fn is_rich(&self) -> bool {
        matches!(self.rich_version(), Some(1 | 2))
    }
    pub fn is_v3(&self) -> bool {
        matches!(
            self.0
                .get_map("fields")
                .get("v:richVersion")
                .map(|v| v.get_deep_value().to_json_value())
                .as_ref()
                .and_then(Value::as_str),
            Some("3")
        )
    }
    /// Persists a validated V3 semantic document into this entity's Loro replica
    /// and sets the `v:richVersion = "3"` gate so V2-only clients cannot silently
    /// overwrite or misinterpret it (V3 Section 47).
    pub fn write_v3(
        &self,
        domain: Domain,
        id: &str,
        v3: &haru_model::editor_v3::DocumentV3,
        peer: u64,
    ) -> Result<Change> {
        haru_model::editor_v3::validate(v3)?;
        self.0
            .set_peer_id(peer)
            .map_err(haru_model::Error::replica)?;
        let already_v3 = self.is_v3();
        let bootstrap = if already_v3 {
            None
        } else {
            self.legacy_v3_bootstrap(domain, id)?
        };
        let before = self.0.oplog_vv();
        let fields = self.0.get_map("fields");
        let old = fields.get_deep_value().to_json_value();
        if old.get("id").is_none() {
            fields
                .insert("id", id)
                .map_err(haru_model::Error::replica)?;
            fields
                .insert("domain", domain.name())
                .map_err(haru_model::Error::replica)?;
        } else if old["id"] != id || old["domain"] != domain.name() {
            return Err("Mismatched document".into());
        }
        fields
            .insert("v:richVersion", "3")
            .map_err(haru_model::Error::replica)?;
        if let Some(bootstrap) = bootstrap {
            let snapshot = bootstrap
                .export(ExportMode::Snapshot)
                .map_err(haru_model::Error::replica)?;
            self.0
                .import(&snapshot)
                .map_err(haru_model::Error::replica)?;
        }
        editor_tree::EditorTreeReplica::from_loro_doc(self.0.clone()).load_v3(v3)?;
        self.finish_change(domain, id, &before, false, true)
    }
    /// Projects this entity's V3 semantic document directly from `v3_doc`.
    pub fn read_v3(&self) -> Result<haru_model::editor_v3::DocumentV3> {
        if !self.is_v3() {
            return Err("Document is not V3".into());
        }
        let tree_replica = editor_tree::EditorTreeReplica::from_loro_doc(self.0.clone());
        tree_replica.project_v3()
    }

    fn legacy_v3_bootstrap(&self, domain: Domain, id: &str) -> Result<Option<LoroDoc>> {
        let fields = self.0.get_map("fields").get_deep_value().to_json_value();
        if fields.get("id").is_none() {
            return Ok(None);
        }
        if fields["id"] != id || fields["domain"] != domain.name() {
            return Err("Mismatched document".into());
        }
        if self.is_v3() {
            return Ok(None);
        }
        let mut legacy = self.project(domain, id, 0)?;
        if !legacy["richBlocks"].is_array() {
            let runs = inline::Runs::rich(&self.0.get_text("body"));
            haru_model::rich::set_runs(&mut legacy, runs);
        }
        let baseline = haru_model::editor_v3::migrate_from_v2(&legacy["richBlocks"])?;
        Ok(Some(editor_tree::EditorTreeReplica::bootstrap_v3(
            &baseline,
            v3_bootstrap_peer(domain, id),
        )?))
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
        let frontier = loro::Frontiers::decode(bytes).map_err(haru_model::Error::replica)?;
        Self(
            self.0
                .fork_at(&frontier)
                .map_err(haru_model::Error::replica)?,
        )
        .project(domain, id, revision)
    }
    pub fn snapshot(&self) -> Result<Vec<u8>> {
        self.0
            .export(ExportMode::Snapshot)
            .map_err(haru_model::Error::replica)
    }
    pub fn import(&self, update: &[u8]) -> Result<bool> {
        let status = self.0.import(update).map_err(haru_model::Error::replica)?;
        Ok(status.pending.is_none())
    }
    pub fn project(&self, domain: Domain, id: &str, revision: i64) -> Result<Value> {
        let map = self.0.get_map("fields").get_deep_value().to_json_value();
        if map["domain"] != domain.name() || map["id"] != id {
            return Err("Loro identity mismatch".into());
        }
        let text = self.0.get_text("body");
        let rich_version = match map.get("v:richVersion") {
            None => None,
            Some(v) if v == "1" => Some(1),
            Some(v) if v == "2" => Some(2),
            Some(v) if v == "3" => Some(3),
            Some(_) => return Err("Unsupported document version".into()),
        };
        let (body, embeds) = match rich_version {
            Some(3) => (String::new(), Vec::new()),
            Some(_) => body::rich_project(&text),
            None => body::project(&text)?,
        };
        let mut row = json!({"id":id,"revision":revision,"body":body});

        if !embeds.is_empty() {
            row["embeds"] = json!(embeds);
        }
        let mut tags = Vec::new();
        let mut dependencies = Vec::new();
        let mut lifecycle_blob: Option<Value> = None;
        for (k, v) in map.as_object().ok_or("Invalid Loro fields")? {
            if let Some(att) = k.strip_prefix("a:") {
                row["attachments"][att] =
                    serde_json::from_str(v.as_str().ok_or("Invalid attachment")?)?;
            }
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
                if matches!(name, "id" | "revision" | "body" | "embeds" | "attachments") {
                    return Err("Invalid field".into());
                }
                // V3 document structure lives in the typed `v3_doc` tree. Ignore
                // legacy scalar copies so tree projection remains authoritative.
                if name == "richDocumentV3" {
                    continue;
                }
                if name == "lifecycle" {
                    lifecycle_blob = Some(serde_json::from_str(
                        v.as_str().ok_or("Invalid lifecycle value")?,
                    )?);
                } else {
                    row[name] = serde_json::from_str(v.as_str().ok_or("Invalid field value")?)?;
                }
            }
        }
        // Concurrent prefix changes choose one display name, but every
        // previously published prefix must still resolve.
        if let Some(names) = row
            .get_mut("identifierPrefixes")
            .and_then(Value::as_array_mut)
        {
            for prefix in map
                .as_object()
                .unwrap()
                .keys()
                .filter_map(|k| k.strip_prefix("prefix:"))
            {
                if !names.iter().any(|name| name == prefix) {
                    names.push(json!(prefix));
                }
            }
        }
        if let Some(lc) = lifecycle_blob.and_then(|v| v.as_object().cloned()) {
            for k in ["status", "previousActiveStatus", "completed", "canceled"] {
                if let Some(val) = lc.get(k) {
                    row[k] = val.clone();
                } else if let Some(obj) = row.as_object_mut() {
                    obj.remove(k);
                }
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
        match rich_version {
            Some(3) => {
                row["richVersion"] = json!(3);
                let semantic = self.read_v3()?;
                row["body"] = json!(haru_model::editor_v3::v2::projected_body(&semantic)?);
                let projected_embeds = haru_model::editor_v3::v2::projected_embeds(&semantic)?;
                if projected_embeds.is_empty() {
                    row.as_object_mut()
                        .ok_or("Invalid projection")?
                        .remove("embeds");
                } else {
                    row["embeds"] = json!(projected_embeds);
                }
                if let Some((blocks, body)) =
                    haru_model::editor_v3::v2::project_to_v2_derived(&semantic)?
                {
                    debug_assert_eq!(row["body"], json!(body));
                    row["richBlocks"] = blocks;
                }
                row["richDocumentV3"] = serde_json::to_value(semantic)?;
            }
            Some(2) => {
                haru_model::rich::set_runs(&mut row, inline::Runs::rich(&text));
                if let Some(tail) = row["richBlocks"].as_array_mut().and_then(|b| b.last_mut()) {
                    if tail["text"] == "" && map["tail"].is_string() {
                        tail["id"] = map["tail"].clone();
                    }
                }
            }
            Some(1) => {
                haru_model::rich::compat::migrate_v1_runs(&mut row, inline::Runs::rich(&text))?;
            }
            _ => {
                if row.get("richVersion").is_some() {
                    return Err("Unsupported document version".into());
                }
            }
        }
        Ok(row)
    }
    pub fn edit(&self, domain: Domain, row: &Value, peer: u64) -> Result<Change> {
        if row.get("kind").is_none()
            && (row["richVersion"] != 3 || !row["richDocumentV3"].is_object())
        {
            return Err("Document writes require a typed V3 payload".into());
        }
        self.edit_fields(domain, row, peer)
    }

    /// Historical test data only. The shipping library cannot invoke the old
    /// body writer to create an unversioned or V2 document.
    #[cfg(any(test, feature = "historical-fixtures"))]
    pub fn edit_historical_fixture(
        &self,
        domain: Domain,
        row: &Value,
        peer: u64,
    ) -> Result<Change> {
        self.edit_fields(domain, row, peer)
    }

    fn edit_fields(&self, domain: Domain, row: &Value, peer: u64) -> Result<Change> {
        let fields = self.0.get_map("fields");
        let old = fields.get_deep_value().to_json_value();
        let writing_v3 =
            row.get("richVersion") == Some(&json!(3)) && row.get("richDocumentV3").is_some();
        let semantic_v3 = if writing_v3 {
            let semantic: haru_model::editor_v3::DocumentV3 =
                serde_json::from_value(row["richDocumentV3"].clone())?;
            haru_model::editor_v3::validate(&semantic)?;
            haru_model::editor_v3::v2::project_to_v2(&semantic, field(row, "body")?)?;
            Some(semantic)
        } else {
            None
        };
        if writing_v3 {
            if old
                .get("v:richVersion")
                .is_some_and(|v| v != "1" && v != "2" && v != "3")
            {
                return Err("Unsupported document version".into());
            }
        } else if old
            .get("v:richVersion")
            .is_some_and(|v| v != "1" && v != "2")
            || row.get("richVersion").is_some_and(|v| v != 2)
        {
            return Err("Unsupported document version".into());
        }
        let bootstrap =
            if writing_v3 && old.get("v:richVersion").and_then(Value::as_str) != Some("3") {
                self.legacy_v3_bootstrap(domain, field(row, "id")?)?
            } else {
                None
            };
        self.0
            .set_peer_id(peer)
            .map_err(haru_model::Error::replica)?;
        let before = self.0.oplog_vv();
        let id = field(row, "id")?;
        if old.get("id").is_none() {
            fields
                .insert("id", id)
                .map_err(haru_model::Error::replica)?;
            fields
                .insert("domain", domain.name())
                .map_err(haru_model::Error::replica)?;
        } else if old["id"] != id || old["domain"] != domain.name() {
            return Err("Mismatched document".into());
        }
        for prefix in row["identifierPrefixes"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
        {
            let key = format!("prefix:{prefix}");
            if old.get(&key).is_none() {
                fields
                    .insert(&key, true)
                    .map_err(haru_model::Error::replica)?;
            }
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
                fields
                    .insert(key, true)
                    .map_err(haru_model::Error::replica)?;
            }
        }
        // Attachment metadata merges independently per attachment ID.
        if let Some(attachments) = row["attachments"].as_object() {
            for (id, att) in attachments {
                let key = format!("a:{id}");
                let encoded = att.to_string();
                if old[&key] != encoded {
                    fields
                        .insert(&key, encoded)
                        .map_err(haru_model::Error::replica)?;
                }
            }
        }
        // A position and its card move atomically. Different cards merge independently.
        if let Some(cards) = row["board"].as_object() {
            for (id, card) in cards {
                let key = format!("b:{id}");
                let encoded = card.to_string();
                if old[&key] != encoded {
                    fields
                        .insert(&key, encoded)
                        .map_err(haru_model::Error::replica)?;
                }
            }
        }
        // For tasks, lifecycle fields travel together under one atomic LWW key so
        // concurrent offline edits cannot produce a completed + In Progress split.
        let atomic_lifecycle = domain == Domain::Tasks && row.get("kind").is_none();
        if atomic_lifecycle {
            let mut lc = serde_json::Map::new();
            for k in ["status", "previousActiveStatus", "completed", "canceled"] {
                if let Some(v) = row.get(k).filter(|v| !v.is_null()) {
                    lc.insert(k.into(), v.clone());
                }
            }
            if lc.is_empty() {
                if old.get("v:lifecycle").is_some() {
                    fields
                        .delete("v:lifecycle")
                        .map_err(haru_model::Error::replica)?;
                }
            } else {
                let encoded = Value::Object(lc).to_string();
                if old["v:lifecycle"] != encoded {
                    fields
                        .insert("v:lifecycle", encoded)
                        .map_err(haru_model::Error::replica)?;
                }
            }
            for legacy in [
                "v:status",
                "v:previousActiveStatus",
                "v:completed",
                "v:canceled",
            ] {
                if old.get(legacy).is_some() {
                    fields.delete(legacy).map_err(haru_model::Error::replica)?;
                }
            }
        }
        // Only touched fields get new operations. This preserves concurrent edits to other fields.
        for (k, value) in row.as_object().ok_or("Invalid entity")? {
            if matches!(
                k.as_str(),
                "attachments"
                    | "embeds"
                    | "richBlocks"
                    | "richDocumentV3"
                    | "board"
                    | "tagIDs"
                    | "dependencies"
                    | "id"
                    | "revision"
                    | "body"
            ) || (atomic_lifecycle
                && matches!(
                    k.as_str(),
                    "status" | "previousActiveStatus" | "completed" | "canceled"
                ))
            {
                continue;
            }
            let name = format!("v:{k}");
            let encoded = value.to_string();
            if old[&name] != encoded {
                fields
                    .insert(&name, encoded)
                    .map_err(haru_model::Error::replica)?;
            }
        }
        for key in old.as_object().ok_or("Invalid attributes")?.keys() {
            if let Some(id) = key.strip_prefix("a:") {
                if row["attachments"].get(id).is_none() {
                    fields.delete(key).map_err(haru_model::Error::replica)?;
                }
            }
            if let Some(id) = key.strip_prefix("b:") {
                if row["board"].get(id).is_none() {
                    fields.delete(key).map_err(haru_model::Error::replica)?;
                }
            }
            if (key.starts_with("t:") || key.starts_with("d:")) && !tags.contains(key) {
                fields.delete(key).map_err(haru_model::Error::replica)?;
            }
            if let Some(name) = key.strip_prefix("v:") {
                if name == "richDocumentV3" {
                    fields.delete(key).map_err(haru_model::Error::replica)?;
                    continue;
                }
                if name == "lifecycle" && atomic_lifecycle {
                    continue;
                }
                if row.get(name).is_none() {
                    fields.delete(key).map_err(haru_model::Error::replica)?;
                }
            }
        }
        let embeds = haru_model::attachments::embeds(row);
        if writing_v3 {
            let v3 = semantic_v3.as_ref().ok_or("Missing V3 document")?;
            let _ = haru_model::editor_v3::v2::project_to_v2(v3, field(row, "body")?)?;
            fields
                .insert("v:richVersion", "3")
                .map_err(haru_model::Error::replica)?;
            if let Some(bootstrap) = bootstrap {
                let snapshot = bootstrap
                    .export(ExportMode::Snapshot)
                    .map_err(haru_model::Error::replica)?;
                self.0
                    .import(&snapshot)
                    .map_err(haru_model::Error::replica)?;
            }
            editor_tree::EditorTreeReplica::from_loro_doc(self.0.clone()).load_v3(v3)?;
        } else if row.get("richVersion").is_some() {
            if let Some(tail) = row["richBlocks"]
                .as_array()
                .and_then(|b| b.last())
                .filter(|b| b["text"] == "")
            {
                if old["tail"] != tail["id"] {
                    fields
                        .insert("tail", field(tail, "id")?)
                        .map_err(haru_model::Error::replica)?;
                }
            } else if old.get("tail").is_some() {
                fields.delete("tail").map_err(haru_model::Error::replica)?;
            }
            inline::Runs::rich_edit(&self.0.get_text("body"), row)?;
        } else {
            body::edit(&self.0.get_text("body"), field(row, "body")?, &embeds)?;
        }
        self.finish_change(
            domain,
            id,
            &before,
            row["richVersion"] == 2 || old["v:richVersion"] == "2" || old["v:richVersion"] == "1",
            writing_v3,
        )
    }

    /// The storage layer has verified that only these independent map entries
    /// and the modification time changed. Leave text and unrelated keys alone.
    pub fn edit_board(&self, row: &Value, keys: &[String], peer: u64) -> Result<Change> {
        let id = field(row, "id")?;
        let fields = self.0.get_map("fields");
        let get = |name: &str| fields.get(name).map(|v| v.get_deep_value().to_json_value());
        if get("id").as_ref().and_then(Value::as_str) != Some(id)
            || get("domain").as_ref().and_then(Value::as_str) != Some(Domain::Notes.name())
            || get("v:richVersion") != row.get("richVersion").map(|v| Value::String(v.to_string()))
        {
            return Err("Mismatched board document".into());
        }
        self.0
            .set_peer_id(peer)
            .map_err(haru_model::Error::replica)?;
        let before = self.0.oplog_vv();
        for key in keys {
            let slot = format!("b:{key}");
            if let Some(card) = row["board"].get(key) {
                fields
                    .insert(&slot, card.to_string())
                    .map_err(haru_model::Error::replica)?;
            } else {
                fields.delete(&slot).map_err(haru_model::Error::replica)?;
            }
        }
        fields
            .insert("v:modified", row["modified"].to_string())
            .map_err(haru_model::Error::replica)?;
        self.finish_change(Domain::Notes, id, &before, false, row["richVersion"] == 3)
    }

    fn finish_change(
        &self,
        domain: Domain,
        id: &str,
        before: &loro::VersionVector,
        rich: bool,
        v3: bool,
    ) -> Result<Change> {
        self.0.commit();
        let delta = self
            .0
            .export(ExportMode::updates(before))
            .map_err(haru_model::Error::replica)?;
        let payload = serde_json::to_vec(
            &json!({"format":if v3 { PACKET_FORMAT_V3 } else if rich {11} else {7},"domain":domain.name(),"id":id,"delta":encode(&delta)}),
        )?;
        Ok(Change {
            snapshot: self.snapshot()?,
            payload,
        })
    }
}

pub fn unpack(domain: Domain, record: &str, bytes: &[u8]) -> Result<(String, Vec<u8>)> {
    let (id, delta, _) = unpack_with_format(domain, record, bytes)?;
    Ok((id, delta))
}

/// Decodes a transport envelope and preserves its version for storage policy.
/// Format 12 is the first packet format that can establish a V3 semantic tree.
pub fn unpack_with_format(
    domain: Domain,
    record: &str,
    bytes: &[u8],
) -> Result<(String, Vec<u8>, i64)> {
    if key(bytes) != record {
        return Err("Invalid record digest".into());
    }
    let packet: Value = serde_json::from_slice(bytes)?;
    let format = packet["format"].as_i64().unwrap_or(0);
    if !(1..=PACKET_FORMAT_V3).contains(&format) || packet["domain"] != domain.name() {
        return Err("Unexpected update format or domain".into());
    }
    Ok((
        field(&packet, "id")?.to_owned(),
        decode(field(&packet, "delta")?)?,
        format,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    fn save(doc: &Document, domain: Domain, body: &str, peer: u64) -> Change {
        doc.edit_historical_fixture(domain, &json!({"body":body,"id":"abc"}), peer)
            .unwrap()
    }
    fn merge(a: &Document, change: &Change, domain: Domain) {
        let (_, delta) = unpack(domain, &key(&change.payload), &change.payload).unwrap();
        assert!(a.import(&delta).unwrap());
        assert!(a.import(&delta).unwrap());
    }
    #[test]
    fn current_document_writer_rejects_untyped_rows_before_allocating_history() {
        let doc = Document::restore(None).unwrap();
        for input in [
            json!({"id":"one","body":"text"}),
            json!({"id":"one","body":"text","richVersion":2,"richBlocks":[]}),
            json!({"id":"one","body":"text","richVersion":3}),
        ] {
            assert!(doc.edit(Domain::Notes, &input, 17).is_err());
            assert!(doc.frontier_is_empty());
        }
    }

    #[test]
    fn v3_document_is_replicated_only_in_typed_tree_and_preserves_body() {
        use haru_model::editor_v3::{DocumentV3, Node, NodeId, NodeKind, TextContent};
        let semantic = DocumentV3::new(vec![Node {
            native: None,
            id: NodeId::new("list"),
            kind: NodeKind::Checklist {
                items: vec![Node {
                    native: None,
                    id: NodeId::new("item"),
                    kind: NodeKind::ListItem {
                        checked: Some(true),
                        children: vec![Node {
                            native: None,
                            id: NodeId::new("p"),
                            kind: NodeKind::Paragraph {
                                content: TextContent::plain("Keep body"),
                            },
                        }],
                    },
                }],
            },
        }]);
        let row = json!({"id":"v3-note","revision":2,"body":"☑ Keep body","richVersion":3,
            "richDocumentV3":semantic});
        let first = Document::restore(None).unwrap();
        let change = first.edit(Domain::Notes, &row, 31).unwrap();
        let restored = Document::restore(Some(&change.snapshot)).unwrap();
        let fields = restored
            .0
            .get_map("fields")
            .get_deep_value()
            .to_json_value();
        assert!(
            fields.get("v:richDocumentV3").is_none(),
            "typed tree is the V3 authority"
        );
        let projected = restored.project(Domain::Notes, "v3-note", 3).unwrap();
        assert_eq!(projected["body"], "☑ Keep body");
        assert_eq!(projected["richDocumentV3"], row["richDocumentV3"]);
    }

    #[test]
    fn v3_promotion_keeps_legacy_body_read_only_and_uses_enveloped_packet() {
        use haru_model::editor_v3::{DocumentV3, Node};

        let doc = Document::restore(None).unwrap();
        doc.edit_historical_fixture(Domain::Notes, &json!({"id":"promote","body":"old body"}), 1)
            .unwrap();
        let v3 = DocumentV3::new(vec![Node::paragraph("p1", "new semantic body")]);
        let change = doc
            .edit(
                Domain::Notes,
                &json!({
                    "id":"promote", "revision":2, "body":"new semantic body", "richVersion":3,
                    "richDocumentV3":v3,
                }),
                2,
            )
            .unwrap();

        assert_eq!(doc.0.get_text("body").to_string(), "old body");
        assert_eq!(
            doc.project(Domain::Notes, "promote", 3).unwrap()["body"],
            "new semantic body"
        );
        let packet: Value = serde_json::from_slice(&change.payload).unwrap();
        assert_eq!(packet["format"], PACKET_FORMAT_V3);
        let (packet_id, packet_delta, packet_format) =
            unpack_with_format(Domain::Notes, &key(&change.payload), &change.payload).unwrap();
        assert_eq!(packet_id, "promote");
        assert_eq!(packet_format, PACKET_FORMAT_V3);
        assert!(!packet_delta.is_empty());
        let (id, delta) = unpack(Domain::Notes, &key(&change.payload), &change.payload).unwrap();
        assert_eq!(id, "promote");
        let peer = Document::restore(Some(&doc.snapshot().unwrap())).unwrap();
        let other = Document::restore(Some(&doc.snapshot().unwrap())).unwrap();
        assert!(!peer
            .edit(
                Domain::Notes,
                &json!({"id":"promote", "richVersion":2, "body":"stale overwrite"}),
                3,
            )
            .is_ok());
        assert!(other.import(&delta).unwrap());
        assert_eq!(
            other.project(Domain::Notes, "promote", 3).unwrap()["body"],
            "new semantic body"
        );
    }

    #[test]
    fn v3_embeds_are_projected_from_typed_content_when_legacy_body_is_stale() {
        use haru_model::editor_v3::{
            DocumentV3, InlineMark, InlineObject, MarkKind, Node, NodeId, NodeKind, TextContent,
        };

        let doc = Document::restore(None).unwrap();
        doc.edit_historical_fixture(Domain::Notes, &json!({"id":"media","body":"stale"}), 11)
            .unwrap();
        let mut content = TextContent::plain("A\u{fffc} B");
        content.marks.push(InlineMark {
            start: 1,
            length: 1,
            kind: MarkKind::Object {
                id: "object-1".into(),
                object: InlineObject::Media {
                    attachment: "att-1".into(),
                },
            },
        });
        let semantic = DocumentV3::new(vec![Node {
            native: None,
            id: NodeId::new("p1"),
            kind: NodeKind::Paragraph { content },
        }]);
        let expected_body = haru_model::editor_v3::v2::projected_body(&semantic).unwrap();
        doc.edit(
            Domain::Notes,
            &json!({"id":"media", "body":expected_body, "richVersion":3, "richDocumentV3":semantic}),
            12,
        )
        .unwrap();

        assert_eq!(doc.0.get_text("body").to_string(), "stale");
        let projected = doc.project(Domain::Notes, "media", 3).unwrap();
        assert_eq!(projected["body"], "A\u{fffc} B");
        assert_eq!(projected["embeds"], json!([{"offset":1,"id":"att-1"}]));
        assert!(projected["richBlocks"][0]["objects"].is_array());
    }
    #[test]
    fn v1_packets_snapshots_and_history_are_supported_and_migrated() {
        let old = Document::restore(None).unwrap();
        let fields = old.0.get_map("fields");
        fields.insert("domain", "Notes").unwrap();
        fields.insert("id", "abc").unwrap();
        fields.insert("v:richVersion", "1").unwrap();
        let text = old.0.get_text("body");
        text.insert(0, "🌱\n**literal**").unwrap();
        text.mark(0..4, "haru.bold", "1").unwrap();
        let bytes = old.0.export(ExportMode::all_updates()).unwrap();
        let payload = serde_json::to_vec(
            &json!({"format":10,"domain":"Notes","id":"abc","delta":encode(&bytes)}),
        )
        .unwrap();
        let domain = Domain::Notes;
        let (id, delta) = unpack(domain, &key(&payload), &payload).unwrap();
        assert_eq!(id, "abc");
        let doc = Document::restore(None).unwrap();
        assert!(doc.import(&delta).unwrap());
        assert_eq!(doc.rich_version(), Some(1));
        assert!(doc.is_rich());
        let frontier = doc.frontier();
        let projected = doc.project(domain, "abc", 1).unwrap();
        assert_eq!(projected["richVersion"], 2);
        assert_eq!(projected["body"], "🌱\n**literal**");
        assert_eq!(projected["richBlocks"][0]["marks"][0]["kind"], "bold");
        // Historical V1 frontier remains readable via project_at.
        let past = doc.project_at(domain, "abc", 1, &frontier).unwrap();
        assert_eq!(past, projected);
        // Editing the V1 replica upgrades it to V2 in place while preserving history.
        let mut edited = projected.clone();
        edited["body"] = json!("🌱\n**literal**!");
        edited["richBlocks"][1]["text"] = json!("**literal**!");
        let change = doc.edit_historical_fixture(domain, &edited, 23).unwrap();
        let after = Document::restore(Some(&change.snapshot)).unwrap();
        assert_eq!(after.rich_version(), Some(2));
        assert_eq!(
            after.project(domain, "abc", 2).unwrap()["body"],
            "🌱\n**literal**!"
        );
        assert_eq!(
            after.project_at(domain, "abc", 1, &frontier).unwrap()["body"],
            "🌱\n**literal**"
        );
        // Unknown future versions and formats are still rejected.
        let future_payload = serde_json::to_vec(
            &json!({"format":99,"domain":"Notes","id":"abc","delta":encode(&bytes)}),
        )
        .unwrap();
        assert!(unpack(domain, &key(&future_payload), &future_payload).is_err());
    }

    #[test]
    fn v2_object_ids_survive_replica_edits() {
        let domain = Domain::Notes;
        let doc = Document::restore(None).unwrap();
        let mut row = json!({"body":"# Title\n$x$\n","id":"abc"});
        haru_model::rich::Fragment::from_row(&row)
            .unwrap()
            .write(&mut row);
        row["richBlocks"][0]["id"] = json!("heading");
        row["richBlocks"][1]["objects"][0]["id"] = json!("formula");
        row["richBlocks"][2]["id"] = json!("tail");
        let saved = doc.edit_historical_fixture(domain, &row, 1).unwrap();
        let other = Document::restore(Some(&saved.snapshot)).unwrap();
        let mut restored = other.project(domain, "abc", 1).unwrap();
        assert_eq!(row["richBlocks"], restored["richBlocks"]);
        restored["body"] = json!("Changed\n\u{fffc}\n");
        restored["richBlocks"][0]["text"] = json!("Changed\n");
        restored["richBlocks"][0]["marks"][0]["length"] = json!(7);
        restored["richBlocks"][1]["objects"][0]["source"] = json!("y");
        let change = other.edit_historical_fixture(domain, &restored, 2).unwrap();
        merge(&doc, &change, domain);
        let merged = doc.project(domain, "abc", 2).unwrap();
        assert_eq!(restored["richBlocks"], merged["richBlocks"]);
        assert_eq!(
            haru_model::rich::export(&merged)["body"],
            "# Changed\n$y$\n"
        );
    }
    #[test]
    fn rich_markdown_merge() {
        for domain in [Domain::Tasks, Domain::Notes, Domain::Journal] {
            let a = Document::restore(None).unwrap();
            let old = save(&a, domain, "**Hello** 🌱", 1);
            let mut row = json!({"body":"Hello 🌱","id":"abc",
                "richRuns":[{"kind":"bold","start":0,"length":5,"value":"1"}]});
            let marks = row.as_object_mut().unwrap().remove("richRuns").unwrap();
            haru_model::rich::set_runs(&mut row, serde_json::from_value(marks).unwrap());
            let change = a.edit_historical_fixture(domain, &row, 1).unwrap();
            let b = Document::restore(Some(&change.snapshot)).unwrap();
            assert_eq!(
                b.project(domain, "abc", 2).unwrap()["richBlocks"][0]["marks"],
                row["richBlocks"][0]["marks"]
            );
            assert_eq!(
                Document::restore(Some(&old.snapshot))
                    .unwrap()
                    .project(domain, "abc", 1)
                    .unwrap()["body"],
                "**Hello** 🌱"
            );
            row["richBlocks"][0]["marks"]
                .as_array_mut()
                .unwrap()
                .push(json!({"kind":"highlight","start":6,"length":2,"value":"green"}));
            let mark = a.edit_historical_fixture(domain, &row, 1).unwrap();
            row["richBlocks"][0]["marks"].as_array_mut().unwrap().pop();
            row["body"] = json!("Hello 🌱!");
            row["richBlocks"][0]["text"] = row["body"].clone();
            let text = b.edit_historical_fixture(domain, &row, 2).unwrap();
            merge(&a, &text, domain);
            merge(&b, &mark, domain);
            let merged = a.project(domain, "abc", 4).unwrap();
            assert_eq!(merged, b.project(domain, "abc", 4).unwrap());
            assert_eq!(merged["body"], "Hello 🌱!");
            assert_eq!(
                merged["richBlocks"][0]["marks"].as_array().unwrap().len(),
                2
            );
        }
    }
    proptest::proptest! {
        #![proptest_config(proptest::test_runner::Config::with_cases(32))]
        #[test]
        fn concurrent_delivery(left in "[a-z한🌱]{1,12}", right in "[A-Z界🙂]{1,12}") {
            let domain = Domain::Notes;
            let base = save(&Document::restore(None).unwrap(), domain, "seed", 1);
            let fork = || Document::restore(Some(&base.snapshot)).unwrap();
            let a = save(&fork(), domain, &left, 2);
            let b = save(&fork(), domain, &right, 3);
            let project = |first, second| {
                let doc = fork();
                merge(&doc, first, domain);
                merge(&doc, second, domain);
                doc.project(domain, "abc", 3).unwrap()
            };
            assert_eq!(project(&a, &b), project(&b, &a));
        }
    }

    #[test]
    fn concurrent_task_intervals_are_atomic_and_estimates_independent() {
        let domain = Domain::Tasks;
        let mut row = json!({"id":"task","body":"","title":"Write","trashed":false});
        let base = Document::restore(None)
            .unwrap()
            .edit_historical_fixture(domain, &row, 1)
            .unwrap();
        let a = Document::restore(Some(&base.snapshot)).unwrap();
        let b = Document::restore(Some(&base.snapshot)).unwrap();
        let left = json!({"kind":"day","start":0.0,"zone":"UTC"});
        let right = json!({"kind":"timeRange","start":100.0,"end":3700.0,"zone":"UTC"});
        row["taskDate"] = left.clone();
        let ca = a.edit_historical_fixture(domain, &row, 2).unwrap();
        row["taskDate"] = right.clone();
        row["estimate"] = json!(120);
        let cb = b.edit_historical_fixture(domain, &row, 3).unwrap();
        merge(&a, &cb, domain);
        merge(&b, &ca, domain);
        let result = a.project(domain, "task", 3).unwrap();
        assert_eq!(result, b.project(domain, "task", 3).unwrap());
        assert!(result["taskDate"] == left || result["taskDate"] == right);
        assert_eq!(result["estimate"], 120);
    }

    #[test]
    fn atomic_task_lifecycle_never_splits_across_concurrent_edits() {
        let domain = Domain::Tasks;
        let base_row =
            json!({"id":"t1","body":"","title":"Search","status":"started","trashed":false});
        let base = Document::restore(None)
            .unwrap()
            .edit_historical_fixture(domain, &base_row, 1)
            .unwrap();
        let peer_a = Document::restore(Some(&base.snapshot)).unwrap();
        let peer_b = Document::restore(Some(&base.snapshot)).unwrap();

        // Peer A completes the task; Peer B moves it to In review offline.
        let mut completed_row = base_row.clone();
        completed_row["completed"] = json!(100.);
        completed_row["status"] = json!("done");
        completed_row["previousActiveStatus"] = json!("started");
        let ca = peer_a
            .edit_historical_fixture(domain, &completed_row, 2)
            .unwrap();

        let mut review_row = base_row.clone();
        review_row["status"] = json!("review");
        let cb = peer_b
            .edit_historical_fixture(domain, &review_row, 3)
            .unwrap();

        merge(&peer_a, &cb, domain);
        merge(&peer_b, &ca, domain);

        let pa = peer_a.project(domain, "t1", 3).unwrap();
        let pb = peer_b.project(domain, "t1", 3).unwrap();
        assert_eq!(pa, pb);
        // Must be either cleanly completed ("done") OR cleanly active ("review"), never both.
        if pa["completed"].is_number() {
            assert_eq!(pa["status"], "done");
        } else {
            assert_eq!(pa["status"], "review");
            assert!(pa["completed"].is_null());
        }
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
            .edit_historical_fixture(d, &json!({"id":"e","body":"## 한글 🌱\n• word"}), 1)
            .unwrap();
        let a = Document::restore(Some(&base.snapshot)).unwrap();
        let b = Document::restore(Some(&base.snapshot)).unwrap();
        let ca = a
            .edit_historical_fixture(d, &json!({"id":"e","body":"## **한글** 🌱\n• word"}), 2)
            .unwrap();
        let cb = b
            .edit_historical_fixture(d, &json!({"id":"e","body":"## 한글 🌱\n• *word*"}), 3)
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
fn concurrent_highlight_and_underline() {
    let d = Domain::Notes;
    let base = Document::restore(None)
        .unwrap()
        .edit_historical_fixture(d, &json!({"id":"e","body":"한글 🌱"}), 1)
        .unwrap();
    let a = Document::restore(Some(&base.snapshot)).unwrap();
    let b = Document::restore(Some(&base.snapshot)).unwrap();
    let ca = a
        .edit_historical_fixture(d, &json!({"id":"e","body":"==한글== 🌱"}), 2)
        .unwrap();
    let cb = b
        .edit_historical_fixture(d, &json!({"id":"e","body":"한글 ++🌱++"}), 3)
        .unwrap();
    for (doc, other) in [(a, cb), (b, ca)] {
        doc.import(&unpack(d, &key(&other.payload), &other.payload).unwrap().1)
            .unwrap();
        assert_eq!(doc.0.get_text("body").to_string(), "한글 🌱");
        assert_eq!(doc.project(d, "e", 2).unwrap()["body"], "==한글== ++🌱++");
    }
}

#[test]
fn inline_round_trip() {
    let doc = Document::restore(None).unwrap();
    for (i, line) in [
        "**한글🌱** and *italics* ~~strike~~ `code`",
        "==한글🌱== and ++underline++",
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
            .edit_historical_fixture(Domain::Notes, &json!({"id":"e","body":line}), i as u64 + 1)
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
            .edit_historical_fixture(domain, &json!({"id":"e","body":file}), 1)
            .unwrap();
        let a = Document::restore(Some(&seed.snapshot)).unwrap();
        let b = Document::restore(Some(&seed.snapshot)).unwrap();
        assert_eq!(a.project(domain, "e", 1).unwrap()["body"], file);
        let ca = a
            .edit_historical_fixture(domain, &json!({"id":"e","body":"Start\n## End"}), 2)
            .unwrap();
        let cb = b
            .edit_historical_fixture(domain, &json!({"id":"e","body":"## End\n끝"}), 3)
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
        doc.edit_historical_fixture(Domain::Notes, &json!({"id":"x","body":value}), 1)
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
    let start = a.edit_historical_fixture(Domain::Notes, &row, 1)?;
    let b = Document::restore(Some(&start.snapshot))?;
    let mut other = row.clone();
    row["board"]["a"]["x"] = json!(42);
    other["board"].as_object_mut().unwrap().remove("b");
    let left = a.edit_historical_fixture(Domain::Notes, &row, 1)?;
    let right = b.edit_historical_fixture(Domain::Notes, &other, 2)?;
    a.import(&right.snapshot)?;
    b.import(&left.snapshot)?;
    let merged = a.project(Domain::Notes, "n", 3)?;
    assert_eq!(merged, b.project(Domain::Notes, "n", 3)?);
    assert_eq!(merged["board"], json!({"a":{"x":42,"y":0,"text":"one"}}));
    assert_eq!(merged["body"], "body");
    Ok(())
}

#[test]
fn attachments_and_embeds_merge_without_mark_expansion() -> Result<()> {
    let key_a = format!("u1-{}", "a".repeat(64));
    let key_b = format!("u1-{}", "b".repeat(64));
    let att_a = json!({"id":"att-1","key":key_a,"name":"photo.png","kind":"image","uti":"public.png","bytes":1024});
    let att_b = json!({"id":"att-2","key":key_b,"name":"spec.pdf","kind":"pdf","uti":"com.adobe.pdf","bytes":2048});
    // "🌱 " is 3 UTF-16 code units (surrogate pair + space).
    let base_body = "🌱 \u{fffc} end";
    let mut row = json!({
        "id": "n",
        "body": base_body,
        "embeds": [{"offset": 3, "id": "att-1"}],
        "attachments": {"att-1": att_a}
    });
    let a = Document::restore(None)?;
    let start = a.edit_historical_fixture(Domain::Notes, &row, 1)?;
    let b = Document::restore(Some(&start.snapshot))?;

    // Peer A inserts bold text before the embed and renames att-1.
    let mut left_row = row.clone();
    left_row["body"] = json!("**hi** 🌱 \u{fffc} end");
    left_row["embeds"] = json!([{"offset": 10, "id": "att-1"}]);
    left_row["attachments"]["att-1"]["name"] = json!("renamed.png");

    // Peer B appends text after the embed and adds att-2 to the shelf + inline.
    let mut right_row = row.clone();
    right_row["body"] = json!("🌱 \u{fffc} end\n\u{fffc}");
    right_row["embeds"] = json!([{"offset": 3, "id": "att-1"}, {"offset": 9, "id": "att-2"}]);
    right_row["attachments"]["att-2"] = att_b.clone();

    let left = a.edit_historical_fixture(Domain::Notes, &left_row, 1)?;
    let right = b.edit_historical_fixture(Domain::Notes, &right_row, 2)?;
    a.import(&right.snapshot)?;
    b.import(&left.snapshot)?;
    let merged = a.project(Domain::Notes, "n", 3)?;
    assert_eq!(merged, b.project(Domain::Notes, "n", 3)?);
    assert_eq!(merged["body"], "**hi** 🌱 \u{fffc} end\n\u{fffc}");
    assert_eq!(
        merged["embeds"],
        json!([{"offset": 10, "id": "att-1"}, {"offset": 16, "id": "att-2"}])
    );
    assert_eq!(merged["attachments"]["att-1"]["name"], "renamed.png");
    assert_eq!(merged["attachments"]["att-2"], att_b);

    // Removing the inline embed leaves att-1 intact in attachments.
    row = merged.clone();
    row["body"] = json!("**hi** 🌱  end\n\u{fffc}");
    row["embeds"] = json!([{"offset": 15, "id": "att-2"}]);
    a.edit_historical_fixture(Domain::Notes, &row, 1)?;
    let after = a.project(Domain::Notes, "n", 4)?;
    assert_eq!(after["embeds"], json!([{"offset": 15, "id": "att-2"}]));
    assert!(after["attachments"].get("att-1").is_some());
    assert!(after["attachments"].get("att-2").is_some());
    Ok(())
}

#[cfg(test)]
mod properties {
    use super::*;
    use proptest::prelude::*;
    proptest! {
        #![proptest_config(ProptestConfig::with_cases(32))]
        #[test]
        fn markdown_snapshot_roundtrip(title in "[a-z한글🌱]{1,30}", done in any::<bool>()) {
            let check=if done {"x"} else {" "};
            let body=format!("## {title}\n- [{check}] **{title}**\n[링크](haru-notes://note/a)");
            let change=Document::restore(None).unwrap().edit_historical_fixture(Domain::Notes,&json!({"id":"a","body":body}),1).unwrap();
            let doc=Document::restore(Some(&change.snapshot)).unwrap();
            let row=doc.project(Domain::Notes,"a",1).unwrap();
            prop_assert_eq!(row["body"].as_str(),Some(body.as_str()));
        }
    }
}
