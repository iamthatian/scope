//! File references live in Loro text. Immutable bytes use domain-specific
//! content addresses and the same idempotent outbox as document updates.
use crate::Store;
use haru_model::{Domain, Result};
use haru_replica::{decode, encode, key};
use rusqlite::{params, Transaction};
use serde_json::{json, Value};
use std::collections::BTreeSet;

const MAGIC: &[u8] = b"HARU-FILE\x01";
use haru_text::MAX_FILE_BYTES as LIMIT;
fn header(d: Domain) -> Vec<u8> {
    [MAGIC, d.name().as_bytes(), &[0]].concat()
}
fn packet(d: Domain, body: &[u8]) -> Result<Vec<u8>> {
    if body.len() > LIMIT {
        return Err("File exceeds 32 MiB".into());
    }
    let mut bytes = header(d);
    bytes.extend_from_slice(body);
    Ok(bytes)
}
pub fn file_key(d: Domain, body: &[u8]) -> Result<String> {
    Ok(key(&packet(d, body)?))
}
pub(crate) use haru_model::markdown::valid_key;

// Keep conservative retention for raw attachments, including incomplete edits.
pub(crate) fn references(body: &str) -> impl Iterator<Item = &str> {
    body.split("](haru-file:").skip(1).filter_map(|part| {
        let id = part.get(..67)?;
        (part.as_bytes().get(67) == Some(&b')') && valid_key(id)).then_some(id)
    })
}
pub fn row_references(row: &Value) -> impl Iterator<Item = &str> {
    references(row["body"].as_str().unwrap_or(""))
        .chain(haru_model::attachments::blob_keys(row))
        .chain(
            row["board"]
                .as_object()
                .into_iter()
                .flat_map(|m| m.values())
                .filter_map(|card| card["image"].as_str()),
        )
}
pub(crate) fn write(
    tx: &Transaction,
    d: Domain,
    rows: &[Value],
    media: &Value,
    import: bool,
) -> Result<()> {
    if !import && media.is_null() {
        return Ok(());
    }
    let refs = rows
        .iter()
        .flat_map(row_references)
        .collect::<BTreeSet<_>>();
    if let Some(files) = media.as_object() {
        for (id, value) in files {
            if !refs.contains(id.as_str()) {
                return Err("Unreferenced file".into());
            }
            let bytes = packet(d, &decode(value.as_str().ok_or("Invalid file")?)?)?;
            if key(&bytes) != *id {
                return Err("Attachment digest mismatch".into());
            }
            if tx.execute(
                "INSERT OR IGNORE INTO media VALUES(?,?)",
                params![id, bytes],
            )? != 0
            {
                tx.execute(
                    "INSERT OR IGNORE INTO outbound VALUES(?,?,?)",
                    params![id, format!("file:{id}"), bytes],
                )?;
                tx.execute("INSERT OR IGNORE INTO received VALUES(?)", [id])?;
            }
        }
    }
    if import {
        for id in refs {
            if !tx.query_row("SELECT EXISTS(SELECT 1 FROM media WHERE id=?)", [id], |r| {
                r.get::<_, bool>(0)
            })? {
                return Err("Archive is missing an attachment".into());
            }
        }
    }
    Ok(())
}
pub(crate) fn receive(tx: &Transaction, d: Domain, id: &str, bytes: &[u8]) -> Result<bool> {
    if !bytes.starts_with(MAGIC) {
        return Ok(false);
    }
    let prefix = header(d);
    if !bytes.starts_with(&prefix) || bytes.len() > prefix.len() + LIMIT || key(bytes) != id {
        return Err("Invalid attachment packet".into());
    }
    tx.execute(
        "INSERT OR IGNORE INTO media VALUES(?,?)",
        params![id, bytes],
    )?;
    tx.execute("INSERT OR IGNORE INTO received VALUES(?)", [id])?;
    tx.execute("DELETE FROM inbox WHERE record=?", [id])?;
    tx.execute("UPDATE transport SET generation=generation+1", [])?;
    Ok(true)
}
impl Store {
    pub fn file(&self, id: &str) -> Result<String> {
        let bytes: Vec<u8> = self
            .db
            .query_row("SELECT payload FROM media WHERE id=?", [id], |r| r.get(0))
            .map_err(|_| "Attachment unavailable. Check sync and retry.")?;
        if key(&bytes) != id {
            return Err("Damaged attachment".into());
        }
        Ok(encode(
            bytes
                .strip_prefix(header(self.domain).as_slice())
                .ok_or("Wrong attachment domain")?,
        ))
    }
    pub fn export_files(&self, bodies: &[Value]) -> Result<Value> {
        let mut files = json!({});
        for body in bodies {
            let refs: Vec<_> = if body.is_object() {
                row_references(body).collect()
            } else {
                references(body.as_str().ok_or("Invalid body")?).collect()
            };
            for id in refs {
                if files.get(id).is_none() {
                    files[id] = json!(self.file(id)?)
                }
            }
        }
        Ok(files)
    }
}
pub fn decode_input(encoded: &str) -> Result<Vec<u8>> {
    decode(encoded)
}
