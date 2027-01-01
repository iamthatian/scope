//! Collection documents share the owning domain's durability and sync boundary.
use crate::{field, Domain, Result};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet, HashSet};

pub fn primary(domain: Domain) -> &'static str {
    match domain {
        Domain::Tasks => "project",
        Domain::Notes => "folder",
        Domain::Journal => "journal",
    }
}

pub fn valid_prefix(prefix: &str) -> bool {
    (1..=10).contains(&prefix.len())
        && prefix.as_bytes()[0].is_ascii_uppercase()
        && prefix
            .bytes()
            .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit())
}

pub fn check(domain: Domain, row: &Value) -> Result<()> {
    let id = field(row, "id")?;
    for (key, owner) in [("archived", Domain::Notes), ("favorite", Domain::Journal)] {
        if !row[key].is_null() {
            let task_list_archive =
                key == "archived" && domain == Domain::Tasks && row["kind"] == "project";
            if !row[key].is_boolean()
                || (!task_list_archive && (domain != owner || row.get("kind").is_some()))
            {
                return Err(format!("Invalid {key}").into());
            }
        }
    }
    let kind = row.get("kind").map(|_| field(row, "kind")).transpose()?;
    if !row["taskReference"].is_null() {
        let reference = &row["taskReference"];
        if domain != Domain::Tasks
            || kind.is_some()
            || !["group:", "legacy:"].iter().any(|p| {
                reference["namespace"]
                    .as_str()
                    .is_some_and(|id| id.starts_with(p))
            })
            || reference["number"].as_i64().is_none_or(|n| n < 1)
        {
            return Err("Invalid task reference".into());
        }
    }
    if !row["retiredTaskNumbers"].is_null()
        && (row["identifierPrefixes"].is_null()
            || row["retiredTaskNumbers"]
                .as_array()
                .is_none_or(|numbers| numbers.iter().any(|n| n.as_i64().is_none_or(|n| n < 1))))
    {
        return Err("Invalid retired task numbers".into());
    }
    if !row["identifierPrefixes"].is_null()
        || !row["identifiersDisabled"].is_null()
        || !row["showIdentifiers"].is_null()
    {
        if domain != Domain::Tasks
            || kind != Some("project")
            || row["identifierPrefixes"].as_array().is_none_or(|names| {
                names.is_empty() || names.iter().any(|n| !n.as_str().is_some_and(valid_prefix))
            })
            || ["identifiersDisabled", "showIdentifiers"]
                .iter()
                .any(|k| !row[*k].is_null() && !row[*k].is_boolean())
        {
            return Err("Use 1–10 uppercase letters or digits, starting with a letter".into());
        }
    }
    if !row["inheritSettings"].is_null() {
        if domain != Domain::Tasks
            || kind != Some("project")
            || row["inheritSettings"].as_object().is_none_or(|map| {
                map.iter().any(|(k, v)| {
                    !matches!(
                        k.as_str(),
                        "identifiers" | "workflow" | "sequential" | "rules"
                    ) || (!v.is_null() && !v.is_boolean())
                })
            })
        {
            return Err("Invalid list inheritance settings".into());
        }
    }
    if !row["archivedWith"].is_null() {
        let with = field(row, "archivedWith")?;
        if domain != Domain::Tasks
            || kind != Some("project")
            || !(with.starts_with("group:") || with.starts_with("legacy:"))
            || with == id
        {
            return Err("Invalid archive container".into());
        }
    }
    if kind.is_some() && !row["created"].is_null() && !row["created"].is_number() {
        return Err("Invalid collection creation date".into());
    }
    if !row["deletedAt"].is_null() && !row["deletedAt"].is_number() {
        return Err("Invalid deletion timestamp".into());
    }
    if !row["purged"].is_null() && !row["purged"].is_boolean() {
        return Err("Invalid purge marker".into());
    }
    if !row["trashedWith"].is_null() {
        let with = field(row, "trashedWith")?;
        if !(with.starts_with("group:") || with.starts_with("legacy:")) || with == id {
            return Err("Invalid trash container".into());
        }
    }
    if let Some(k) = kind {
        if !row["trashed"].is_null()
            && (!row["trashed"].is_boolean() || (k != primary(domain) && k != "habit"))
        {
            return Err("Invalid collection trash state".into());
        }
    }
    if !row["removed"].is_null()
        && (!(kind == Some("search")
            || kind == Some("tag")
            || (kind == Some("template")
                && domain == Domain::Tasks
                && row["blueprint"].is_string()))
            || !row["removed"].is_boolean())
    {
        return Err("Invalid search deletion".into());
    }
    if !row["color"].is_null()
        && (!(kind == Some("tag") || (domain == Domain::Tasks && kind == Some("project")))
            || row["color"]
                .as_str()
                .is_none_or(|s| s.trim().is_empty() || s.len() > 32))
    {
        return Err("Invalid color".into());
    }
    if !row["icon"].is_null()
        && (!(domain == Domain::Tasks && kind == Some("project"))
            || row["icon"]
                .as_str()
                .is_none_or(|s| s.trim().is_empty() || s.len() > 64))
    {
        return Err("Invalid list icon".into());
    }
    if domain == Domain::Tasks && kind == Some("project") {
        crate::recurrence::check(row)?;
        crate::workflow::validate(row)?;
    }
    for key in [
        "sequential",
        "milestone",
        "section",
        "status",
        "effort",
        "position",
        "listRank",
        "boardRank",
    ] {
        if row[key].is_null() {
            continue;
        }
        let ok = match key {
            "sequential" => kind == Some("project") && row[key].is_boolean(),
            "milestone" => kind.is_none() && row[key].is_boolean(),
            "section" | "status" => kind.is_none() && row[key].is_string(),
            "effort" => kind.is_none() && row[key].as_u64().is_some_and(|v| (1..=13).contains(&v)),
            "position" => {
                (kind.is_none() || kind == Some("project")) && row[key].as_u64().is_some()
            }
            _ => kind.is_none() && row[key].as_u64().is_some(),
        };
        if domain != Domain::Tasks || !ok {
            return Err(format!("Invalid {key}").into());
        }
    }
    for k in ["exclusiveChildren", "retired", "mergedInto"] {
        if !row[k].is_null()
            && (domain != Domain::Tasks
                || kind != Some("tag")
                || if k == "mergedInto" {
                    !row[k].is_string()
                } else {
                    !row[k].is_boolean()
                })
        {
            return Err("Invalid tag options".into());
        }
    }
    crate::habits::validate(row, kind)?;
    if kind == Some("search") {
        crate::filters::validate(domain, &row["filter"])?
    } else if !row["filter"].is_null() {
        return Err("Unexpected saved search criteria".into());
    }
    if let Some(k) = kind {
        if !(k == primary(domain)
            || k == "tag"
            || k == "template"
            || k == "search"
            || (domain == Domain::Tasks && matches!(k, "area" | "habit" | "habitDay")))
        {
            return Err("Collection does not belong to this app".into());
        }
        if !(id.starts_with("group:") || id.starts_with("legacy:") && k == primary(domain))
            || field(row, "name")?.trim().is_empty()
            || (k != "template" && !field(row, "body")?.is_empty())
        {
            return Err("Invalid collection".into());
        }
    } else if id.starts_with("group:") || id.starts_with("legacy:") {
        return Err("Reserved collection identity".into());
    }
    for key in ["parentID", "collectionID"] {
        if !row[key].is_null() {
            let target = field(row, key)?;
            if target.is_empty()
                || target == id
                || (key == "collectionID" && kind.is_some())
                || (key == "parentID" && kind.is_none() && domain != Domain::Tasks)
            {
                return Err("Invalid parent or collection".into());
            }
        }
    }
    if let Some(tags) = row.get("tagIDs") {
        let mut seen = HashSet::new();
        for tag in tags.as_array().ok_or("Invalid tags")? {
            let tag = tag.as_str().ok_or("Invalid tag")?;
            if !tag.starts_with("group:") || !seen.insert(tag) || kind.is_some() {
                return Err("Invalid or duplicate tag".into());
            }
        }
    }
    if !row["taskDate"].is_null() {
        if domain != Domain::Tasks
            || kind.is_some()
            || ["date", "planned", "start", "duration"]
                .iter()
                .any(|k| !row[*k].is_null())
        {
            return Err("Conflicting task dates".into());
        }
        crate::task_date::read(row)?;
    }
    for key in [
        "estimate",
        "planned",
        "start",
        "duration",
        "priority",
        "completed",
        "date",
    ] {
        if row[key].is_null() {
            continue;
        }
        let valid = match key {
            "date" => domain != Domain::Notes && row[key].is_number(),
            "duration" | "estimate" => row[key]
                .as_u64()
                .is_some_and(|n| n > 0 && n <= i32::MAX as u64),
            "priority" => row[key].as_u64().is_some_and(|n| n <= 3),
            _ => row[key].is_number(),
        };
        if !valid || kind.is_some() || (key != "date" && domain != Domain::Tasks) {
            return Err(format!("Invalid {key}").into());
        }
    }
    Ok(())
}

pub fn parent_kind(row: &Value) -> Result<Option<&'static str>> {
    match row["kind"].as_str() {
        Some("tag") => Ok(Some("tag")),
        Some("folder") => Ok(Some("folder")),
        Some("project") => Ok(Some("project")),
        None => Ok(None),
        _ => Err("This collection cannot have a parent".into()),
    }
}

/// Resolves the effective project for an inheritable list setting
/// (`"identifiers"`, `"workflow"`, `"sequential"`, or `"rules"`), walking up
/// `parentID` while `inheritSettings[setting] == true`.
pub fn effective_project<'a>(
    projects: &'a std::collections::HashMap<String, Value>,
    project_id: &'a str,
    setting: &str,
) -> Option<(&'a str, &'a Value)> {
    let mut current = project_id;
    let mut seen = HashSet::new();
    while seen.insert(current) {
        let project = projects.get(current)?;
        if project["inheritSettings"][setting] == true {
            if let Some(parent) = project["parentID"]
                .as_str()
                .filter(|p| projects.contains_key(*p))
            {
                current = parent;
                continue;
            }
        }
        return Some((current, project));
    }
    projects.get(project_id).map(|p| (project_id, p))
}

/// Slice variant of [`effective_project`] for callers operating on all rows.
pub fn effective_project_in_slice<'a>(
    all: &'a [Value],
    project_id: &'a str,
    setting: &str,
) -> Option<&'a Value> {
    let mut current = project_id;
    let mut seen = HashSet::new();
    while seen.insert(current) {
        let project = all
            .iter()
            .find(|r| r["id"] == current && r["kind"] == "project")?;
        if project["inheritSettings"][setting] == true {
            if let Some(parent) = project["parentID"]
                .as_str()
                .filter(|p| all.iter().any(|r| r["id"] == *p && r["kind"] == "project"))
            {
                current = parent;
                continue;
            }
        }
        return Some(project);
    }
    all.iter()
        .find(|r| r["id"] == project_id && r["kind"] == "project")
}

// Old name-only groups get identical identities on independently upgraded replicas.
// The first rename or move materializes the virtual row as a Loro document.
pub fn catalog(domain: Domain, input: Vec<Value>) -> (Vec<Value>, Vec<Value>) {
    let mut groups = BTreeMap::new();
    let mut rows = vec![];
    let key = primary(domain);
    // Archives omit tombstones. Carry their reserved numbers without any task content.
    let mut retired = BTreeMap::<String, BTreeSet<i64>>::new();
    for mut r in input {
        if r["purged"] == true {
            if let (Some(namespace), Some(number)) = (
                r["taskReference"]["namespace"].as_str(),
                r["taskReference"]["number"].as_i64(),
            ) {
                retired
                    .entry(namespace.to_owned())
                    .or_default()
                    .insert(number);
            }
            continue;
        }
        if r.get("kind").is_some() {
            groups.insert(r["id"].as_str().unwrap().to_owned(), r);
            continue;
        }
        if r["collectionID"].is_null() {
            if let Some(name) = r[key].as_str().filter(|s| !s.is_empty()) {
                r["collectionID"] = json!(format!("legacy:{name}"));
            }
        }
        if let Some(id) = r["collectionID"].as_str() {
            if let Some(name) = id.strip_prefix("legacy:") {
                groups.entry(id.to_owned()).or_insert_with(
                    || json!({"id":id,"kind":key,"name":name,"revision":0,"body":""}),
                );
            }
        }
        rows.push(r);
    }
    for (namespace, mut numbers) in retired {
        if let Some(group) = groups
            .get_mut(&namespace)
            .filter(|g| g["identifierPrefixes"].is_array())
        {
            numbers.extend(
                group["retiredTaskNumbers"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_i64),
            );
            group["retiredTaskNumbers"] = json!(numbers);
        }
    }
    (rows, groups.into_values().collect())
}

// Reads also tolerate missing parents and cycles introduced by concurrent moves.
// Cut the same edge on every replica without writing repairs back into Loro.
pub fn paths(rows: &[Value]) -> BTreeMap<String, String> {
    let mut tree = BTreeMap::new();
    for row in rows {
        if let (Some(id), Some(name)) = (row["id"].as_str(), row["name"].as_str()) {
            tree.insert(id, (name, row["parentID"].as_str()));
        }
    }
    let mut result = BTreeMap::new();
    for &id in tree.keys() {
        if result.contains_key(id) {
            continue;
        }
        let mut chain = Vec::new();
        let mut seen = BTreeMap::new();
        let mut next = Some(id);
        let mut base = String::new();
        while let Some(at) = next {
            if let Some(path) = result.get(at) {
                base = String::clone(path);
                break;
            }
            if let Some(&start) = seen.get(at) {
                let root = chain[start..].iter().min().unwrap();
                chain.truncate(chain.iter().position(|v| v == root).unwrap() + 1);
                break;
            }
            let Some((_, parent)) = tree.get(at) else {
                break;
            };
            seen.insert(at, chain.len());
            chain.push(at);
            next = *parent;
        }
        for at in chain.into_iter().rev() {
            if !base.is_empty() {
                base.push_str(" / ")
            }
            base.push_str(tree[at].0);
            result.insert(at.to_owned(), base.clone());
        }
    }
    result
}

pub fn schedule(row: &Value, _end: f64) -> Option<f64> {
    crate::task_date::get(row).map(|d| d.start)
}

pub fn purge_entity(row: &mut Value) {
    row["trashed"] = json!(true);
    row["purged"] = json!(true);
    row["deletedAt"] = Value::Null;
    row["trashedWith"] = Value::Null;
    row["body"] = json!("");
    if row.get("richVersion").is_some() {
        let id = format!("empty:{}", row["id"].as_str().unwrap_or_default());
        row["richDocumentV3"] = json!(crate::editor_v3::DocumentV3::new(vec![
            crate::editor_v3::Node::paragraph(&id, "")
        ]));
        row["richVersion"] = json!(3);
        row["richBlocks"] = json!([{"id":id,"kind":"paragraph","marks":[],"objects":[],"text":""}]);
    }
    if row.get("title").is_some() {
        row["title"] = json!("");
    }
    row["links"] = json!([]);
    for key in [
        "attachments",
        "embeds",
        "board",
        "comments",
        "activity",
        "tagIDs",
        "aliases",
        "properties",
        "mood",
        "moods",
        "activities",
        "place",
        "places",
        "reminder",
        "snoozedUntil",
        "placeAlert",
        "focusStart",
        "focusPausedAt",
        "countdownMinutes",
        "sessions",
    ] {
        if let Some(obj) = row.as_object_mut() {
            obj.remove(key);
        }
    }
}

pub fn purge_collection(row: &mut Value) {
    row["trashed"] = json!(true);
    row["purged"] = json!(true);
    row["deletedAt"] = Value::Null;
    row["trashedWith"] = Value::Null;
    row["name"] = json!("Deleted");
    row["body"] = json!("");
}

pub fn apply(domain: Domain, row: &mut Value, v: &Value, now: f64, rank: usize) -> Result<()> {
    let cmd = field(v, "command")?;
    if row.get("kind").is_some()
        || row["purged"] == true
        || (row["trashed"] != false && !matches!(cmd, "restore" | "purge"))
    {
        return Err("Item is unavailable".into());
    }
    match cmd {
        "trash" => {
            row["trashed"] = json!(true);
            row["deletedAt"] = json!(now);
            row["trashedWith"] = Value::Null;
        }
        "restore" => {
            row["trashed"] = json!(false);
            row["deletedAt"] = Value::Null;
            row["trashedWith"] = Value::Null;
            if let Some(dest) = v["name"].as_str() {
                if dest.is_empty() {
                    row["collectionID"] = Value::Null;
                } else {
                    row["collectionID"] = json!(dest);
                }
                if domain != Domain::Journal {
                    row[primary(domain)] = json!("");
                }
            }
        }
        "purge" => {
            if row["trashed"] != true {
                return Err("Move the item to Trash before permanently deleting it".into());
            }
            purge_entity(row);
        }
        "link" => {
            if row["links"].is_null() {
                row["links"] = json!([]);
            }
            let links = row["links"].as_array_mut().ok_or("Invalid links")?;
            if links.iter().any(|l| l["target"] == v["data"]["target"]) {
                return Err("Already linked".into());
            }
            links.push(v["data"].clone());
        }
        "unlink" => {
            let id = field(v, "name")?;
            let links = row["links"].as_array_mut().ok_or("Invalid links")?;
            let index = links
                .iter()
                .position(|l| l["id"] == id && l["relation"] == "related")
                .ok_or("Link unavailable")?;
            links.remove(index);
        }
        "move" => {
            if domain == Domain::Tasks && row["collectionID"] != v["name"] {
                row["milestoneID"] = Value::Null;
                row["status"] = Value::Null;
            }
            row["collectionID"] = v["name"].clone();
            if domain != Domain::Journal {
                row[primary(domain)] = json!("")
            }
        }
        "tag" | "untag" => {
            let mut tags: BTreeSet<String> = row["tagIDs"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect();
            let tag = field(v, "name")?;
            if v["command"] == "tag" {
                tags.insert(tag.to_owned());
            } else {
                tags.remove(tag);
            }
            row["tagIDs"] = json!(tags);
        }
        "reflect" if domain == Domain::Journal => crate::journal::reflect(row, field(v, "data")?)?,
        "archive" | "unarchive" if domain == Domain::Notes => {
            row["archived"] = json!(v["command"] == "archive")
        }
        "manual" if domain == Domain::Notes => row["manualRank"] = json!(rank),
        "metadata" if domain == Domain::Notes => {
            let data: Value = serde_json::from_str(field(v, "data")?)?;
            row["aliases"] = data["aliases"].clone();
            row["properties"] = data["properties"].clone();
        }
        _ => return Err("Unsupported organization command".into()),
    }
    if v["command"] != "manual" {
        row["modified"] = json!(now)
    }
    row["revision"] = json!(row["revision"]
        .as_i64()
        .and_then(|n| n.checked_add(1))
        .ok_or("Invalid revision")?);
    Ok(())
}

// Selected exports include only the organizational ancestors needed to restore
// these items. Never leak unrelated journal names, saved searches or templates.
pub fn export_groups(domain: Domain, input: Vec<Value>, ids: &Value) -> Result<Vec<Value>> {
    let (items, groups) = catalog(domain, input);
    let selected: HashSet<_> = ids
        .as_array()
        .ok_or("Missing selection")?
        .iter()
        .filter_map(Value::as_str)
        .collect();
    let mut stack = vec![];
    for item in &items {
        if selected.contains(field(item, "id")?) {
            stack.extend(item["collectionID"].as_str());
            stack.extend(item["taskReference"]["namespace"].as_str());
            stack.extend(
                item["tagIDs"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_str),
            );
        }
    }
    let by_id: BTreeMap<_, _> = groups
        .iter()
        .map(|g| (g["id"].as_str().unwrap_or_default(), g))
        .collect();
    let mut result = vec![];
    let mut seen = HashSet::new();
    while let Some(id) = stack.pop() {
        if !seen.insert(id) {
            continue;
        }
        let Some(group) = by_id.get(id) else {
            return Err("Missing collection".into());
        };
        if !matches!(
            group["kind"].as_str(),
            Some("area" | "tag" | "folder" | "journal" | "project")
        ) {
            return Err("Invalid collection".into());
        }
        stack.extend(group["parentID"].as_str());
        result.push((*group).clone());
    }
    Ok(result)
}
