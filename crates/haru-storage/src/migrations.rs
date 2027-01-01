//! Explicit versioned data migrations executed before reconciliation.
//! Historical format upgrades happen here instead of falling into manual recovery.
use haru_model::{rich::compat, Domain, Result};
use rusqlite::{params, Transaction};
use serde_json::Value;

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

/// Reprocesses previously quarantined inbound packets in `inbox` (`error IS NOT NULL`)
/// after compatibility decoders (such as format-10 V1 packets) become available.
pub(crate) fn reprocess_quarantined_packets(
    tx: &Transaction,
    domain: Domain,
    table: &str,
    allow_v3: bool,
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
        match crate::replication::apply_with_v3(tx, domain, table, &id, allow_v3) {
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
