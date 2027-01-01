//! Explicit versioned data migrations executed before reconciliation.
//! Historical format upgrades happen here instead of falling into manual recovery.
use haru_model::{rich::compat, Domain, Result};
use rusqlite::{params, OptionalExtension, Transaction};
use serde_json::Value;

/// Returns a static, content-free category for a preserved V2 row that could
/// not be promoted. This is used only by the private dry-run summary.
pub(crate) fn promotion_failure_categories(domain: Domain, raw: &str) -> Vec<&'static str> {
    let Ok(mut row) = serde_json::from_str::<Value>(raw) else {
        return vec!["invalidOriginalJson"];
    };
    if haru_model::validate(domain, &row).is_err() {
        return vec!["invalidOriginalRow"];
    }
    if row.get("richVersion").is_none() {
        if row.get("richBlocks").is_some() || row.get("richRuns").is_some() {
            return vec!["unversionedRichContent"];
        }
        haru_model::rich::set_runs(&mut row, Vec::new());
    }
    let Ok(original_runs) = haru_model::rich::runs(&row) else {
        return vec!["sourceRunsInvalid"];
    };
    let doc = match haru_model::editor_v3::migrate_from_v2(&row["richBlocks"]) {
        Ok(doc) => doc,
        Err(error) => {
            let mut categories = v2_rejection_category(&error.to_string());
            categories.extend(v2_structure_categories(&row));
            return categories;
        }
    };
    let blocks = match haru_model::editor_v3::v2::project_to_v2(&doc, row["body"].as_str().unwrap_or_default()) {
        Ok(Some(blocks)) => blocks,
        Ok(None) => {
            let mut categories = vec!["unsupportedNativeProjection"];
            categories.extend(haru_model::editor_v3::v2::projection_blockers(&doc));
            return categories;
        }
        Err(error) => return projection_error_categories(&error.to_string()),
    };
    let mut candidate = row.clone();
    candidate["richBlocks"] = blocks;
    candidate["richVersion"] = serde_json::json!(3);
    candidate["richDocumentV3"] = match serde_json::to_value(doc) {
        Ok(doc) => doc,
        Err(_) => return vec!["v3SerializationFailed"],
    };
    let Ok(promoted_runs) = haru_model::rich::runs(&candidate) else {
        return vec!["v3RunProjectionInvalid"];
    };
    if promoted_runs != original_runs {
        let mut categories = vec!["historicalMarksOrObjects"];
        categories.extend(mark_difference_categories(&original_runs, &promoted_runs));
        return categories;
    }
    if haru_model::validate(domain, &candidate).is_err() {
        return vec!["invalidPromotedRow"];
    }
    vec!["promotableButRetained"]
}

fn v2_structure_categories(row: &Value) -> Vec<&'static str> {
    let mut categories = Vec::new();
    let Some(blocks) = row["richBlocks"].as_array() else {
        categories.push("richBlocksNotArray");
        return categories;
    };
    let attachments = row.get("attachments");
    let attachment_map = attachments.and_then(Value::as_object);
    categories.push(match attachments {
        None | Some(Value::Null) => "attachmentMapAbsent",
        Some(Value::Object(_)) => "attachmentMapObject",
        Some(Value::Array(_)) => "attachmentMapArray",
        _ => "attachmentMapOtherShape",
    });
    for block in blocks {
        let kind = block["kind"].as_str().unwrap_or("");
        let objects = block["objects"].as_array();
        if matches!(kind, "media" | "image" | "equation" | "diagram" | "table") {
            categories.push(match objects.map(Vec::len).unwrap_or(0) {
                0 => "standaloneObjectCountZero",
                1 => "standaloneObjectCountOne",
                _ => "standaloneObjectCountMultiple",
            });
            if objects.map(Vec::len) == Some(1) {
                let is_sentinel = block["text"].as_str().is_some_and(|text| {
                    text.strip_suffix('\n').unwrap_or(text) == "\u{fffc}"
                });
                categories.push(if is_sentinel {
                    "standaloneTextIsObjectSentinel"
                } else {
                    "standaloneTextMissingObjectSentinel"
                });
            }
        }
        for object in objects.into_iter().flatten() {
            let text = block["text"].as_str().unwrap_or_default();
            let offset = object["offset"].as_u64().map(|offset| offset as usize);
            categories.push(match offset.and_then(|offset| text.encode_utf16().nth(offset)) {
                None => "objectOffsetOutOfRange",
                Some(0xfffc) => "objectOffsetIsObjectSentinel",
                Some(_) => "objectOffsetNotObjectSentinel",
            });
            match object["kind"].as_str().unwrap_or("") {
                "media" => categories.push("objectKindMedia"),
                "image" => categories.push("objectKindImage"),
                "equation" => categories.push("objectKindEquation"),
                "diagram" => categories.push("objectKindDiagram"),
                "table" => categories.push("objectKindTable"),
                _ => categories.push("objectKindOther"),
            }
            if let Some(reference) = object["attachment"].as_str() {
                let mapped = attachment_map.and_then(|map| map.get(reference));
                categories.push(match mapped {
                    Some(item) if item["key"].as_str().is_some_and(haru_model::markdown::valid_key) => {
                        "attachmentMappingHasValidContentKey"
                    }
                    Some(item) if item["key"].is_string() => "attachmentMappingHasInvalidContentKey",
                    Some(_) => "attachmentMappingMissingContentKey",
                    None if haru_model::markdown::valid_key(reference) => "directContentKeyReference",
                    None => "attachmentMappingMissingReference",
                });
            }
        }
    }
    categories
}

fn v2_rejection_category(error: &str) -> Vec<&'static str> {
    match error {
        "Duplicate or empty block identity" => vec!["duplicateOrEmptyBlockIdentity"],
        "Unknown mark or invalid UTF-16 range" => vec!["invalidMarkRange"],
        "Mark overflow" => vec!["markRangeOverflow"],
        "Invalid list prefix or excessive indentation" => vec!["invalidListPrefix"],
        "Unknown native block" => vec!["unknownBlockKind"],
        "Invalid object identity or position" => vec!["invalidObjectIdentityOrPosition"],
        "Invalid or unsupported embedded object" => vec!["unsupportedEmbeddedObject"],
        "Invalid standalone native object" => vec!["invalidStandaloneObject"],
        "Standalone block must contain exactly one object" => vec!["standaloneObjectCountMismatch"],
        "Standalone object text mismatch" => vec!["standaloneObjectTextMismatch"],
        "Cannot discard objects in code or divider" => vec!["objectInUnsupportedBlock"],
        "Invalid table alignment" => vec!["invalidTableAlignment"],
        "Missing table" => vec!["missingTablePayload"],
        "Missing equation" => vec!["missingEquationPayload"],
        "Missing diagram" => vec!["missingDiagramPayload"],
        "Missing media" => vec!["missingMediaAttachment"],
        "Unsupported object" => vec!["unsupportedObjectKind"],
        error if error.starts_with("Invalid V2 richBlocks:") => vec!["invalidV2BlockShape"],
        _ => vec!["v2SemanticValidationFailed"],
    }
}

#[cfg(test)]
mod promotion_diagnostic_tests {
    use super::v2_rejection_category;

    #[test]
    fn v2_rejections_have_content_free_specific_categories() {
        assert_eq!(
            v2_rejection_category("Unknown mark or invalid UTF-16 range"),
            ["invalidMarkRange"]
        );
        assert_eq!(
            v2_rejection_category("Invalid object identity or position"),
            ["invalidObjectIdentityOrPosition"]
        );
        assert_eq!(
            v2_rejection_category("Standalone object text mismatch"),
            ["standaloneObjectTextMismatch"]
        );
        assert_eq!(
            v2_rejection_category("Invalid V2 richBlocks: missing field `id`"),
            ["invalidV2BlockShape"]
        );
    }
}

fn projection_error_categories(error: &str) -> Vec<&'static str> {
    match error {
        "V3 semantic document does not match body" => vec!["semanticBodyMismatch"],
        "V3 native projection does not match body" => vec!["nativeBodyMismatch"],
        "Unsupported native document projection" => vec!["unsupportedNativeProjection"],
        _ => vec!["nativeProjectionRejected"],
    }
}

fn mark_difference_categories(
    before: &[haru_model::rich::Run],
    after: &[haru_model::rich::Run],
) -> Vec<&'static str> {
    let mark_category = |kind: &str| match kind {
        "bold" => "markAffected:bold",
        "italic" => "markAffected:italic",
        "strike" => "markAffected:strike",
        "code" => "markAffected:code",
        "url" => "markAffected:url",
        "highlight" => "markAffected:highlight",
        "underline" => "markAffected:underline",
        "heading" => "markAffected:heading",
        "quote" => "markAffected:quote",
        "fence" => "markAffected:fence",
        "math" => "markAffected:math",
        "footnote" => "markAffected:footnote",
        "term" => "markAffected:term",
        "definition" => "markAffected:definition",
        "image" => "markAffected:image",
        "wiki" => "markAffected:wiki",
        "title" => "markAffected:title",
        "headingAttrs" => "markAffected:headingAttrs",
        "rule" => "markAffected:rule",
        "tableHeader" => "markAffected:tableHeader",
        "tableRow" => "markAffected:tableRow",
        "html" => "markAffected:html",
        "payload" => "markAffected:payload",
        "blockId" => "markAffected:blockId",
        "objectId" => "markAffected:objectId",
        _ => "markAffected:unknown",
    };
    let object_kind = |kind: &str| matches!(kind, "payload" | "objectId");
    let before_objects: Vec<_> = before.iter().filter(|run| object_kind(&run.kind)).collect();
    let after_objects: Vec<_> = after.iter().filter(|run| object_kind(&run.kind)).collect();
    let before_marks: Vec<_> = before.iter().filter(|run| !object_kind(&run.kind)).collect();
    let after_marks: Vec<_> = after.iter().filter(|run| !object_kind(&run.kind)).collect();
    let mut result = Vec::new();

    if before_marks.len() != after_marks.len() {
        result.push("markCountChanged");
    }
    for kind in haru_model::rich::KINDS {
        let left: Vec<_> = before_marks.iter().filter(|run| run.kind == kind).collect();
        let right: Vec<_> = after_marks.iter().filter(|run| run.kind == kind).collect();
        if left.len() != right.len() {
            result.push("markTypeOrCountChanged");
            result.push(mark_category(kind));
            continue;
        }
        for (left, right) in left.iter().zip(right.iter()) {
            if left.start != right.start {
                result.push("markOffsetChanged");
                result.push(mark_category(kind));
            } else if left.length != right.length {
                result.push("markLengthChanged");
                result.push(mark_category(kind));
            } else if left.value != right.value {
                result.push("markValueChanged");
                result.push(mark_category(kind));
            }
        }
    }
    if before_objects.len() != after_objects.len() {
        result.push("objectCountChanged");
    }
    for kind in ["payload", "objectId"] {
        let left: Vec<_> = before_objects.iter().filter(|run| run.kind == kind).collect();
        let right: Vec<_> = after_objects.iter().filter(|run| run.kind == kind).collect();
        if left.len() != right.len() {
            result.push("objectKindOrCountChanged");
            continue;
        }
        for (left, right) in left.iter().zip(right.iter()) {
            if left.start != right.start {
                result.push("objectOffsetChanged");
            } else if left.length != right.length {
                result.push("objectLengthChanged");
            } else if left.value != right.value {
                result.push(if kind == "objectId" {
                    "objectIdentityChanged"
                } else {
                    "objectPayloadChanged"
                });
            }
        }
    }
    result.sort_unstable();
    result.dedup();
    if result.is_empty() {
        result.push("markOrObjectCanonicalizationChanged");
    }
    result
}

/// Migrates any materialized V1 rich-document rows (`richVersion == 1` or `richRuns`)
/// to canonical V2 block representation in place, preserving entity UUID, revision,
/// modified timestamp, hierarchy, links, attachments, and workflow state.
///
/// Rows that fail decoding or validation are skipped here so reconciliation can
/// isolate only the damaged record without blocking healthy documents.
pub(crate) fn migrate_v1_rows(tx: &Transaction, domain: Domain, table: &str) -> Result<usize> {
    if !tx.table_exists(None, table)? {
        return Ok(0);
    }
    let mut query = tx.prepare(&format!(
        "SELECT id, data FROM {table}
         WHERE json_extract(data, '$.richVersion') = 1
            OR json_extract(data, '$.richRuns') IS NOT NULL"
    ))?;
    let candidates: Vec<(String, String)> = query
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(query);

    let mut migrated_count = 0;
    for (id, raw) in candidates {
        let Ok(row) = serde_json::from_str::<Value>(&raw) else {
            continue;
        };
        if !compat::is_v1(&row) {
            continue;
        }
        let Ok(migrated) = compat::migrate_v1(&row) else {
            continue;
        };
        if haru_model::validate(domain, &migrated).is_err() {
            continue;
        }
        tx.execute(
            &format!("UPDATE {table} SET data=? WHERE id=?"),
            params![migrated.to_string(), id],
        )?;
        migrated_count += 1;
    }
    Ok(migrated_count)
}

/// Promotes losslessly representable materialized V2 documents during the
/// schema cutover. Unsupported rows remain unchanged as historical V2 content.
pub(crate) fn migrate_v2_rows(
    tx: &Transaction,
    domain: Domain,
    table: &str,
    peer: u64,
) -> Result<usize> {
    migrate_v2_rows_selected(tx, domain, table, peer, None)
}

/// Promotes V2 rows materialized by a single reconciliation pass. The caller
/// supplies only IDs absent before that pass, avoiding unrelated retries.
pub(crate) fn migrate_materialized_v2_rows(
    tx: &Transaction,
    domain: Domain,
    table: &str,
    peer: u64,
    materialized_ids: &[String],
) -> Result<usize> {
    let ids = materialized_ids.iter().map(String::as_str).collect::<std::collections::HashSet<_>>();
    migrate_v2_rows_selected(tx, domain, table, peer, Some(&ids))
}

fn migrate_v2_rows_selected(
    tx: &Transaction,
    domain: Domain,
    table: &str,
    peer: u64,
    only_ids: Option<&std::collections::HashSet<&str>>,
) -> Result<usize> {
    if !tx.table_exists(None, table)? || !tx.table_exists(None, "documents")? {
        return Ok(0);
    }
    let mut query = tx.prepare(&format!(
        "SELECT id, revision, data FROM {table}
         WHERE (json_extract(data, '$.richVersion') = 2
                OR (json_extract(data, '$.richVersion') IS NULL
                    AND json_type(data, '$.richBlocks') IS NULL
                    AND json_type(data, '$.richRuns') IS NULL))
           AND json_type(data, '$.kind') IS NULL"
    ))?;
    let candidates: Vec<(String, i64, String)> = query
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(query);

    let mut migrated = 0;
    for (id, revision, raw) in candidates {
        if only_ids.is_some_and(|ids| !ids.contains(id.as_str())) {
            continue;
        }
        if crate::reconciliation::paused(tx, &id)? {
            continue;
        }
        let mut row = serde_json::from_str::<Value>(&raw).ok();
        let upgraded = row.as_mut().is_some_and(|row| {
            row["id"] == id
                && row["revision"] == revision
                && haru_model::rich::upgrade_document(row).is_ok()
                && haru_model::validate(domain, row).is_ok()
        });
        if !upgraded {
            let snapshot: Option<Vec<u8>> = tx
                .query_row("SELECT snapshot FROM documents WHERE id=?", [&id], |r| {
                    r.get(0)
                })
                .optional()?;
            let pending_revision: Option<i64> = tx
                .query_row("SELECT revision FROM pending WHERE id=?", [&id], |r| {
                    r.get(0)
                })
                .optional()?;
            let local_valid = serde_json::from_str::<Value>(&raw).is_ok_and(|row| {
                row["id"] == id
                    && row["revision"] == revision
                    && haru_model::validate(domain, &row).is_ok()
            });
            let replica_valid = snapshot
                .as_deref()
                .is_some_and(|bytes| haru_replica::Document::restore(Some(bytes)).is_ok());
            let readable = local_valid && replica_valid;
            tx.execute(
                "INSERT INTO document_recovery(entity,revision,original,snapshot,reason,readable,pending_revision,resolved,reason_code,state)
                 VALUES(?,?,?,?,?,?,?,0,?,?)",
                params![
                    id,
                    revision,
                    raw,
                    snapshot,
                    "This historical document cannot be promoted without changing its content.",
                    readable,
                    pending_revision,
                    if readable { "unsupportedLegacyFormat" } else { "invalidLocalRecord" },
                    if readable { "awaitingUpgrade" } else { "needsReview" },
                ],
            )?;
            continue;
        }
        let row = row.expect("validated migration row");
        let snapshot: Option<Vec<u8>> = tx
            .query_row("SELECT snapshot FROM documents WHERE id=?", [&id], |r| {
                r.get(0)
            })
            .optional()?;
        if snapshot
            .as_deref()
            .is_some_and(|bytes| haru_replica::Document::restore(Some(bytes)).is_err())
        {
            continue;
        }
        crate::replication::local(tx, domain, peer, &id, &row)?;
        tx.execute(
            &format!("UPDATE {table} SET data=? WHERE id=? AND revision=?"),
            params![row.to_string(), id, revision],
        )?;
        crate::search::update(tx, &row)?;
        migrated += 1;
    }
    Ok(migrated)
}

/// Retry rows that were preserved for a newer promoter. Require the live row
/// to match the saved bytes and the replica head to match that exact revision
/// before publishing a V3 representation.
pub(crate) fn retry_awaiting_v2_rows(
    tx: &Transaction,
    domain: Domain,
    table: &str,
    peer: u64,
) -> Result<usize> {
    if !tx.table_exists(None, "document_recovery")? || !tx.table_exists(None, "documents")? {
        return Ok(0);
    }
    let mut query = tx.prepare(
        "SELECT ticket,entity,revision,original,snapshot
         FROM document_recovery
         WHERE resolved<>1 AND readable=1
           AND reason_code='unsupportedLegacyFormat' AND state='awaitingUpgrade'
           AND original IS NOT NULL AND snapshot IS NOT NULL",
    )?;
    let candidates: Vec<(i64, String, i64, String, Vec<u8>)> = query
        .query_map([], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })?
        .collect::<rusqlite::Result<_>>()?;
    drop(query);

    let mut retried = 0;
    for (ticket, id, revision, original, snapshot) in candidates {
        let current: Option<(i64, String)> = tx
            .query_row(
                &format!("SELECT revision,data FROM {table} WHERE id=?"),
                [&id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        let Some((current_revision, raw)) = current else {
            continue;
        };
        if current_revision != revision || raw != original {
            continue;
        }
        let Ok(mut row) = serde_json::from_str::<Value>(&original) else {
            continue;
        };
        if row["id"] != id
            || row["revision"] != revision
            || haru_model::validate(domain, &row).is_err()
        {
            continue;
        }
        let Ok(replica) = haru_replica::Document::restore(Some(&snapshot)) else {
            continue;
        };
        let Ok(head) = replica.project(domain, &id, revision) else {
            continue;
        };
        if crate::reconciliation::compare(&row, &head).is_err()
            || haru_model::rich::upgrade_document(&mut row).is_err()
            || haru_model::validate(domain, &row).is_err()
        {
            continue;
        }

        // Resolve only inside this transaction. Any later failure rolls the
        // ticket update back with the row and replica changes.
        tx.execute(
            "UPDATE document_recovery SET resolved=1,state='resolved'
             WHERE ticket=? AND resolved<>1 AND original=?",
            params![ticket, original],
        )?;
        crate::replication::local(tx, domain, peer, &id, &row)?;
        let changed = tx.execute(
            &format!("UPDATE {table} SET data=? WHERE id=? AND revision=? AND data=?"),
            params![row.to_string(), id, revision, original],
        )?;
        if changed != 1 {
            return Err("Preserved document changed during legacy retry".into());
        }
        crate::search::update(tx, &row)?;
        retried += 1;
    }
    Ok(retried)
}

/// Reprocesses previously quarantined inbound packets in `inbox` (`error IS NOT NULL`)
/// after compatibility decoders (such as format-10 V1 packets) become available.
pub(crate) fn reprocess_quarantined_packets(
    tx: &Transaction,
    domain: Domain,
    table: &str,
    peer: u64,
) -> Result<usize> {
    if !tx.table_exists(None, "inbox")? {
        return Ok(0);
    }
    let mut query =
        tx.prepare("SELECT record, payload FROM inbox WHERE error IS NOT NULL ORDER BY rowid")?;
    let rows: Vec<(String, Vec<u8>)> = query
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(query);

    let mut recovered_entities = Vec::new();
    for (record, payload) in rows {
        let Ok((id, _)) = haru_replica::unpack(domain, &record, &payload) else {
            continue;
        };
        tx.execute(
            "UPDATE inbox SET entity=?, error=NULL WHERE record=?",
            params![id, record],
        )?;
        if !recovered_entities.contains(&id) {
            recovered_entities.push(id);
        }
    }

    let mut applied = 0;
    for id in recovered_entities {
        if crate::reconciliation::paused(tx, &id)? {
            continue;
        }
        tx.execute_batch("SAVEPOINT reprocess_packet")?;
        match crate::replication::apply_inbound(tx, domain, table, &id, peer) {
            Ok(changed) => {
                tx.execute_batch("RELEASE reprocess_packet")?;
                if changed {
                    applied += 1;
                }
            }
            Err(error) => {
                tx.execute_batch("ROLLBACK TO reprocess_packet; RELEASE reprocess_packet")?;
                tx.execute(
                    "UPDATE inbox SET error=? WHERE entity=? AND error IS NULL",
                    params![error.to_string(), id],
                )?;
            }
        }
    }
    Ok(applied)
}
