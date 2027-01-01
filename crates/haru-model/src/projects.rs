use crate::{field, Result};
use serde_json::{json, Value};

/// Store a reset snapshot. It contains no completion history, active timers,
/// remote links or reminders. Every instantiation remaps task identities again.
pub fn template(
    source: Value,
    items: Vec<Value>,
    v: &Value,
    mut uuid: impl FnMut() -> String,
) -> Result<Vec<Value>> {
    let now = v["now"].as_f64().ok_or("Missing time")?;
    if source["revision"] != v["revision"] {
        return Err(crate::Error::Conflict(
            "Source changed. Reopen and try again.",
        ));
    }
    let saving = v["command"] == "saveTemplate";
    let (root, items) = if saving {
        (source, items)
    } else {
        if source["kind"] != "template" || source["removed"] == true {
            return Err("Template unavailable".into());
        }
        let data: Value = serde_json::from_str(field(&source, "blueprint")?)?;
        let items = data["items"].as_array().ok_or("Invalid template")?.clone();
        for task in &items {
            if task.get("kind").is_some() {
                return Err("Invalid task template".into());
            }
            crate::validate(crate::Domain::Tasks, task)?;
        }
        (data["root"].clone(), items)
    };
    let project = root["kind"] == "project";
    if !project && root.get("kind").is_some() {
        return Err("Expected a task or project".into());
    }
    crate::validate(crate::Domain::Tasks, &root)?;
    if !saving && !project && !items.contains(&root) {
        return Err("Invalid template root".into());
    }
    let (id, mut copies) = if project {
        let id = format!("group:{}", uuid());
        let ids = items
            .iter()
            .filter_map(|t| Some((t["id"].as_str()?.to_string(), json!(uuid()))))
            .collect::<serde_json::Map<_, _>>();
        let req = json!({"now":now,"destination":id,"command":"duplicate","revision":root["revision"],"name":root["name"],"copies":ids});
        (id, operation(root.clone(), items, &req)?)
    } else {
        let req =
            json!({"now":now,"id":root["id"],"revision":root["revision"],"command":"copyTree"});
        crate::workflow::restructure(items, &req, &mut uuid)?
    };
    for item in &mut copies {
        if let Some(obj) = item.as_object_mut() {
            obj.remove("githubURL");
        }
    }
    if !saving {
        return Ok(copies);
    }
    let snapshot = copies
        .iter()
        .find(|r| r["id"] == id)
        .ok_or("Missing root")?
        .clone();
    copies.retain(|r| r.get("kind").is_none());
    let name = if project {
        field(&root, "name")?
    } else {
        field(&root, "title")?
    };
    let blueprint = json!({"items":copies,"root":snapshot}).to_string();
    Ok(vec![
        json!({"kind":"template","created":now,"body":"","revision":1,"id":format!("group:{}",uuid()),"name":name,"blueprint":blueprint,"projectTemplate":project}),
    ])
}

pub fn operation(mut group: Value, items: Vec<Value>, v: &Value) -> Result<Vec<Value>> {
    if group["kind"] != "project" || group["revision"] != v["revision"] {
        return Err(crate::Error::Conflict("Project changed"));
    }
    let now = v["now"].as_f64().ok_or("Missing time")?;
    let mut members: Vec<_> = items
        .into_iter()
        .filter(|t| {
            t.get("kind").is_none()
                && t["collectionID"] == group["id"]
                && t["trashed"] == false
                && t["canceled"].is_null()
        })
        .collect();
    let mut changes = vec![];
    match field(v, "command")? {
        "advance" => {
            crate::recurrence::advance_project(&mut group, &mut members, now)?;
            if !group["recurrence"].is_null() {
                changes = members
            }
        }
        "duplicate" => {
            let names = v["copies"].as_object().ok_or("Missing identity mapping")?;
            let name = field(v, "name")?.trim();
            if name.is_empty() {
                return Err("Name the new project".into());
            }
            for key in [
                "identifierPrefixes",
                "identifiersDisabled",
                "showIdentifiers",
                "retiredTaskNumbers",
            ] {
                group.as_object_mut().unwrap().remove(key);
            }
            group["id"] = json!(field(v, "destination")?);
            group["name"] = json!(name);
            group["revision"] = json!(1);
            group["created"] = json!(now);
            group["recurrence"] = Value::Null;
            let mut milestone_ids = std::collections::HashMap::new();
            if group["planning"].is_object() {
                for k in ["start", "target"] {
                    group["planning"][k] = Value::Null;
                }
                group["planning"]["requires"] = json!([]);
                group["planning"]["status"] = Value::Null;
                group["planning"]["health"] = Value::Null;
                let prefix = field(&group, "id")?.to_owned();
                for (i, m) in group["planning"]["milestones"]
                    .as_array_mut()
                    .ok_or("Missing milestones")?
                    .iter_mut()
                    .enumerate()
                {
                    let new = json!(format!("{prefix}/milestone/{i}"));
                    milestone_ids.insert(field(m, "id")?.to_owned(), new.clone());
                    m["id"] = new;
                    m["target"] = Value::Null;
                }
            }
            let existing = members
                .iter()
                .filter_map(|t| t["id"].as_str().map(str::to_string))
                .collect::<std::collections::HashSet<_>>();
            for task in members {
                let id = field(&task, "id")?;
                let mut copy = crate::tasks::duplicate(
                    &task,
                    names
                        .get(id)
                        .and_then(Value::as_str)
                        .ok_or("Project changed")?,
                    now,
                )?;
                copy["collectionID"] = group["id"].clone();
                copy["milestoneID"] = task["milestoneID"]
                    .as_str()
                    .and_then(|m| milestone_ids.get(m))
                    .cloned()
                    .unwrap_or(Value::Null);
                copy["parentID"] = task["parentID"]
                    .as_str()
                    .filter(|id| existing.contains(*id))
                    .and_then(|id| names.get(id))
                    .cloned()
                    .unwrap_or(Value::Null);
                if let Some(deps) = copy.get_mut("dependencies").and_then(Value::as_array_mut) {
                    deps.retain_mut(|d| {
                        if let Some(target) = d
                            .as_str()
                            .filter(|id| existing.contains(*id))
                            .and_then(|id| names.get(id))
                        {
                            *d = target.clone();
                            true
                        } else {
                            false
                        }
                    });
                }
                crate::recurrence::reset_document(&mut copy)?;
                for key in [
                    "taskDate",
                    "planned",
                    "date",
                    "start",
                    "reminder",
                    "alertMinutes",
                    "snoozedUntil",
                    "recurrence",
                    "status",
                ] {
                    copy.as_object_mut().unwrap().remove(key);
                }
                changes.push(copy);
            }
        }
        _ => return Err("Unsupported project command".into()),
    }
    changes.push(group);
    Ok(changes)
}
