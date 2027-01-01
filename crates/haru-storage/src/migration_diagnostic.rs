//! Content-free proof that a private schema-upgrade copy conserved its rows.
use crate::cipher;
use haru_model::{Domain, Result};
use rusqlite::{Connection, OptionalExtension};
use serde::Serialize;
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Debug, Serialize)]
pub struct MigrationConservationEvidence {
    pub prior_rows: usize,
    pub preserved_prior_rows: usize,
    pub added_rows: usize,
    pub added_revision_sum: i64,
    pub recovery_ticket_proofs: usize,
    pub existing_row_attachment_references_proven: usize,
    pub added_row_attachment_references_proven: usize,
    pub attachment_references_proven: usize,
    pub removed_prior_rows: usize,
    pub changed_prior_rows: usize,
    pub recovery_rejections: usize,
    pub tombstone_conflicts: usize,
    pub media_references_missing: usize,
    pub missing_valid_media_keys: usize,
    pub unresolved_media_identifiers: usize,
    pub media_digest_mismatches: usize,
    pub prior_row_checks: BTreeMap<&'static str, usize>,
    pub prior_promotion_checks: BTreeMap<&'static str, usize>,
    pub media_reference_checks: BTreeMap<&'static str, usize>,
    pub recovery_metadata_fields: BTreeSet<&'static str>,
    pub result: &'static str,
}

#[derive(Clone)]
struct StoredRow {
    revision: i64,
    value: Value,
}

fn table(domain: Domain) -> &'static str {
    match domain {
        Domain::Tasks => "tasks",
        Domain::Notes => "notes",
        Domain::Journal => "entries",
    }
}

fn rows(db: &Connection, table: &str) -> Result<BTreeMap<String, StoredRow>> {
    let mut stmt = db.prepare(&format!("SELECT id,revision,data FROM {table} ORDER BY id"))?;
    let records = stmt
        .query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, String>(2)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut result = BTreeMap::new();
    for (id, revision, raw) in records {
        let value: Value = serde_json::from_str(&raw)?;
        if value["id"] != id || value["revision"].as_i64() != Some(revision) {
            return Err("Migration proof found a row identity or revision mismatch".into());
        }
        result.insert(id, StoredRow { revision, value });
    }
    Ok(result)
}

fn without_rich_storage_fields(mut value: Value) -> Value {
    if let Some(map) = value.as_object_mut() {
        for key in ["richVersion", "richRuns", "richBlocks", "richDocumentV3"] {
            map.remove(key);
        }
    }
    value
}

fn expected_migrated_row(domain: Domain, row: &Value) -> Result<Value> {
    let mut expected = row.clone();
    if expected.get("kind").is_none() {
        if haru_model::rich::compat::is_v1(&expected) {
            expected = haru_model::rich::compat::migrate_v1(&expected)?;
        }
        if expected["richVersion"] != 3 || !expected["richDocumentV3"].is_object() {
            haru_model::rich::upgrade_document(&mut expected)?;
        }
    }
    haru_model::validate(domain, &expected)?;
    Ok(expected)
}

fn preserves_expected_migration(expected: &Value, actual: &Value) -> bool {
    if without_rich_storage_fields(expected.clone()) != without_rich_storage_fields(actual.clone())
    {
        return false;
    }
    if expected.get("kind").is_none() {
        expected["richDocumentV3"] == actual["richDocumentV3"]
    } else {
        true
    }
}

fn expected_migration_mismatch(expected: &Value, actual: &Value) -> Option<&'static str> {
    if without_rich_storage_fields(expected.clone()) != without_rich_storage_fields(actual.clone())
    {
        return Some("nonRichMetadataMismatch");
    }
    if expected.get("kind").is_none() && expected["richDocumentV3"] != actual["richDocumentV3"] {
        return Some("richSemanticMismatch");
    }
    None
}

fn differing_nonrich_fields(expected: &Value, actual: &Value) -> BTreeSet<&'static str> {
    let mut fields = BTreeSet::new();
    let (Some(expected), Some(actual)) = (expected.as_object(), actual.as_object()) else {
        fields.insert("rowShape");
        return fields;
    };
    for key in expected.keys().chain(actual.keys()) {
        if matches!(
            key.as_str(),
            "richVersion" | "richRuns" | "richBlocks" | "richDocumentV3"
        ) {
            continue;
        }
        if expected.get(key) != actual.get(key) {
            let category = match key.as_str() {
                "id" => "id",
                "revision" => "revision",
                "body" => "body",
                "title" => "title",
                "date" => "date",
                "modified" => "modified",
                "attachments" => "attachments",
                "embeds" => "embeds",
                "trashed" => "trashed",
                "purged" => "purged",
                "archived" => "archived",
                "deletedAt" => "deletedAt",
                "parentId" => "parentId",
                "createdAt" => "createdAt",
                "updatedAt" => "updatedAt",
                _ => "otherField",
            };
            fields.insert(category);
        }
    }
    fields
}

fn active_tombstone(row: &Value) -> bool {
    row["purged"] == true || row["trashed"] == true || row["archived"] == true
}

fn normalize_original(domain: Domain, mut row: Value) -> Result<Value> {
    if haru_model::rich::compat::is_v1(&row) {
        row = haru_model::rich::compat::migrate_v1(&row)?;
    }
    haru_model::validate(domain, &row)?;
    Ok(row)
}

fn recovery_matches(
    source: &Connection,
    migrated: &Connection,
    domain: Domain,
    id: &str,
    after: &StoredRow,
    metadata_fields: &mut BTreeSet<&'static str>,
) -> Result<&'static str> {
    if !source.table_exists(None, "document_recovery")? {
        return Ok("ticketTableMissing");
    }
    let mut stmt = source.prepare(
        "SELECT ticket,revision,original FROM document_recovery
         WHERE entity=?1 AND resolved<>1 AND original IS NOT NULL",
    )?;
    let candidates = stmt
        .query_map([id], |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, String>(2)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(stmt);
    if candidates.len() != 1 {
        return Ok(if candidates.is_empty() {
            "ticketMissing"
        } else {
            "ticketAmbiguous"
        });
    }
    let (ticket, revision, original_json) = &candidates[0];
    if *revision != after.revision {
        return Ok("ticketRevisionMismatch");
    }
    let original: Value = serde_json::from_str(original_json)?;
    if original["id"] != id || original["revision"].as_i64() != Some(*revision) {
        return Ok("ticketIdentityMismatch");
    }
    let original = normalize_original(domain, original)?;

    // Match the migration's verified replica source at the ticket's recorded
    // revision. A recovery ticket alone is insufficient evidence.
    let snapshot: Option<Vec<u8>> = source
        .query_row("SELECT snapshot FROM documents WHERE id=?1", [id], |row| {
            row.get(0)
        })
        .optional()?;
    let Some(snapshot) = snapshot else {
        return Ok("replicaSnapshotMissing");
    };
    let replica = haru_replica::Document::restore(Some(&snapshot))?;
    let head = replica.project(domain, id, *revision)?;
    haru_model::validate(domain, &head)?;
    if active_tombstone(&original)
        || active_tombstone(&head)
        || active_tombstone(&after.value)
        || original["purged"] != head["purged"]
        || original["trashed"] != head["trashed"]
        || original["archived"] != head["archived"]
        || head["purged"] != after.value["purged"]
        || head["trashed"] != after.value["trashed"]
        || head["archived"] != after.value["archived"]
        || original["deletedAt"] != head["deletedAt"]
        || head["deletedAt"] != after.value["deletedAt"]
    {
        return Ok("tombstoneConflict");
    }
    if crate::reconciliation::compare(&original, &head).is_err() {
        return Ok("replicaContentMismatch");
    }
    let resolved: Option<i64> = migrated
        .query_row(
            "SELECT resolved FROM document_recovery WHERE ticket=?1",
            [ticket],
            |row| row.get(0),
        )
        .optional()?;
    if resolved != Some(1) {
        return Ok("ticketNotResolved");
    }
    // Compare the full row after accounting for only rich-format projection
    // fields and the local revision field. This guards journal metadata too.
    let expected_original = match expected_migrated_row(domain, &original) {
        Ok(value) => value,
        Err(_) => return Ok("originalMigrationInvalid"),
    };
    let expected_head = match expected_migrated_row(domain, &head) {
        Ok(value) => value,
        Err(_) => return Ok("replicaMigrationInvalid"),
    };
    if !preserves_expected_migration(&expected_original, &expected_head) {
        return Ok("replicaContentMismatch");
    }
    if let Some(category) = expected_migration_mismatch(&expected_head, &after.value) {
        if category == "nonRichMetadataMismatch" {
            metadata_fields.extend(differing_nonrich_fields(&expected_head, &after.value));
        }
        Ok(category)
    } else {
        Ok("verified")
    }
}

fn row_reference_keys(row: &Value) -> BTreeSet<String> {
    crate::media::row_references(row)
        .map(str::to_owned)
        .collect()
}

#[derive(Default)]
struct MediaReferenceCheck {
    missing: usize,
    missing_valid_keys: usize,
    unresolved_identifiers: usize,
    digest_mismatch: usize,
}

fn check_media_references(
    source: &Connection,
    refs: &BTreeSet<String>,
) -> Result<MediaReferenceCheck> {
    let mut check = MediaReferenceCheck::default();
    for id in refs {
        let payload: Option<Vec<u8>> = source
            .query_row("SELECT payload FROM media WHERE id=?1", [id], |r| r.get(0))
            .optional()?;
        let Some(payload) = payload else {
            check.missing += 1;
            if haru_model::markdown::valid_key(id) {
                check.missing_valid_keys += 1;
            } else {
                check.unresolved_identifiers += 1;
            }
            continue;
        };
        if haru_replica::key(&payload) != *id {
            check.digest_mismatch += 1;
        }
    }
    Ok(check)
}

fn missing_reference_category(row: &Value, reference: &str) -> &'static str {
    if haru_model::markdown::valid_key(reference) {
        return "missingDirectContentKey";
    }
    if let Some(item) = row["attachments"].as_object().and_then(|map| map.get(reference)) {
        return if haru_model::markdown::valid_key(item["key"].as_str().unwrap_or_default()) {
            "attachmentMapKeyNotResolved"
        } else {
            "attachmentMapKeyHasInvalidOrMissingContentKey"
        };
    }
    if row["richBlocks"].as_array().into_iter().flatten().any(|block| {
        block["objects"].as_array().into_iter().flatten().any(|object| {
            object["attachment"].as_str() == Some(reference)
        })
    }) || v3_has_attachment(&row["richDocumentV3"], reference)
    {
        "unmappedInlineAttachmentIdentifier"
    } else {
        "unresolvedMediaReferenceOther"
    }
}

fn v3_has_attachment(value: &Value, reference: &str) -> bool {
    match value {
        Value::Array(values) => values.iter().any(|value| v3_has_attachment(value, reference)),
        Value::Object(object) => {
            object.get("attachment").and_then(Value::as_str) == Some(reference)
                || object.values().any(|value| v3_has_attachment(value, reference))
        }
        _ => false,
    }
}

fn prove(
    source: &Connection,
    migrated: &Connection,
    domain: Domain,
) -> Result<MigrationConservationEvidence> {
    let table = table(domain);
    let before = rows(source, table)?;
    let after = rows(migrated, table)?;
    let mut changed_prior_rows = 0;
    let mut preserved_prior_rows = 0;
    let mut existing_row_attachment_references_proven = 0;
    let mut media_references_missing = 0;
    let mut missing_valid_media_keys = 0;
    let mut unresolved_media_identifiers = 0;
    let mut media_digest_mismatches = 0;
    let mut prior_row_checks = BTreeMap::<&'static str, usize>::new();
    let mut prior_promotion_checks = BTreeMap::<&'static str, usize>::new();
    let mut media_reference_checks = BTreeMap::<&'static str, usize>::new();
    for (id, old) in &before {
        let Some(new) = after.get(id) else {
            *prior_row_checks.entry("priorRowMissing").or_default() += 1;
            continue;
        };
        let expected = match expected_migrated_row(domain, &old.value) {
            Ok(expected) => expected,
            Err(_) => {
                *prior_row_checks
                    .entry("expectedMigrationInvalid")
                    .or_default() += 1;
                for category in
                    crate::migrations::promotion_failure_categories(domain, &old.value.to_string())
                {
                    *prior_promotion_checks.entry(category).or_default() += 1;
                }
                changed_prior_rows += 1;
                continue;
            }
        };
        if old.revision != new.revision {
            *prior_row_checks.entry("priorRevisionChanged").or_default() += 1;
            changed_prior_rows += 1;
            continue;
        }
        if let Some(category) = expected_migration_mismatch(&expected, &new.value) {
            *prior_row_checks.entry(category).or_default() += 1;
            changed_prior_rows += 1;
            continue;
        }
        {
            let before_refs = row_reference_keys(&old.value);
            let expected_refs = row_reference_keys(&expected);
            let after_refs = row_reference_keys(&new.value);
            if !before_refs.is_subset(&expected_refs) {
                *prior_row_checks
                    .entry("priorMediaReferenceLost")
                    .or_default() += 1;
                changed_prior_rows += 1;
                continue;
            }
            if expected_refs != after_refs {
                *prior_row_checks
                    .entry("migratedMediaReferenceMismatch")
                    .or_default() += 1;
                changed_prior_rows += 1;
                continue;
            }
            let media_check = check_media_references(source, &expected_refs)?;
            media_references_missing += media_check.missing;
            missing_valid_media_keys += media_check.missing_valid_keys;
            unresolved_media_identifiers += media_check.unresolved_identifiers;
            media_digest_mismatches += media_check.digest_mismatch;
            if media_check.missing > 0 {
                for reference in &expected_refs {
                    let present: bool = source.query_row(
                        "SELECT EXISTS(SELECT 1 FROM media WHERE id=?1)",
                        [reference],
                        |r| r.get(0),
                    )?;
                    if !present {
                        *media_reference_checks
                            .entry(missing_reference_category(&expected, reference))
                            .or_default() += 1;
                    }
                }
            }
            if media_check.missing > 0 || media_check.digest_mismatch > 0 {
                *prior_row_checks.entry("priorMediaUnavailable").or_default() += 1;
                changed_prior_rows += 1;
                continue;
            }
            let new_refs = expected_refs
                .difference(&before_refs)
                .cloned()
                .collect::<BTreeSet<_>>();
            existing_row_attachment_references_proven += new_refs.len();
            preserved_prior_rows += 1;
        }
    }
    let removed_prior_rows = before.keys().filter(|id| !after.contains_key(*id)).count();
    let added = after
        .iter()
        .filter(|(id, _)| !before.contains_key(*id))
        .collect::<Vec<_>>();
    if added.len() > 1 {
        return Err("Migration proof allows only the single verified recovery row".into());
    }
    let mut recovery_ticket_proofs = 0;
    let mut recovery_failure_counts = BTreeMap::<&'static str, usize>::new();
    let mut recovery_metadata_fields = BTreeSet::<&'static str>::new();
    let mut added_row_attachment_references_proven = 0;
    let mut added_revision_sum = 0i64;
    let mut recovery_rejections = 0;
    let mut tombstone_conflicts = 0;
    for (id, row) in &added {
        added_revision_sum = added_revision_sum
            .checked_add(row.revision)
            .ok_or("Migration proof revision sum overflow")?;
        if active_tombstone(&row.value) {
            tombstone_conflicts += 1;
            continue;
        }
        let recovery_check = recovery_matches(
            source,
            migrated,
            domain,
            id,
            row,
            &mut recovery_metadata_fields,
        )?;
        if recovery_check == "verified" {
            let refs = row_reference_keys(&row.value);
            let media_check = check_media_references(source, &refs)?;
            media_references_missing += media_check.missing;
            missing_valid_media_keys += media_check.missing_valid_keys;
            unresolved_media_identifiers += media_check.unresolved_identifiers;
            media_digest_mismatches += media_check.digest_mismatch;
            if media_check.missing > 0 {
                for reference in &refs {
                    let present: bool = source.query_row(
                        "SELECT EXISTS(SELECT 1 FROM media WHERE id=?1)",
                        [reference],
                        |r| r.get(0),
                    )?;
                    if !present {
                        *media_reference_checks
                            .entry(missing_reference_category(&row.value, reference))
                            .or_default() += 1;
                    }
                }
            }
            if media_check.missing > 0 || media_check.digest_mismatch > 0 {
                *recovery_failure_counts
                    .entry("recoveredMediaUnavailable")
                    .or_default() += 1;
                recovery_rejections += 1;
                continue;
            }
            recovery_ticket_proofs += 1;
            added_row_attachment_references_proven += refs.len();
        } else {
            *recovery_failure_counts.entry(recovery_check).or_default() += 1;
            recovery_rejections += 1;
            if recovery_check == "tombstoneConflict" {
                tombstone_conflicts += 1;
            }
        }
    }
    if removed_prior_rows != 0
        || changed_prior_rows != 0
        || recovery_ticket_proofs != added.len()
        || recovery_rejections != 0
        || media_references_missing != 0
        || media_digest_mismatches != 0
    {
        let attachment_references_proven =
            existing_row_attachment_references_proven + added_row_attachment_references_proven;
        return Err(format!(
            "Migration conservation proof failed: prior_rows={} preserved_prior_rows={} added_rows={} added_revision_sum={} recovery_ticket_proofs={} existing_row_attachment_references_proven={} added_row_attachment_references_proven={} attachment_references_proven={} removed_prior_rows={} changed_prior_rows={} recovery_rejections={} tombstone_conflicts={} media_references_missing={} missing_valid_media_keys={} unresolved_media_identifiers={} media_digest_mismatches={} prior_row_checks={:?} prior_promotion_checks={:?} media_reference_checks={:?} recovery_checks={:?} recovery_metadata_fields={:?} result=unproven",
            before.len(), preserved_prior_rows, added.len(), added_revision_sum,
            recovery_ticket_proofs, existing_row_attachment_references_proven,
            added_row_attachment_references_proven, attachment_references_proven,
            removed_prior_rows, changed_prior_rows, recovery_rejections, tombstone_conflicts,
            media_references_missing, missing_valid_media_keys, unresolved_media_identifiers,
            media_digest_mismatches, prior_row_checks,
            prior_promotion_checks, media_reference_checks, recovery_failure_counts,
            recovery_metadata_fields
        )
        .into());
    }
    Ok(MigrationConservationEvidence {
        prior_rows: before.len(),
        preserved_prior_rows,
        added_rows: added.len(),
        added_revision_sum,
        recovery_ticket_proofs,
        existing_row_attachment_references_proven,
        added_row_attachment_references_proven,
        attachment_references_proven: existing_row_attachment_references_proven
            + added_row_attachment_references_proven,
        removed_prior_rows,
        changed_prior_rows,
        recovery_rejections,
        tombstone_conflicts,
        media_references_missing,
        missing_valid_media_keys,
        unresolved_media_identifiers,
        media_digest_mismatches,
        prior_row_checks,
        prior_promotion_checks,
        media_reference_checks,
        recovery_metadata_fields,
        result: "proven",
    })
}

pub fn verify_encrypted_migration_copy(
    source_path: &str,
    migrated_path: &str,
    domain: Domain,
    key: &[u8],
) -> Result<MigrationConservationEvidence> {
    let raw_key = cipher::raw_key(key)?;
    let source = cipher::keyed_readonly(std::path::Path::new(source_path), &raw_key)?;
    let migrated = cipher::keyed_readonly(std::path::Path::new(migrated_path), &raw_key)?;
    prove(&source, &migrated, domain)
}

#[cfg(test)]
mod tests {
    use super::*;
    use rusqlite::params;
    use serde_json::json;

    fn init(db: &Connection) {
        db.execute_batch(
            "CREATE TABLE entries(id TEXT PRIMARY KEY,revision INTEGER NOT NULL,data TEXT NOT NULL);
             CREATE TABLE documents(id TEXT PRIMARY KEY,snapshot BLOB NOT NULL);
             CREATE TABLE document_recovery(ticket INTEGER PRIMARY KEY,entity TEXT NOT NULL,revision INTEGER NOT NULL,original TEXT,snapshot BLOB,reason TEXT,readable INTEGER,pending_revision INTEGER,resolved INTEGER NOT NULL DEFAULT 0);
             CREATE TABLE media(id TEXT PRIMARY KEY,payload BLOB NOT NULL);",
        )
        .unwrap();
    }

    fn journal_row(id: &str, revision: i64, body: String) -> Value {
        json!({
            "id": id,
            "revision": revision,
            "body": body,
            "date": 1700000000.0,
            "title": null,
            "trashed": false,
            "purged": false,
            "deletedAt": null
        })
    }

    fn recovery_case(tombstone: bool, mismatch: bool) -> (Connection, Connection) {
        let source = Connection::open_in_memory().unwrap();
        let migrated = Connection::open_in_memory().unwrap();
        init(&source);
        init(&migrated);

        let old = journal_row("prior", 7, "Prior record".into());
        let migrated_old = expected_migrated_row(Domain::Journal, &old).unwrap();
        source
            .execute(
                "INSERT INTO entries VALUES(?1,?2,?3)",
                params!["prior", 7, old.to_string()],
            )
            .unwrap();
        migrated
            .execute(
                "INSERT INTO entries VALUES(?1,?2,?3)",
                params!["prior", 7, migrated_old.to_string()],
            )
            .unwrap();

        let mut original = journal_row("restored", 114, "Recovered asset".into());
        let payload = [b"HARU-FILE\x01Journal\0".as_slice(), b"proof-bytes"].concat();
        let media_id = haru_replica::key(&payload);
        original["body"] = json!(format!("Recovered [asset](haru-file:{media_id})"));
        original["trashed"] = json!(tombstone);
        original["deletedAt"] = if tombstone {
            json!(1700000000_i64)
        } else {
            Value::Null
        };
        let semantic =
            haru_model::editor_v3::DocumentV3::new(vec![haru_model::editor_v3::Node::paragraph(
                "p-restored",
                original["body"].as_str().unwrap(),
            )]);
        original["richVersion"] = json!(3);
        original["richDocumentV3"] = serde_json::to_value(&semantic).unwrap();
        let mut replica_row = original.clone();
        if mismatch {
            replica_row["date"] = json!(1700001000.0);
        }
        let replica = haru_replica::Document::restore(None).unwrap();
        let change = replica.edit(Domain::Journal, &replica_row, 42).unwrap();
        let head = replica.project(Domain::Journal, "restored", 114).unwrap();
        let stored = head.clone();
        source
            .execute(
                "INSERT INTO documents VALUES(?1,?2)",
                params!["restored", change.snapshot],
            )
            .unwrap();
        migrated
            .execute(
                "INSERT INTO document_recovery(ticket,entity,revision,original,snapshot,reason,readable,pending_revision,resolved) VALUES(1,?1,114,?2,?3,'test',0,NULL,1)",
                params!["restored", original.to_string(), change.snapshot],
            )
            .unwrap();
        source
            .execute(
                "INSERT INTO document_recovery(ticket,entity,revision,original,snapshot,reason,readable,pending_revision,resolved) VALUES(1,?1,114,?2,?3,'test',0,NULL,0)",
                params!["restored", original.to_string(), change.snapshot],
            )
            .unwrap();
        migrated
            .execute(
                "INSERT INTO documents VALUES(?1,?2)",
                params!["restored", change.snapshot],
            )
            .unwrap();
        migrated
            .execute(
                "INSERT INTO entries VALUES(?1,114,?2)",
                params!["restored", stored.to_string()],
            )
            .unwrap();
        for db in [&source, &migrated] {
            db.execute(
                "INSERT INTO media VALUES(?1,?2)",
                params![media_id, payload],
            )
            .unwrap();
        }
        (source, migrated)
    }

    #[test]
    fn proves_single_lossless_recovery_and_existing_media_reference() {
        let (source, migrated) = recovery_case(false, false);
        let evidence = prove(&source, &migrated, Domain::Journal).unwrap();
        assert_eq!(evidence.prior_rows, 1);
        assert_eq!(evidence.preserved_prior_rows, 1);
        assert_eq!(evidence.added_rows, 1);
        assert_eq!(evidence.added_revision_sum, 114);
        assert_eq!(evidence.recovery_ticket_proofs, 1);
        assert_eq!(evidence.attachment_references_proven, 1);
        assert_eq!(evidence.tombstone_conflicts, 0);
    }

    #[test]
    fn refuses_tombstone_or_replica_conflict_as_recovery_proof() {
        let (source, migrated) = recovery_case(true, false);
        assert!(prove(&source, &migrated, Domain::Journal).is_err());
        let (source, migrated) = recovery_case(false, true);
        assert!(prove(&source, &migrated, Domain::Journal).is_err());
    }
}
