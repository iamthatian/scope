//! UUIDs stay authoritative. Numbers belong to the issuing project even after a move.
use crate::Store;
use haru_model::{field, organization::effective_project, Domain, Result};
use rusqlite::{params, OptionalExtension, Transaction};
use serde_json::{json, Value};
use std::collections::{BTreeSet, HashMap, HashSet};

const LEGACY_SYNC_MIN: i64 = 1_000_000;
const LEGACY_SYNC_MAX: i64 = 10_000_000;

fn prefixes(project: &Value) -> impl Iterator<Item = &str> {
    project["identifierPrefixes"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
}

fn enabled(project: &Value) -> bool {
    project["identifiersDisabled"] != true && prefixes(project).next().is_some()
}

fn effective_namespace<'a>(
    groups: &'a HashMap<String, Value>,
    project_id: &'a str,
) -> Option<&'a str> {
    let (ns, project) = effective_project(groups, project_id, "identifiers")?;
    enabled(project).then_some(ns)
}

fn projects(tx: &Transaction) -> Result<HashMap<String, Value>> {
    let mut q = tx.prepare(
        "SELECT id,data FROM tasks WHERE (id GLOB 'group:*' OR id GLOB 'legacy:*') AND json_extract(data,'$.kind')='project'",
    )?;
    let mut groups = HashMap::new();
    for pair in q.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
        let (id, data) = pair?;
        groups.insert(id, serde_json::from_str(&data)?);
    }
    Ok(groups)
}

// One-time schema migration: renumber legacy 7-digit sync-generated task IDs
// (1_000_000..10_000_000) sequentially starting from 1 per namespace.
pub(crate) fn migrate_sequential(tx: &Transaction, peer: u64) -> Result<()> {
    let mut q = tx.prepare(
        "SELECT id, data FROM tasks
         WHERE json_extract(data,'$.kind') IS NULL
           AND json_extract(data,'$.purged') IS NOT 1
           AND json_extract(data,'$.taskReference.number') >= ?
           AND json_extract(data,'$.taskReference.number') < ?
         ORDER BY coalesce(json_extract(data,'$.created'), 0), rowid, id",
    )?;
    let mut by_ns: HashMap<String, Vec<(String, Value)>> = HashMap::new();
    for item in q.query_map(params![LEGACY_SYNC_MIN, LEGACY_SYNC_MAX], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
    })? {
        let (id, data) = item?;
        let row: Value = serde_json::from_str(&data)?;
        if let Some(ns) = row["taskReference"]["namespace"].as_str() {
            by_ns.entry(ns.to_owned()).or_default().push((id, row));
        }
    }
    drop(q);

    for (ns, tasks) in by_ns {
        let mut used_q = tx.prepare(
            "SELECT json_extract(data,'$.taskReference.number') FROM tasks
             WHERE json_extract(data,'$.taskReference.namespace')=?
               AND json_extract(data,'$.taskReference.number') < ?",
        )?;
        let mut used: HashSet<i64> = used_q
            .query_map(params![&ns, LEGACY_SYNC_MIN], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        drop(used_q);

        if let Some(proj_data) = tx
            .query_row("SELECT data FROM tasks WHERE id=?", [&ns], |r| {
                r.get::<_, String>(0)
            })
            .optional()?
        {
            let proj: Value = serde_json::from_str(&proj_data)?;
            used.extend(
                proj["retiredTaskNumbers"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_i64)
                    .filter(|&n| n < LEGACY_SYNC_MIN),
            );
        }

        let mut cursor = used.iter().copied().max().unwrap_or(0);
        for (id, mut row) in tasks {
            loop {
                cursor = cursor.checked_add(1).ok_or("Task number exhausted")?;
                if used.insert(cursor) {
                    break;
                }
            }
            row["taskReference"]["number"] = json!(cursor);
            let rev = row["revision"]
                .as_i64()
                .and_then(|v| v.checked_add(1))
                .ok_or("Invalid revision")?;
            row["revision"] = json!(rev);
            let encoded = serde_json::to_string(&row)?;
            tx.execute(
                "UPDATE tasks SET revision=?, data=? WHERE id=?",
                params![rev, encoded, &id],
            )?;
            crate::replication::local(tx, Domain::Tasks, peer, &id, &row)?;
        }
    }

    // Clean any legacy 7-digit retired numbers from project documents.
    let mut pq = tx.prepare(
        "SELECT id, data FROM tasks
         WHERE (id GLOB 'group:*' OR id GLOB 'legacy:*')
           AND json_type(data,'$.retiredTaskNumbers')='array'",
    )?;
    let proj_rows: Vec<(String, String)> = pq
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<_>>()?;
    drop(pq);
    for (id, data) in proj_rows {
        let mut proj: Value = serde_json::from_str(&data)?;
        let Some(arr) = proj["retiredTaskNumbers"].as_array() else {
            continue;
        };
        if !arr.iter().any(|v| {
            v.as_i64()
                .is_some_and(|n| (LEGACY_SYNC_MIN..LEGACY_SYNC_MAX).contains(&n))
        }) {
            continue;
        }
        let cleaned: BTreeSet<i64> = arr
            .iter()
            .filter_map(Value::as_i64)
            .filter(|n| !(LEGACY_SYNC_MIN..LEGACY_SYNC_MAX).contains(n))
            .collect();
        if cleaned.is_empty() {
            proj.as_object_mut().unwrap().remove("retiredTaskNumbers");
        } else {
            proj["retiredTaskNumbers"] = json!(cleaned);
        }
        let rev = proj["revision"]
            .as_i64()
            .and_then(|v| v.checked_add(1))
            .ok_or("Invalid revision")?;
        proj["revision"] = json!(rev);
        let encoded = serde_json::to_string(&proj)?;
        tx.execute(
            "UPDATE tasks SET revision=?, data=? WHERE id=?",
            params![rev, encoded, &id],
        )?;
        crate::replication::local(tx, Domain::Tasks, peer, &id, &proj)?;
    }

    Ok(())
}

// Run under the same immediate transaction as the task writes. Tombstones
// participate in allocation, including tasks moved out of this project.
pub(crate) fn prepare<'a>(
    tx: &Transaction,
    input: &'a [Value],
    importing: bool,
) -> Result<std::borrow::Cow<'a, [Value]>> {
    let mut groups = projects(tx)?;
    let any_existing_prefixes = groups.values().any(|g| g["identifierPrefixes"].is_array());
    if !any_existing_prefixes
        && input.iter().all(|r| {
            r["identifierPrefixes"].is_null()
                && r["taskReference"].is_null()
                && r["inheritSettings"].is_null()
        })
    {
        return Ok(std::borrow::Cow::Borrowed(input));
    }
    let before_groups = groups.clone();
    let mut rows = input.to_vec();
    for group in rows.iter_mut().filter(|r| r["kind"] == "project") {
        let id = field(group, "id")?.to_owned();
        let old = before_groups.get(&id);
        if let Some(previous) = old {
            if previous["identifierPrefixes"].is_array() || group["identifierPrefixes"].is_array() {
                let mut names: Vec<String> = prefixes(group).take(1).map(str::to_owned).collect();
                for name in prefixes(previous) {
                    if !names.iter().any(|n| n == name) {
                        names.push(name.into());
                    }
                }
                if !names.is_empty() {
                    group["identifierPrefixes"] = json!(names);
                }
            }
            if previous["retiredTaskNumbers"].is_array() {
                let mut reserved: BTreeSet<i64> = previous["retiredTaskNumbers"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_i64)
                    .collect();
                reserved.extend(
                    group["retiredTaskNumbers"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .filter_map(Value::as_i64),
                );
                group["retiredTaskNumbers"] = json!(reserved);
            }
        }
        // Check new claims only. A conflicting alias received from an offline
        // peer must not prevent renaming the project to resolve the conflict.
        if !importing
            && prefixes(group).next().is_some()
            && prefixes(group).any(|name| {
                !old.is_some_and(|g| prefixes(g).any(|p| p == name))
                    && groups
                        .iter()
                        .any(|(key, g)| key != &id && prefixes(g).any(|p| p == name))
            })
        {
            return Err("That task prefix is already reserved by another list".into());
        }
        groups.insert(id, group.clone());
    }
    let mut backfill = Vec::new();
    if !importing {
        for id in groups.keys() {
            if effective_namespace(&groups, id).is_some()
                && effective_namespace(&before_groups, id).is_none()
            {
                backfill.push(id.clone());
            }
        }
    }
    if !backfill.is_empty() {
        backfill.sort();
        let supplied: HashSet<_> = input.iter().filter_map(|r| r["id"].as_str()).collect();
        let mut q = tx.prepare(
            "SELECT id,data FROM tasks
             WHERE coalesce(json_extract(data,'$.collectionID'),'legacy:' || json_extract(data,'$.project'))=?
               AND json_extract(data,'$.taskReference') IS NULL
               AND json_extract(data,'$.purged') IS NOT 1 ORDER BY rowid",
        )?;
        for project in backfill {
            let mut items = q.query([project])?;
            while let Some(item) = items.next()? {
                if supplied.contains(item.get::<_, String>(0)?.as_str()) {
                    continue;
                }
                let mut row: Value = serde_json::from_str(&item.get::<_, String>(1)?)?;
                row["revision"] = json!(row["revision"]
                    .as_i64()
                    .and_then(|v| v.checked_add(1))
                    .ok_or("Invalid revision")?);
                rows.push(row);
            }
        }
    }
    let mut allocated: HashMap<String, HashSet<i64>> = HashMap::new();
    let mut next: HashMap<String, i64> = HashMap::new();
    // An archive may contain numbered and unnumbered tasks in either order.
    let mut restored: HashMap<&str, Vec<i64>> = HashMap::new();
    if importing {
        for reference in input.iter().map(|row| &row["taskReference"]) {
            if let (Some(namespace), Some(number)) = (
                reference["namespace"].as_str(),
                reference["number"].as_i64(),
            ) {
                restored.entry(namespace).or_default().push(number);
            }
        }
    }
    for row in rows.iter_mut().filter(|r| r.get("kind").is_none()) {
        let id = field(row, "id")?.to_owned();
        if !importing && row["revision"] != 1 {
            let saved: Option<String> = tx
                .prepare_cached(
                    "SELECT json_extract(data,'$.taskReference') FROM tasks WHERE id=?",
                )?
                .query_row([&id], |r| r.get(0))
                .optional()?
                .flatten();
            if let Some(saved) = saved {
                row["taskReference"] = serde_json::from_str(&saved)?;
                continue;
            }
        }
        if !importing {
            if let Some(obj) = row.as_object_mut() {
                obj.remove("taskReference");
            }
        }
        if row["purged"] == true || !row["taskReference"].is_null() {
            continue;
        }
        let legacy = format!("legacy:{}", row["project"].as_str().unwrap_or_default());
        let project = row["collectionID"].as_str().unwrap_or(&legacy);
        let Some(namespace) = effective_namespace(&groups, project) else {
            continue;
        };
        if !allocated.contains_key(namespace) {
            let mut q = tx.prepare(
                "SELECT json_extract(data,'$.taskReference.number') FROM tasks
                 WHERE json_extract(data,'$.taskReference.namespace')=?",
            )?;
            let mut used: HashSet<i64> = q
                .query_map([namespace], |r| r.get(0))?
                .collect::<rusqlite::Result<_>>()?;
            used.extend(restored.remove(namespace).unwrap_or_default());
            used.extend(
                groups[namespace]["retiredTaskNumbers"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_i64),
            );
            next.insert(namespace.into(), used.iter().copied().max().unwrap_or(0));
            allocated.insert(namespace.into(), used);
        }
        let used = allocated.get_mut(namespace).unwrap();
        let cursor = next.get_mut(namespace).unwrap();
        loop {
            *cursor = cursor.checked_add(1).ok_or("Task number exhausted")?;
            if used.insert(*cursor) {
                break;
            }
        }
        row["taskReference"] = json!({"namespace":namespace,"number":*cursor});
    }
    Ok(std::borrow::Cow::Owned(rows))
}

impl Store {
    pub(crate) fn reference_matches(&self, text: &str) -> Result<Vec<String>> {
        if self.domain != Domain::Tasks {
            return Ok(vec![]);
        }
        let Some((prefix, suffix)) = text.trim().split_once('-') else {
            return Ok(vec![]);
        };
        let Ok(number) = suffix.parse::<i64>() else {
            return Ok(vec![]);
        };
        if number <= 0
            || number.to_string() != suffix
            || !haru_model::organization::valid_prefix(&prefix.to_ascii_uppercase())
        {
            return Ok(vec![]);
        }
        let mut q=self.db.prepare("SELECT t.id FROM tasks t JOIN tasks p ON p.id=json_extract(t.data,'$.taskReference.namespace')
            WHERE json_extract(t.data,'$.taskReference.number')=? AND json_extract(t.data,'$.purged') IS NOT 1
            AND EXISTS(SELECT 1 FROM json_each(p.data,'$.identifierPrefixes') WHERE value=? COLLATE NOCASE)")?;
        let ids = q
            .query_map(params![number, prefix], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(ids)
    }

    pub fn resolve_task(&self, text: &str) -> Result<String> {
        match self.reference_matches(text)?.as_slice() {
            [] => Ok(text.to_owned()),
            [id] => Ok(id.clone()),
            _ => Err("Ambiguous task identifier. Use the task UUID.".into()),
        }
    }
}
