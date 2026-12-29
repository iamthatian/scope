//! UUIDs stay authoritative. Numbers belong to the issuing project even after a move.
use crate::Store;
use haru_model::{field, Domain, Result};
use rusqlite::{params, OptionalExtension, Transaction};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};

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

fn projects(tx: &Transaction) -> Result<HashMap<String, Value>> {
    let mut q = tx.prepare("SELECT id,data FROM tasks WHERE (id GLOB 'group:*' OR id GLOB 'legacy:*') AND json_type(data,'$.identifierPrefixes')='array'")?;
    let mut groups = HashMap::new();
    for pair in q.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
        let (id, data) = pair?;
        groups.insert(id, serde_json::from_str(&data)?);
    }
    Ok(groups)
}

// Run under the same immediate transaction as the task writes. Tombstones
// participate in allocation, including tasks moved out of this project.
pub(crate) fn prepare<'a>(
    tx: &Transaction,
    input: &'a [Value],
    importing: bool,
) -> Result<std::borrow::Cow<'a, [Value]>> {
    let mut groups = projects(tx)?;
    if groups.is_empty()
        && input
            .iter()
            .all(|r| r["identifierPrefixes"].is_null() && r["taskReference"].is_null())
    {
        return Ok(std::borrow::Cow::Borrowed(input));
    }
    let mut rows = input.to_vec();
    let mut backfill = Vec::new();
    for group in rows.iter_mut().filter(|r| r["kind"] == "project") {
        let id = field(group, "id")?.to_owned();
        let old = groups.get(&id);
        if let Some(previous) = old {
            let mut names: Vec<String> = prefixes(group).take(1).map(str::to_owned).collect();
            for name in prefixes(previous) {
                if !names.iter().any(|n| n == name) {
                    names.push(name.into());
                }
            }
            group["identifierPrefixes"] = json!(names);
            if previous["retiredTaskNumbers"].is_array() {
                let mut reserved: std::collections::BTreeSet<i64> = previous["retiredTaskNumbers"]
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
        if prefixes(group).next().is_none() {
            continue;
        }
        // Check new claims only. A conflicting alias received from an offline
        // peer must not prevent renaming the project to resolve the conflict.
        if !importing
            && prefixes(group).any(|name| {
                !old.is_some_and(|g| prefixes(g).any(|p| p == name))
                    && groups
                        .iter()
                        .any(|(key, g)| key != &id && prefixes(g).any(|p| p == name))
            })
        {
            return Err("That task prefix is already reserved by another list".into());
        }
        if enabled(group) && !old.is_some_and(enabled) && !importing {
            backfill.push(id.clone());
        }
        groups.insert(id, group.clone());
    }
    if !backfill.is_empty() {
        let supplied: HashSet<_> = input.iter().filter_map(|r| r["id"].as_str()).collect();
        let mut q = tx.prepare(
            "SELECT id,data FROM tasks
             WHERE coalesce(json_extract(data,'$.collectionID'),'legacy:' || json_extract(data,'$.project'))=?
               AND json_extract(data,'$.taskReference') IS NULL
               AND json_extract(data,'$.purged') IS NOT 1 ORDER BY rowid"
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
    let synced: bool = tx.query_row("SELECT account IS NOT NULL FROM transport", [], |r| {
        r.get(0)
    })?;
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
        if !groups.get(project).is_some_and(enabled) {
            continue;
        };
        if !allocated.contains_key(project) {
            let mut q = tx.prepare(
                "SELECT json_extract(data,'$.taskReference.number') FROM tasks
                 WHERE json_extract(data,'$.taskReference.namespace')=?",
            )?;
            let mut used: HashSet<i64> = q
                .query_map([project], |r| r.get(0))?
                .collect::<rusqlite::Result<_>>()?;
            used.extend(restored.remove(project).unwrap_or_default());
            used.extend(
                groups[project]["retiredTaskNumbers"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_i64),
            );
            next.insert(project.into(), used.iter().copied().max().unwrap_or(0));
            allocated.insert(project.into(), used);
        }
        let used = allocated.get_mut(project).unwrap();
        let cursor = next.get_mut(project).unwrap();
        // Independent peers cannot safely share a sequential counter. Start
        // at a stable UUID-derived slot and check all locally known claims.
        if synced {
            *cursor = i64::from_str_radix(&haru_replica::key(id.as_bytes())[3..11], 16).unwrap()
                % 9_000_000
                + 999_999;
        }
        loop {
            *cursor = cursor.checked_add(1).ok_or("Task number exhausted")?;
            if used.insert(*cursor) {
                break;
            }
        }
        row["taskReference"] = json!({"namespace":project,"number":*cursor});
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
