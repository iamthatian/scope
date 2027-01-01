use crate::Store;
use haru_model::{validate, Result};
use rusqlite::{params, OptionalExtension, TransactionBehavior};
use serde_json::Value;

// Return the smallest useful window of ranks around the insertion. Missing
// ranks sort last, so only materialize the prefix needed to reach the anchor.
// Keep integers exactly representable in both JSON and the schedule projection.
fn move_ranks(ranks: &[Option<u64>], mut start: usize, count: usize) -> (usize, u64, u64, usize) {
    const LIMIT: u64 = 1 << 52;
    let mut end = start + count;
    // Grouped projections and legacy ranks can have gaps, ties or inversions.
    // Leave only a strictly ordered prefix and a sorted nullable suffix.
    let mut last = None;
    let mut missing = false;
    for (i, rank) in ranks.iter().copied().enumerate() {
        if (start..end).contains(&i) {
            continue;
        }
        match rank {
            Some(n) if missing || n >= LIMIT || last.is_some_and(|v| n <= v) => {
                start = 0;
                end = ranks.len();
                break;
            }
            Some(n) => last = Some(n),
            None => missing = true,
        }
    }
    while start > 0 && ranks[start - 1].is_none() {
        start -= 1;
    }
    loop {
        let low = if start == 0 {
            0
        } else {
            ranks[start - 1].unwrap() + 1
        };
        let high = ranks.get(end).copied().flatten().unwrap_or(LIMIT);
        // A dense legacy list may have exactly enough slots after removal.
        // Reuse those slots instead of widening to the entire suffix.
        let step = ((high - low + 1) / (end - start + 1) as u64).min(1 << 20);
        if step > 0 {
            return (start, low + step - 1, step, end);
        }
        let width = end - start;
        start = start.saturating_sub(width);
        end = (end + width).min(ranks.len());
    }
}

// Only retain attributes affected by an action. In particular, a tag edit
// must never copy document bodies into a separate undo history.
fn reversal(before: &Value, after: &Value) -> Result<Value> {
    let mut values = serde_json::Map::new();
    for key in before.as_object().ok_or("Missing item")?.keys().chain(
        after
            .as_object()
            .ok_or("Missing item")?
            .keys()
            .filter(|k| before.get(*k).is_none()),
    ) {
        if !matches!(key.as_str(), "id" | "revision" | "modified")
            && before.get(key) != after.get(key)
        {
            // A drag must not put every unrelated stroke in the undo stack.
            // Whole-field patches still cover missing/null boards and old tokens.
            if key == "board" || key == "attachments" {
                let slot = if key == "board" { "cards" } else { "items" };
                if let (Some(old), Some(new)) = (before[key].as_object(), after[key].as_object()) {
                    let mut diff = serde_json::Map::new();
                    for (id, item) in old {
                        if new.get(id) != Some(item) {
                            diff.insert(id.clone(), item.clone());
                        }
                    }
                    for id in new.keys().filter(|id| !old.contains_key(*id)) {
                        diff.insert(id.clone(), Value::Null);
                    }
                    let mut delta = serde_json::Map::new();
                    delta.insert(slot.into(), Value::Object(diff));
                    values.insert(key.clone(), Value::Object(delta));
                    continue;
                }
            }
            // Absence and an explicit null have different meanings to validators.
            let prior = match before.get(key) {
                Some(value) => serde_json::json!({"prior": value}),
                None => serde_json::json!({}),
            };
            values.insert(key.clone(), prior);
        }
    }
    Ok(
        serde_json::json!({"id": after["id"], "revision": after["revision"], "base":before["revision"], "values":values}),
    )
}

fn completion_changed(before: &Value, next: &Value) -> bool {
    before["completed"] != next["completed"]
        || before["recurrence"]["index"] != next["recurrence"]["index"]
        || (haru_model::workflow::unfinished(next)
            && (before["parentID"] != next["parentID"]
                || !haru_model::workflow::unfinished(before)))
}

fn plain_v3_document(doc: &haru_model::editor_v3::DocumentV3) -> bool {
    use haru_model::editor_v3::{Node, NodeKind};
    fn plain_node(node: &Node) -> bool {
        match &node.kind {
            NodeKind::Paragraph { content } => content.marks.is_empty(),
            NodeKind::BulletList { items }
            | NodeKind::OrderedList { items, .. }
            | NodeKind::Checklist { items } => items.iter().all(plain_node),
            NodeKind::ListItem { children, .. } => children.iter().all(plain_node),
            _ => false,
        }
    }
    doc.nodes.iter().all(plain_node)
}

impl Store {
    // A reversal writes another revision. Only advance the closest older
    // operation for that item, and only along an unbroken local chain.
    pub fn reverse_stack(
        &mut self,
        data: &str,
        now: f64,
        mut stack: Vec<String>,
    ) -> Result<(String, Vec<String>)> {
        let top: Vec<Value> = serde_json::from_str(data)?;
        let mut pending: std::collections::HashMap<_, _> = top
            .iter()
            .map(|p| Ok((haru_model::field(p, "id")?, p)))
            .collect::<Result<_>>()?;
        for token in stack.iter_mut().rev() {
            if pending.is_empty() {
                break;
            }
            let mut batch: Vec<Value> = serde_json::from_str(token)?;
            for prior in &mut batch {
                if let Some(patch) = pending.remove(haru_model::field(prior, "id")?) {
                    if prior["revision"] == patch["base"] {
                        prior["revision"] = patch["revision"]
                            .as_i64()
                            .and_then(|r| r.checked_add(1))
                            .ok_or("Invalid revision")?
                            .into();
                    }
                }
            }
            *token = serde_json::to_string(&batch)?;
        }
        let inverse = self.reverse_selection(data, now)?;
        Ok((inverse, stack))
    }
    pub fn edit_board(
        &mut self,
        id: &str,
        revision: i64,
        changes: &Value,
        now: f64,
        files: &Value,
    ) -> Result<(std::sync::Arc<Value>, String)> {
        use std::sync::Arc;

        if self.domain != haru_model::Domain::Notes {
            return Err("Board edits require Notes".into());
        }
        let generation = self.version()?;
        // Taking ownership prevents a failed mutation from polluting the next read.
        // If another reader retained the previous result, reload instead of cloning.
        let before = match self.board_cache.take() {
            Some((version, row)) if version == generation && row["id"] == id => {
                match Arc::try_unwrap(row) {
                    Ok(row) => row,
                    Err(_) => self.get(id)?,
                }
            }
            _ => self.get(id)?,
        };
        let missing = before.get("board").is_none();
        let null = before["board"].is_null();
        let (next, prior) = haru_model::notes::edit_board(before, revision, changes, now)?;
        let keys = prior.keys().cloned().collect::<Vec<_>>();
        // Match reversal's wire format without cloning or comparing untouched strokes.
        let inverse = if missing {
            serde_json::json!({})
        } else if null {
            serde_json::json!({"prior": null})
        } else if next.get("board").is_none() {
            serde_json::json!({"prior": prior})
        } else {
            serde_json::json!({"cards": prior})
        };
        let token = serde_json::to_string(&[serde_json::json!({
            "id": id, "revision": next["revision"], "base": revision, "values": {"board": inverse}
        })])?;
        self.commit_inner(
            std::slice::from_ref(&next),
            false,
            files,
            Some(generation),
            None,
            Some(&keys),
        )?;
        // One local checkpoint advances generation exactly once. Never sample it
        // after commit: another writer could already have advanced it again.
        let next = Arc::new(next);
        if let Some(version) = generation.checked_add(1) {
            self.board_cache = Some((version, Arc::clone(&next)));
        }
        Ok((next, token))
    }

    /// Native editors own text undo. Retain just the fields changed by
    /// property controls, using the persisted row as the source of truth.
    pub fn save_properties(&mut self, row: &Value, files: &Value) -> Result<Option<String>> {
        let generation = self.version()?;
        let before = self.get(haru_model::field(row, "id")?)?;
        let mut enriched = std::borrow::Cow::Borrowed(row);
        if self.domain == haru_model::Domain::Tasks && row.get("kind").is_none() {
            let enriched = enriched.to_mut();
            let now = row["modified"].as_f64().unwrap_or_default();
            if before["githubURL"] != row["githubURL"] {
                enriched["githubState"] = Value::Null;
                enriched["githubWatch"] = Value::Null;
            }
            if let Some(p) = row["collectionID"]
                .as_str()
                .filter(|p| p.starts_with("group:"))
            {
                if [
                    "status",
                    "priority",
                    "taskDate",
                    "date",
                    "planned",
                    "completed",
                ]
                .iter()
                .any(|k| before[*k] != row[*k])
                {
                    haru_model::rules::apply(&self.get(p)?, &before, enriched, now, None)?;
                }
            }
            if completion_changed(&before, enriched) {
                haru_model::workflow::record(&before, enriched, now);
                let mut inverse = vec![reversal(&before, enriched)?];
                let mut rows = vec![enriched.clone()];
                self.apply_completion(&mut rows, &mut inverse, now)?;
                self.commit_checked(&rows, false, files, Some(generation))?;
                return Ok(Some(serde_json::to_string(&inverse)?));
            }
            haru_model::workflow::record(
                &before,
                enriched,
                row["modified"].as_f64().unwrap_or_default(),
            );
        }
        let row = enriched.as_ref();
        let mut token = None;
        if before.get("kind").is_none()
            && before["body"] == row["body"]
            && before["title"] == row["title"]
        {
            let patch = reversal(&before, row)?;
            if patch["values"].as_object().is_some_and(|m| !m.is_empty()) {
                token = Some(serde_json::to_string(&[patch])?);
            }
        }
        if self.domain == haru_model::Domain::Tasks && row.get("kind").is_none() {
            self.commit_checked(std::slice::from_ref(row), false, files, Some(generation))?;
        } else {
            self.save_with_files(row, files)?;
        }
        Ok(token)
    }
    pub fn save(&mut self, v: &Value) -> Result<()> {
        self.save_with_files(v, &Value::Null)
    }
    pub fn save_with_files(&mut self, v: &Value, files: &Value) -> Result<()> {
        if self.domain == haru_model::Domain::Tasks
            && v["kind"] == "tag"
            && v["mergedInto"].is_string()
        {
            let generation = self.version()?;
            let rows = haru_model::workflow::merge_tag(v, self.rows()?)?;
            return self.commit_checked(&rows, false, files, Some(generation));
        }
        if v["kind"] == "tag" && v["removed"] == true {
            let generation = self.version()?;
            let rows = haru_model::workflow::delete_tag(v, self.rows()?)?;
            return self.commit_checked(&rows, false, files, Some(generation));
        }
        self.commit_rows(std::slice::from_ref(v), false, files)
    }
    fn complete_steps(
        &self,
        roots: &[Value],
        rows: &mut Vec<Value>,
        inverse: &mut Vec<Value>,
        now: f64,
    ) -> Result<()> {
        let all = self.rows()?;
        for i in haru_model::workflow::descendants(&all, roots)? {
            let old = &all[i];
            if !haru_model::workflow::unfinished(old) {
                continue;
            }
            let slot = rows.iter().position(|row| row["id"] == old["id"]);
            let mut next = slot.map_or(old, |j| &rows[j]).clone();
            haru_model::tasks::change(&mut next, "complete", now, &Value::Null, 0)?;
            haru_model::workflow::record(old, &mut next, now);
            if let Some(j) = slot {
                next["revision"] = rows[j]["revision"].clone();
                inverse[j] = reversal(old, &next)?;
                rows[j] = next;
            } else {
                inverse.push(reversal(old, &next)?);
                rows.push(next);
            }
        }
        Ok(())
    }
    fn effective_project(&self, project_id: &str, setting: &str) -> Result<Option<Value>> {
        let mut current = project_id.to_owned();
        let mut seen = std::collections::HashSet::new();
        while seen.insert(current.clone()) {
            let Ok(project) = self.get(&current) else {
                return Ok(None);
            };
            if project["inheritSettings"][setting] == true {
                if let Some(parent) = project["parentID"].as_str() {
                    if self.get(parent).is_ok() {
                        current = parent.to_owned();
                        continue;
                    }
                }
            }
            return Ok(Some(project));
        }
        Ok(self.get(project_id).ok())
    }
    fn apply_completion(
        &self,
        rows: &mut Vec<Value>,
        inverse: &mut Vec<Value>,
        now: f64,
    ) -> Result<()> {
        if rows.iter().any(|r|r["parentID"].is_string() || r["recurrence"].is_object()) ||
            self.db.query_row("SELECT EXISTS(SELECT 1 FROM tasks WHERE id GLOB 'group:*' AND (json_extract(data,'$.planning.readyOnUnblock')=1 OR json_array_length(data,'$.planning.automations')>0))",[],|r|r.get::<_,bool>(0))? {
            let all = self.rows()?;
            haru_model::workflow::reopen_ancestors(&all, rows, now)?;
            haru_model::workflow::cascade(&all, rows, now, self.auto_complete_parent, |_, _| Ok(()))?;
            let original_count = inverse.len();
            let reset = haru_model::workflow::reset_occurrence(&all, rows, now)?;
            let by_id: std::collections::HashMap<_, _> = all.iter()
                .filter_map(|r| r["id"].as_str().map(|id| (id, r))).collect();
            for (i, row) in rows.iter().enumerate() {
                if i < original_count && !reset.contains(&i) { continue; }
                let old = by_id.get(haru_model::field(row, "id")?).ok_or("Missing task")?;
                let patch = reversal(old, row)?;
                if i < original_count { inverse[i] = patch; } else { inverse.push(patch); }
            }
        }
        Ok(())
    }
    pub fn change_tasks(&mut self, request: &Value) -> Result<()> {
        self.change_selection(request, true).map(drop)
    }
    // Switch both sides in one commit. The original task keeps its ID, recurrence
    // history, references, attachments, and activity while tracking is active.
    fn switch_tracking(&mut self, request: &Value, generation: i64) -> Result<String> {
        use haru_model::field;
        if self.domain != haru_model::Domain::Tasks {
            return Err("Tracking is only available in Tasks".into());
        }
        let target = &request["targets"][0];
        let mut source = self.get(field(target, "id")?)?;
        if source["revision"] != target["revision"]
            || source["trashed"] == true
            || source["purged"] == true
        {
            return Err("Item has changed or is unavailable".into());
        }
        let payload: Value = serde_json::from_str(field(request, "data")?)?;
        let now = request["now"].as_f64().ok_or("Missing date")?;
        let mut task;
        let habit;
        if request["command"] == "trackHabit" {
            if source.get("kind").is_some()
                || !source["recurrence"].is_object()
                || !source["habitOwner"].is_null()
                || !source["completed"].is_null()
                || !source["canceled"].is_null()
                || !source["focusStart"].is_null()
                || payload["kind"] != "habit"
                || payload["revision"] != 1
                || payload["habit"]["sourceTask"] != source["id"]
            {
                return Err("Choose an open recurring task without an active timer".into());
            }
            task = source;
            habit = payload;
            task["habitOwner"] = habit["id"].clone();
        } else {
            if source["kind"] != "habit"
                || source["habit"]["stopped"] == true
                || !payload["recurrence"].is_object()
                || haru_model::task_date::read(&payload)?.is_none()
            {
                return Err("Choose an active habit and a fixed schedule".into());
            }
            if let Some(id) = source["habit"]["sourceTask"].as_str() {
                task = self.get(id)?;
                if task["habitOwner"] != source["id"] || task["purged"] == true {
                    return Err("Original task unavailable".into());
                }
                task.as_object_mut().unwrap().remove("habitOwner");
            } else {
                task = serde_json::json!({"id":field(&payload,"id")?,"revision":0,"project":"","created":now,
                    "pinned":false,"trashed":false,"links":[]});
            }
            task["title"] = source["name"].clone();
            task["body"] = source["habit"]["details"].clone();
            let marks = source["habit"]["detailRuns"]
                .as_array()
                .cloned()
                .unwrap_or_default();
            haru_model::rich::set_runs(&mut task, serde_json::from_value(Value::Array(marks))?);
            haru_model::rich::upgrade_document(&mut task)?;
            task["collectionID"] = source["habit"]["listID"].clone();
            task["tagIDs"] = source["habit"]["labels"]
                .as_array()
                .cloned()
                .unwrap_or_default()
                .into();
            haru_model::task_date::set(&mut task, haru_model::task_date::read(&payload)?)?;
            task["recurrence"] = payload["recurrence"].clone();
            task["estimate"] = source["habit"]["duration"].clone();
            task["reminder"] = payload["reminder"].clone();
            task["snoozedUntil"] = Value::Null;
            source["habit"]["stopped"] = true.into();
            source["habit"]["paused"] = true.into();
            source["habit"]["sourceTask"] = task["id"].clone();
            source["revision"] =
                (source["revision"].as_i64().ok_or("Missing revision")? + 1).into();
            habit = source;
        }
        task["modified"] = now.into();
        task["revision"] = (task["revision"].as_i64().ok_or("Missing revision")? + 1).into();
        self.commit_checked(&[task, habit], false, &Value::Null, Some(generation))?;
        Ok("[]".to_owned())
    }

    pub fn change_selection(&mut self, request: &Value, tasks: bool) -> Result<String> {
        use haru_model::field;
        if tasks && self.domain != haru_model::Domain::Tasks {
            return Err("Expected Tasks".into());
        }
        let generation = self.version()?;
        if !tasks
            && matches!(
                request["command"].as_str(),
                Some("trackHabit" | "resumeTask")
            )
        {
            return self.switch_tracking(request, generation);
        }
        let detach_children = tasks && request["command"] == "trashDetachingChildren";
        let complete_all = tasks && request["command"] == "completeAll";
        let mut normalized;
        let request = if detach_children {
            normalized = request.clone();
            normalized["command"] = "trash".into();
            &normalized
        } else if complete_all {
            normalized = request.clone();
            normalized["command"] = if request["value"]["category"] == "done" {
                "stage"
            } else {
                "complete"
            }
            .into();
            &normalized
        } else {
            request
        };
        if tasks && request["command"] == "move" {
            return self.task_move_op(request, generation);
        }
        if !tasks
            && matches!(
                request["command"].as_str(),
                Some(
                    "trashCollection"
                        | "restoreCollection"
                        | "purgeCollection"
                        | "archiveCollection"
                        | "unarchiveCollection"
                        | "moveCollection"
                        | "reorderCollections"
                )
            )
        {
            return self.collection_trash_op(request, generation);
        }
        let mut completed = false;
        let mut siblings = std::collections::HashSet::new();
        if !tasks && self.domain == haru_model::Domain::Tasks && request["command"] == "tag" {
            let tag = self.get(field(request, "name")?)?;
            if tag["retired"] == true || tag["mergedInto"].is_string() {
                return Err("This tag is archived".into());
            }
            if let Some(parent) = tag["parentID"].as_str() {
                if self.get(parent)?["exclusiveChildren"] == true {
                    for t in self.rows()?.iter().filter(|t| {
                        t["kind"] == "tag" && t["parentID"] == parent && t["id"] != tag["id"]
                    }) {
                        siblings.insert(field(t, "id")?.to_owned());
                    }
                }
            }
        }
        let mut rows = vec![];
        let mut inverse = Vec::new();
        let now = request["now"].as_f64().ok_or("Missing time")?;
        for target in request["targets"]
            .as_array()
            .filter(|v| !v.is_empty())
            .ok_or("No selection")?
        {
            let mut row = self.get(field(target, "id")?)?;
            if row["revision"] != target["revision"] {
                return Err(haru_model::Error::Conflict("Item changed. Try again."));
            }
            let before = row.clone();
            let mut event = None;
            if tasks && request["command"] == "githubState" {
                event = haru_model::rules::observe(&mut row, &request["value"])?;
                row["revision"] = row["revision"]
                    .as_i64()
                    .and_then(|n| n.checked_add(1))
                    .ok_or("Invalid revision")?
                    .into();
                row["modified"] = now.into();
            } else if !tasks && request["command"] == "link" {
                let target: Value = serde_json::from_str(field(request, "data")?)?;
                let domain = haru_model::Domain::parse(field(&target, "domain")?)?;
                let id = uuid::Uuid::parse_str(field(&target, "id")?)?
                    .hyphenated()
                    .to_string()
                    .to_uppercase();
                if domain == self.domain && id.eq_ignore_ascii_case(field(&row, "id")?) {
                    return Err("Cannot link an item to itself".into());
                }
                if domain == self.domain && domain == haru_model::Domain::Tasks {
                    let related = |source: &Value, target: &Value| {
                        source["links"]
                            .as_array()
                            .into_iter()
                            .flatten()
                            .any(|link| {
                                link["relation"] == "related"
                                    && link["target"]["domain"] == domain.name()
                                    && link["target"]["id"] == *target
                            })
                    };
                    if related(&row, &target["id"]) || related(&self.get(&id)?, &row["id"]) {
                        return Err("Tasks are already related".into());
                    }
                }
                let mut command = request.clone();
                command["data"] = serde_json::json!({
                    "source":{"domain":self.domain.name(),"id":row["id"]},
                    "id":uuid::Uuid::new_v4().to_string().to_uppercase(),
                    "target":{"domain":domain.name(),"id":id},"relation":"related"
                });
                haru_model::organization::apply(self.domain, &mut row, &command, now, rows.len())?;
            } else if !tasks {
                haru_model::organization::apply(self.domain, &mut row, request, now, rows.len())?;
            } else {
                if request["command"] == "stage" {
                    let value = &request["value"];
                    let key = field(value, "id")?;
                    let category = field(value, "category")?;
                    let valid =
                        if matches!(key, "backlog" | "ready" | "started" | "done" | "canceled") {
                            key == category
                        } else if matches!(key, "prepared") && category == "ready"
                            || matches!(key, "waiting" | "review") && category == "started"
                            || matches!(key, "duplicate") && category == "canceled"
                        {
                            true
                        } else if let Some(project) = row["collectionID"].as_str() {
                            self.effective_project(project, "workflow")?
                                .filter(|p| haru_model::workflow::has_workflow(p))
                                .and_then(|p| p["planning"]["stages"].as_array().cloned())
                                .is_some_and(|stages| {
                                    stages
                                        .iter()
                                        .any(|s| s["id"] == key && s["category"] == category)
                                })
                        } else {
                            false
                        };
                    if !valid {
                        return Err(haru_model::Error::Conflict(
                            "Workflow changed. Choose a stage in this project.",
                        ));
                    }
                }
                if request["command"] == "project" {
                    let prev_status = row["status"].clone();
                    let prev_active = row["previousActiveStatus"].clone();
                    haru_model::tasks::change(
                        &mut row,
                        field(request, "command")?,
                        now,
                        &request["value"],
                        rows.len(),
                    )?;
                    row["status"] = prev_status;
                    row["previousActiveStatus"] = prev_active;
                    let dest_stages = row["collectionID"]
                        .as_str()
                        .and_then(|pid| self.effective_project(pid, "workflow").ok().flatten())
                        .filter(|p| haru_model::workflow::has_workflow(p))
                        .and_then(|p| p["planning"]["stages"].as_array().cloned());
                    haru_model::workflow::convert_status_for_destination(
                        &mut row,
                        dest_stages.as_deref(),
                    );
                } else {
                    haru_model::tasks::change(
                        &mut row,
                        field(request, "command")?,
                        now,
                        &request["value"],
                        rows.len(),
                    )?;
                    if matches!(request["command"].as_str(), Some("complete" | "toggle")) {
                        let has_wf = row["collectionID"]
                            .as_str()
                            .and_then(|pid| self.effective_project(pid, "workflow").ok().flatten())
                            .is_some_and(|p| haru_model::workflow::has_workflow(&p));
                        if !has_wf {
                            row["status"] = Value::Null;
                            row["previousActiveStatus"] = Value::Null;
                        }
                    }
                }
            }
            if !siblings.is_empty() {
                if let Some(tags) = row["tagIDs"].as_array_mut() {
                    tags.retain(|t| !siblings.contains(t.as_str().unwrap_or("")))
                }
            }
            if tasks
                && matches!(
                    request["command"].as_str(),
                    Some(
                        "stage"
                            | "toggle"
                            | "complete"
                            | "reopen"
                            | "cancel"
                            | "githubState"
                            | "priority"
                            | "deadline"
                            | "schedule"
                            | "restore"
                            | "release"
                    )
                )
            {
                if let Some(p) = row["collectionID"]
                    .as_str()
                    .filter(|p| p.starts_with("group:"))
                {
                    let project = self.get(p)?;
                    let plan = &project["planning"];
                    let effective_rules = self.effective_project(p, "rules")?;
                    let rules_plan = effective_rules
                        .as_ref()
                        .map(|ep| &ep["planning"])
                        .unwrap_or(plan);
                    if request["value"]["category"] == "started"
                        && row["focusStart"].is_null()
                        && rules_plan["startFocus"] == true
                    {
                        row["focusStart"] = now.into();
                    }
                    if request["command"] == "stage" {
                        haru_model::stage_rules::apply(plan, &before, &mut row, now)?;
                    }
                    if request["command"] == "release"
                        && before["dependencies"] != row["dependencies"]
                        && row["waiting"] != true
                        && plan["automations"].is_array()
                    {
                        let all = self.rows()?;
                        let dag = haru_model::graph::Dependencies::new(&all);
                        let finished = all
                            .iter()
                            .filter(|v| v["completed"].is_number() && v["trashed"] == false)
                            .filter_map(|v| v["id"].as_str())
                            .collect::<std::collections::HashSet<_>>();
                        if dag.effective(&before).any(|id| !finished.contains(id))
                            && dag.effective(&row).all(|id| finished.contains(id))
                        {
                            event = Some("unblocked")
                        }
                    }
                    haru_model::rules::apply(&project, &before, &mut row, now, event)?;
                }
            }
            if tasks {
                completed |= completion_changed(&before, &row);
                haru_model::workflow::record(&before, &mut row, now);
            }
            let mut undo = reversal(&before, &row)?;
            // The user can undo the actions. Keep the observed remote state
            // so a later poll cannot immediately repeat a reverted action.
            if tasks && request["command"] == "githubState" {
                if let Some(changes) = undo["values"].as_object_mut() {
                    changes.remove("githubState");
                }
            }
            inverse.push(undo);
            rows.push(row);
        }
        if detach_children {
            let target_ids: std::collections::HashSet<String> = rows
                .iter()
                .filter_map(|r| r["id"].as_str().map(str::to_owned))
                .collect();
            for existing in self.rows()? {
                if existing.get("kind").is_some()
                    || existing["trashed"] == true
                    || existing["parentID"]
                        .as_str()
                        .is_none_or(|p| !target_ids.contains(p))
                    || rows.iter().any(|r| r["id"] == existing["id"])
                {
                    continue;
                }
                let mut detached = existing.clone();
                detached["parentID"] = Value::Null;
                haru_model::workflow::record(&existing, &mut detached, now);
                let rev = detached["revision"]
                    .as_i64()
                    .ok_or("Invalid revision")?
                    .checked_add(1)
                    .ok_or("Invalid revision")?;
                detached["modified"] = now.into();
                detached["revision"] = rev.into();
                inverse.push(reversal(&existing, &detached)?);
                rows.push(detached);
            }
        }
        if complete_all {
            self.complete_steps(&rows.clone(), &mut rows, &mut inverse, now)?;
        }
        if completed || complete_all {
            self.apply_completion(&mut rows, &mut inverse, now)?;
        }
        let token = serde_json::to_string(&inverse)?;
        self.commit_checked(&rows, false, &Value::Null, Some(generation))?;
        Ok(token)
    }

    /// Temporary guarded purge for the one authorized Journal V3 blocker.
    /// This is intentionally narrower than normal selection and is removed
    /// after the one-off local migration. It requires one readable, exact-byte
    /// awaiting-upgrade ticket whose preserved row fails the standalone-object
    /// Atomically move, reparent, update grouping properties, and/or reorder tasks
    /// relative to a stable anchor ID, producing a single reversible undo token.
    fn task_move_op(&mut self, request: &Value, generation: i64) -> Result<String> {
        use haru_model::field;
        use std::collections::{HashMap, HashSet};

        let now = request["now"].as_f64().ok_or("Missing time")?;
        let spec = request["value"].as_object().ok_or("Missing move payload")?;
        let matrix = if let Some(target) = spec.get("matrix") {
            let quadrant = target["quadrant"]
                .as_u64()
                .filter(|q| *q < 4)
                .ok_or("Invalid matrix quadrant")?;
            let end = target["dayEnd"]
                .as_f64()
                .filter(|end| *end > now)
                .ok_or("Invalid matrix day boundary")?;
            Some((quadrant as usize, end))
        } else {
            None
        };
        let raw_targets = request["targets"]
            .as_array()
            .filter(|v| !v.is_empty())
            .ok_or("No selection")?;

        let all_rows = self.rows()?;
        let mut by_id: HashMap<String, Value> = HashMap::with_capacity(all_rows.len());
        for row in all_rows {
            if let Some(id) = row["id"].as_str() {
                by_id.insert(id.to_owned(), row);
            }
        }

        // Load and verify revisions for all requested targets in caller order.
        let mut requested_ids = Vec::with_capacity(raw_targets.len());
        let mut requested_set = HashSet::new();
        for target in raw_targets {
            let id = field(target, "id")?;
            let row = by_id.get(id).ok_or("Missing item")?;
            if row["revision"] != target["revision"] {
                return Err(haru_model::Error::Conflict("Item changed. Try again."));
            }
            if row.get("kind").is_some() || row["trashed"] == true {
                return Err(haru_model::Error::Conflict("Task is no longer available."));
            }
            if requested_set.insert(id.to_owned()) {
                requested_ids.push(id.to_owned());
            }
        }

        // Normalize subtree selections: drop any target whose ancestor is also selected.
        let moving_ids: Vec<String> = requested_ids
            .into_iter()
            .filter(|id| {
                let mut cur = by_id.get(id).and_then(|r| r["parentID"].as_str());
                let mut guard = 0;
                while let Some(pid) = cur {
                    if requested_set.contains(pid) {
                        return false;
                    }
                    guard += 1;
                    if guard > 64 {
                        break;
                    }
                    cur = by_id.get(pid).and_then(|r| r["parentID"].as_str());
                }
                true
            })
            .collect();
        let moving_set: HashSet<String> = moving_ids.iter().cloned().collect();

        // Validate destination parent if reparenting.
        let has_parent = spec.contains_key("parent");
        let target_parent: Option<String> = if has_parent {
            match spec.get("parent") {
                Some(Value::String(pid)) if !pid.is_empty() => {
                    let parent_row = by_id
                        .get(pid)
                        .ok_or(haru_model::Error::Conflict("Parent task no longer exists."))?;
                    if parent_row.get("kind").is_some() || parent_row["trashed"] == true {
                        return Err(haru_model::Error::Conflict("Parent task is unavailable."));
                    }
                    // Reject dropping onto self or any descendant of a moving task.
                    let mut cur: Option<&str> = Some(pid.as_str());
                    let mut seen = HashSet::new();
                    while let Some(cid) = cur {
                        if moving_set.contains(cid) {
                            return Err(haru_model::Error::Conflict(
                                "Cannot move a task into itself or its subtask.",
                            ));
                        }
                        if !seen.insert(cid.to_owned()) {
                            return Err(haru_model::Error::Conflict("Circular task hierarchy."));
                        }
                        cur = by_id.get(cid).and_then(|r| r["parentID"].as_str());
                    }
                    Some(pid.clone())
                }
                Some(Value::Null) | None => None,
                _ => return Err("Invalid parent value".into()),
            }
        } else {
            None
        };

        // Determine if project should be aligned with new parent when not explicitly set.
        let has_project = spec.contains_key("project");
        let explicit_project = spec.get("project");
        let inherited_project: Option<Value> = if !has_project {
            target_parent
                .as_deref()
                .and_then(|pid| by_id.get(pid))
                .map(|p| p["collectionID"].clone())
        } else {
            None
        };

        // Collect modified rows keyed by id so each row gets at most one revision bump & undo entry.
        let mut modified_order: Vec<String> = Vec::new();
        let mut before_map: HashMap<String, Value> = HashMap::new();
        let mut after_map: HashMap<String, Value> = HashMap::new();

        let ensure_entry = |id: &str,
                            by_id: &HashMap<String, Value>,
                            modified_order: &mut Vec<String>,
                            before_map: &mut HashMap<String, Value>,
                            after_map: &mut HashMap<String, Value>|
         -> Result<()> {
            if !after_map.contains_key(id) {
                let row = by_id.get(id).ok_or("Missing item")?.clone();
                before_map.insert(id.to_owned(), row.clone());
                after_map.insert(id.to_owned(), row);
                modified_order.push(id.to_owned());
            }
            Ok(())
        };

        for id in &moving_ids {
            ensure_entry(
                id,
                &by_id,
                &mut modified_order,
                &mut before_map,
                &mut after_map,
            )?;
            let row = after_map.get_mut(id).ok_or("Missing item")?;

            // Apply project change first (converting status cleanly for destination workflow).
            if has_project {
                let val = explicit_project.unwrap_or(&Value::Null);
                if row["collectionID"] != *val {
                    row["milestoneID"] = Value::Null;
                    row["collectionID"] = val.clone();
                    row["project"] = serde_json::json!("");
                    let dest_stages = val
                        .as_str()
                        .and_then(|pid| self.effective_project(pid, "workflow").ok().flatten())
                        .filter(|p| haru_model::workflow::has_workflow(p))
                        .and_then(|p| p["planning"]["stages"].as_array().cloned());
                    haru_model::workflow::convert_status_for_destination(
                        row,
                        dest_stages.as_deref(),
                    );
                }
            } else if let Some(ref parent_proj) = inherited_project {
                if row["collectionID"] != *parent_proj {
                    row["milestoneID"] = Value::Null;
                    row["collectionID"] = parent_proj.clone();
                    row["project"] = serde_json::json!("");
                    let dest_stages = parent_proj
                        .as_str()
                        .and_then(|pid| self.effective_project(pid, "workflow").ok().flatten())
                        .filter(|p| haru_model::workflow::has_workflow(p))
                        .and_then(|p| p["planning"]["stages"].as_array().cloned());
                    haru_model::workflow::convert_status_for_destination(
                        row,
                        dest_stages.as_deref(),
                    );
                }
            }

            if has_parent {
                row["parentID"] = match &target_parent {
                    Some(pid) => Value::String(pid.clone()),
                    None => Value::Null,
                };
            }

            if let Some(stage_val) = spec.get("stage") {
                if !stage_val.is_null() {
                    let key = field(stage_val, "id")?;
                    let category = field(stage_val, "category")?;
                    let valid =
                        if matches!(key, "backlog" | "ready" | "started" | "done" | "canceled") {
                            key == category
                        } else if matches!(key, "prepared") && category == "ready"
                            || matches!(key, "waiting" | "review") && category == "started"
                            || matches!(key, "duplicate") && category == "canceled"
                        {
                            true
                        } else if let Some(project_id) = row["collectionID"].as_str() {
                            self.effective_project(project_id, "workflow")?
                                .filter(|p| haru_model::workflow::has_workflow(p))
                                .and_then(|p| p["planning"]["stages"].as_array().cloned())
                                .is_some_and(|stages| {
                                    stages
                                        .iter()
                                        .any(|s| s["id"] == key && s["category"] == category)
                                })
                        } else {
                            false
                        };
                    if !valid {
                        return Err(haru_model::Error::Conflict(
                            "Workflow changed. Choose a stage in this project.",
                        ));
                    }
                    haru_model::workflow::transition(row, stage_val, now)?;
                }
            }

            if let Some(section_val) = spec.get("section") {
                if section_val.is_string() || section_val.is_null() {
                    row["section"] = section_val.clone();
                }
            }

            if let Some(priority_val) = spec.get("priority") {
                row["priority"] = priority_val.clone();
            }

            if let Some((destination, end)) = matrix {
                // Only change axes crossed by this task, preserving overdue dates and high priorities.
                let source = haru_model::productivity::quadrant(row, end);
                if source % 2 != destination % 2 {
                    let date = if destination % 2 == 0 {
                        haru_model::task_date::read(&serde_json::json!({"date":now}))?
                    } else {
                        None
                    };
                    haru_model::task_date::set(row, date)?;
                }
                if (source < 2) != (destination < 2) {
                    row["priority"] = if destination < 2 { 2.into() } else { 1.into() };
                    if destination >= 2 {
                        row["pinned"] = false.into();
                    }
                }
            }

            if let Some(schedule_val) = spec.get("schedule") {
                let mut date = if schedule_val.is_number() {
                    haru_model::task_date::read(&serde_json::json!({"date":schedule_val}))?
                } else {
                    serde_json::from_value(schedule_val.clone())?
                };
                if let (Some(old), Some(target)) =
                    (haru_model::task_date::read(row)?, date.as_mut())
                {
                    if old.end.is_some() && !target.timed() {
                        let last = old.due() - if old.timed() { 0.001 } else { 0. };
                        let days = old.days_until(last)?;
                        target.end = Some(target.shifted(target.start, days)?);
                        target.kind = haru_model::task_date::Kind::DayRange;
                    }
                }
                haru_model::task_date::set(row, date)?;
                row["someday"] = serde_json::json!(false);
            }

            if let Some(milestone_val) = spec.get("milestone") {
                row["milestoneID"] = milestone_val.clone();
            }
        }

        // Resolve anchor-based sibling ordering if requested.
        if let Some(order_field) = spec.get("orderField").and_then(|v| v.as_str()) {
            let json_key = match order_field {
                "position" => "position",
                "rank" => "todayRank",
                "listRank" => "listRank",
                "boardRank" => "boardRank",
                _ => return Err("Invalid order field".into()),
            };
            let anchor_id = spec.get("anchorID").and_then(|v| v.as_str());
            let after = spec.get("after").and_then(|v| v.as_bool()).unwrap_or(false);

            let effective_parent = if has_parent {
                target_parent.as_deref()
            } else {
                moving_ids
                    .first()
                    .and_then(|id| after_map.get(id))
                    .and_then(|r| r["parentID"].as_str())
            };
            let project = moving_ids
                .first()
                .and_then(|id| after_map.get(id))
                .and_then(|row| row["collectionID"].as_str());
            // Board columns order cards independently of the list hierarchy.
            // Project positions belong to one collection. Manual list ranks
            // can span projects, but only among siblings.
            let in_scope = |row: &Value| {
                row.get("kind").is_none()
                    && row["trashed"] != true
                    && (json_key == "boardRank" || row["parentID"].as_str() == effective_parent)
                    && (json_key != "position" || row["collectionID"].as_str() == project)
            };
            let mut siblings: Vec<String> = Vec::new();
            let mut seen_sib = HashSet::new();
            let hint = spec.get("siblingIDs").and_then(Value::as_array);
            // An explicit append must include children hidden by folds or filters.
            let append = anchor_id.is_none() && after && json_key != "boardRank";
            if let Some(hint) = hint.filter(|_| !append) {
                for sid in hint.iter().filter_map(Value::as_str) {
                    if !moving_set.contains(sid)
                        && by_id.get(sid).is_some_and(in_scope)
                        && seen_sib.insert(sid.to_owned())
                    {
                        siblings.push(sid.to_owned());
                    }
                }
            } else {
                let mut pool: Vec<(&String, u64)> = by_id
                    .iter()
                    .filter(|(id, r)| !moving_set.contains(*id) && in_scope(r))
                    .map(|(id, r)| (id, r[json_key].as_u64().unwrap_or(u64::MAX)))
                    .collect();
                // Match the planner's tie-breaks before assigning ranks to
                // unranked children, preserving their existing relative order.
                let date = |id: &String| {
                    haru_model::organization::schedule(&by_id[id], now).unwrap_or(f64::INFINITY)
                };
                pool.sort_unstable_by(|(a, ar), (b, br)| {
                    ar.cmp(br)
                        .then_with(|| {
                            if json_key == "position" {
                                std::cmp::Ordering::Equal
                            } else {
                                (by_id[*b]["pinned"] == true)
                                    .cmp(&(by_id[*a]["pinned"] == true))
                                    .then_with(|| date(a).total_cmp(&date(b)))
                            }
                        })
                        .then_with(|| a.cmp(b))
                });
                for (id, _) in pool {
                    if seen_sib.insert(id.clone()) {
                        siblings.push(id.clone());
                    }
                }
            }

            let insert_idx = if let Some(aid) = anchor_id {
                if let Some(pos) = siblings.iter().position(|s| s == aid) {
                    if after {
                        pos + 1
                    } else {
                        pos
                    }
                } else if json_key == "boardRank" {
                    siblings.len()
                } else {
                    return Err(haru_model::Error::Conflict("Destination task changed."));
                }
            } else if after {
                siblings.len()
            } else {
                0
            };

            let mut reordered = siblings;
            reordered.splice(insert_idx..insert_idx, moving_ids.iter().cloned());

            let (start, base, step, end) = if spec.get("siblingIDs").is_some_and(Value::is_array) {
                let ranks: Vec<_> = reordered
                    .iter()
                    .map(|id| by_id[id][json_key].as_u64())
                    .collect();
                move_ranks(&ranks, insert_idx, moving_ids.len())
            } else {
                // Legacy callers without a viewport expect dense positions.
                (0, 0, 1, reordered.len())
            };
            for (idx, id) in reordered[start..end].iter().enumerate() {
                let new_rank = serde_json::json!(base + step * idx as u64);
                let current_val = after_map
                    .get(id)
                    .or_else(|| by_id.get(id))
                    .map(|r| &r[json_key]);
                if current_val != Some(&new_rank) {
                    ensure_entry(
                        id,
                        &by_id,
                        &mut modified_order,
                        &mut before_map,
                        &mut after_map,
                    )?;
                    if let Some(row) = after_map.get_mut(id) {
                        row[json_key] = new_rank;
                    }
                }
            }
        }

        // Finalize revisions, workflow rules, and build single atomic undo token.
        let mut rows = Vec::new();
        let mut inverse = Vec::new();
        let mut completed = false;

        for id in modified_order {
            let before = before_map.remove(&id).ok_or("Missing before")?;
            let mut row = after_map.remove(&id).ok_or("Missing after")?;
            if before == row {
                continue;
            }
            let rev = row["revision"].as_i64().ok_or("Missing revision")?;
            row["modified"] = serde_json::json!(now);
            row["revision"] = serde_json::json!(rev.checked_add(1).ok_or("Invalid revision")?);

            if let Some(p) = row["collectionID"]
                .as_str()
                .filter(|p| p.starts_with("group:"))
            {
                if let Some(project) = by_id.get(p) {
                    let plan = &project["planning"];
                    let effective_rules = self.effective_project(p, "rules")?;
                    let rules_plan = effective_rules
                        .as_ref()
                        .map(|ep| &ep["planning"])
                        .unwrap_or(plan);
                    if let Some(stage_val) = spec.get("stage") {
                        if stage_val["category"] == "started"
                            && row["focusStart"].is_null()
                            && rules_plan["startFocus"] == true
                        {
                            row["focusStart"] = now.into();
                        }
                        if !stage_val.is_null() {
                            haru_model::stage_rules::apply(plan, &before, &mut row, now)?;
                        }
                    }
                    haru_model::rules::apply(project, &before, &mut row, now, None)?;
                }
            }

            completed |= completion_changed(&before, &row);
            haru_model::workflow::record(&before, &mut row, now);
            inverse.push(reversal(&before, &row)?);
            rows.push(row);
        }

        if rows.is_empty() {
            return Ok(serde_json::to_string(&inverse)?);
        }
        if spec.get("completeAll").and_then(Value::as_bool) == Some(true) {
            let roots: Vec<_> = rows
                .iter()
                .filter(|row| requested_set.contains(row["id"].as_str().unwrap_or("")))
                .cloned()
                .collect();
            self.complete_steps(&roots, &mut rows, &mut inverse, now)?;
            completed = true;
        }
        if completed {
            self.apply_completion(&mut rows, &mut inverse, now)?;
        }
        let token = serde_json::to_string(&inverse)?;
        self.commit_checked(&rows, false, &Value::Null, Some(generation))?;
        Ok(token)
    }

    fn collection_trash_op(&mut self, request: &Value, generation: i64) -> Result<String> {
        use haru_model::{
            field,
            hierarchy::{ListTree, MAX_LIST_DEPTH},
            organization,
        };
        let cmd = field(request, "command")?;
        let now = request["now"].as_f64().ok_or("Missing time")?;
        let primary = organization::primary(self.domain);
        let all = self.rows()?;
        let mut seen = std::collections::HashSet::new();
        let mut rows = Vec::new();
        let mut inverse = Vec::new();

        if cmd == "reorderCollections" {
            if self.domain != haru_model::Domain::Tasks {
                return Err("List ordering is only supported for Tasks".into());
            }
            let targets = request["targets"]
                .as_array()
                .filter(|v| !v.is_empty())
                .ok_or("No selection")?;
            for (idx, target) in targets.iter().enumerate() {
                let id = field(target, "id")?;
                let before = self.get(id)?;
                if before["revision"] != target["revision"] {
                    return Err(haru_model::Error::Conflict("List changed. Try again."));
                }
                if before["kind"].as_str() != Some(primary) || before["purged"] == true {
                    return Err("List is unavailable".into());
                }
                let mut after = before.clone();
                after["position"] = serde_json::json!(idx as u64);
                let rev = before["revision"]
                    .as_i64()
                    .and_then(|n| n.checked_add(1))
                    .ok_or("Invalid revision")?;
                after["revision"] = rev.into();
                inverse.push(reversal(&before, &after)?);
                rows.push(after);
            }
            let token = serde_json::to_string(&inverse)?;
            self.commit_checked(&rows, false, &Value::Null, Some(generation))?;
            return Ok(token);
        }

        let disposition = request["data"].as_str().unwrap_or("subtree");

        for target in request["targets"]
            .as_array()
            .filter(|v| !v.is_empty())
            .ok_or("No selection")?
        {
            let root_id = field(target, "id")?.to_owned();
            let root = self.get(&root_id)?;
            if root["revision"] != target["revision"] {
                return Err(haru_model::Error::Conflict(
                    "Collection changed. Try again.",
                ));
            }
            let habit = root["kind"] == "habit"
                && matches!(
                    cmd,
                    "trashCollection" | "restoreCollection" | "purgeCollection"
                );
            if (!habit && root["kind"].as_str() != Some(primary)) || root["purged"] == true {
                return Err("Collection is unavailable".into());
            }

            // Gather root and any descendant collections.
            let mut group_ids = std::collections::HashSet::from([root_id.clone()]);
            let mut changed = true;
            while changed {
                changed = false;
                for r in &all {
                    if r["kind"].as_str() == Some(primary) && r["purged"] != true {
                        if let (Some(id), Some(parent)) = (r["id"].as_str(), r["parentID"].as_str())
                        {
                            if group_ids.contains(parent) && group_ids.insert(id.to_owned()) {
                                changed = true;
                            }
                        }
                    }
                }
            }

            let mut bump = |before: &Value, mut after: Value| -> Result<()> {
                let id = field(before, "id")?.to_owned();
                if !seen.insert(id) {
                    return Ok(());
                }
                let rev = before["revision"]
                    .as_i64()
                    .and_then(|n| n.checked_add(1))
                    .ok_or("Invalid revision")?;
                after["revision"] = rev.into();
                if before.get("kind").is_none() {
                    after["modified"] = now.into();
                }
                if cmd != "purgeCollection" {
                    inverse.push(reversal(before, &after)?);
                }
                rows.push(after);
                Ok(())
            };

            match cmd {
                "moveCollection" => {
                    if self.domain != haru_model::Domain::Tasks {
                        return Err("Moving lists is only supported for Tasks".into());
                    }
                    let dest = request["name"].as_str().filter(|s| !s.is_empty());
                    let tree = ListTree::from_rows(&all);
                    tree.validate_move(&root_id, dest)?;
                    let opts: Value = request["data"]
                        .as_str()
                        .and_then(|s| serde_json::from_str(s).ok())
                        .unwrap_or(Value::Null);
                    let mut next_root = root.clone();
                    next_root["parentID"] =
                        dest.map(|d| serde_json::json!(d)).unwrap_or(Value::Null);
                    if let Some(pos) = opts["position"].as_u64() {
                        next_root["position"] = serde_json::json!(pos);
                    }
                    bump(&root, next_root)?;
                    if let Some(order) = opts["siblingOrder"].as_array() {
                        for (idx, item) in order.iter().enumerate() {
                            let Some(sib_id) = item.as_str() else {
                                continue;
                            };
                            if sib_id == root_id {
                                continue;
                            }
                            if let Some(sib) = all.iter().find(|r| {
                                r["id"].as_str() == Some(sib_id)
                                    && r["kind"].as_str() == Some(primary)
                                    && r["purged"] != true
                            }) {
                                let mut next_sib = sib.clone();
                                next_sib["position"] = serde_json::json!(idx as u64);
                                bump(sib, next_sib)?;
                            }
                        }
                    }
                }
                "archiveCollection" => {
                    if self.domain != haru_model::Domain::Tasks {
                        return Err("Archiving lists is only supported for Tasks".into());
                    }
                    if root["archived"] == true {
                        return Err("List is already archived".into());
                    }
                    let mut next_root = root.clone();
                    next_root["archived"] = serde_json::json!(true);
                    next_root["archivedWith"] = Value::Null;
                    bump(&root, next_root)?;

                    if disposition == "promoteChildren" {
                        let promoted_parent = root["parentID"].clone();
                        for r in &all {
                            if r["kind"].as_str() == Some(primary)
                                && r["purged"] != true
                                && r["trashed"] != true
                                && r["archived"] != true
                                && r["parentID"].as_str() == Some(root_id.as_str())
                            {
                                let mut next = r.clone();
                                next["parentID"] = promoted_parent.clone();
                                bump(r, next)?;
                            }
                        }
                    } else {
                        for r in &all {
                            if r["purged"] == true || r["trashed"] == true || r["archived"] == true
                            {
                                continue;
                            }
                            let Some(id) = r["id"].as_str() else { continue };
                            if id == root_id {
                                continue;
                            }
                            if r["kind"].as_str() == Some(primary) && group_ids.contains(id) {
                                let mut next = r.clone();
                                next["archived"] = serde_json::json!(true);
                                next["archivedWith"] = serde_json::json!(root_id);
                                bump(r, next)?;
                            }
                        }
                    }
                }
                "unarchiveCollection" => {
                    if self.domain != haru_model::Domain::Tasks {
                        return Err("Unarchiving lists is only supported for Tasks".into());
                    }
                    if root["archived"] != true {
                        return Err("List is not archived".into());
                    }
                    let mut next_root = root.clone();
                    next_root["archived"] = serde_json::json!(false);
                    next_root["archivedWith"] = Value::Null;
                    if let Some(parent_id) = root["parentID"].as_str() {
                        let active_tree = ListTree::from_rows(&all);
                        let restored_tree = ListTree::build(&all, true);
                        let height = restored_tree.subtree_height(&root_id).max(1);
                        if !active_tree.contains(parent_id)
                            || active_tree.depth(parent_id) + height > MAX_LIST_DEPTH
                        {
                            next_root["parentID"] = Value::Null;
                        }
                    }
                    bump(&root, next_root)?;

                    for r in &all {
                        if r["purged"] == true || r["trashed"] == true || r["archived"] != true {
                            continue;
                        }
                        let Some(id) = r["id"].as_str() else { continue };
                        if id == root_id {
                            continue;
                        }
                        if r["archivedWith"].as_str() == Some(root_id.as_str()) {
                            let mut next = r.clone();
                            next["archived"] = serde_json::json!(false);
                            next["archivedWith"] = Value::Null;
                            bump(r, next)?;
                        }
                    }
                }
                "trashCollection" => {
                    if root["trashed"] == true {
                        return Err("Collection is already in Trash".into());
                    }
                    let mut next_root = root.clone();
                    next_root["trashed"] = serde_json::json!(true);
                    next_root["deletedAt"] = serde_json::json!(now);
                    next_root["trashedWith"] = Value::Null;
                    bump(&root, next_root)?;

                    if disposition == "promoteChildren" {
                        let promoted_parent = root["parentID"].clone();
                        for r in &all {
                            if r["purged"] == true || r["trashed"] == true {
                                continue;
                            }
                            let Some(id) = r["id"].as_str() else { continue };
                            if id == root_id {
                                continue;
                            }
                            if r["kind"].as_str() == Some(primary)
                                && r["parentID"].as_str() == Some(root_id.as_str())
                            {
                                let mut next = r.clone();
                                next["parentID"] = promoted_parent.clone();
                                bump(r, next)?;
                            } else if r.get("kind").is_none()
                                && r["collectionID"].as_str() == Some(root_id.as_str())
                            {
                                let mut next = r.clone();
                                next["trashed"] = serde_json::json!(true);
                                next["deletedAt"] = serde_json::json!(now);
                                next["trashedWith"] = serde_json::json!(root_id);
                                bump(r, next)?;
                            }
                        }
                    } else {
                        for r in &all {
                            if r["purged"] == true || r["trashed"] == true {
                                continue;
                            }
                            let Some(id) = r["id"].as_str() else { continue };
                            if id == root_id {
                                continue;
                            }
                            let is_child_group =
                                r["kind"].as_str() == Some(primary) && group_ids.contains(id);
                            let is_member_item = r.get("kind").is_none()
                                && r["collectionID"]
                                    .as_str()
                                    .is_some_and(|cid| group_ids.contains(cid));
                            if is_child_group || is_member_item {
                                let mut next = r.clone();
                                next["trashed"] = serde_json::json!(true);
                                next["deletedAt"] = serde_json::json!(now);
                                next["trashedWith"] = serde_json::json!(root_id);
                                bump(r, next)?;
                            }
                        }
                    }
                }
                "restoreCollection" => {
                    if root["trashed"] != true {
                        return Err("Collection is not in Trash".into());
                    }
                    let mut next_root = root.clone();
                    next_root["trashed"] = serde_json::json!(false);
                    next_root["deletedAt"] = Value::Null;
                    next_root["trashedWith"] = Value::Null;
                    if let Some(parent_id) = root["parentID"].as_str() {
                        let parent_active = all.iter().any(|r| {
                            r["id"].as_str() == Some(parent_id)
                                && r["trashed"] != true
                                && r["purged"] != true
                                && r["archived"] != true
                        });
                        if !parent_active {
                            next_root["parentID"] = Value::Null;
                        } else if self.domain == haru_model::Domain::Tasks {
                            let active_tree = ListTree::from_rows(&all);
                            // Estimate restored subtree height from root + trashedWith descendants.
                            let mut restored_nodes: Vec<Value> = all
                                .iter()
                                .filter(|r| {
                                    r["kind"].as_str() == Some(primary)
                                        && (r["id"].as_str() == Some(root_id.as_str())
                                            || r["trashedWith"].as_str() == Some(root_id.as_str()))
                                })
                                .cloned()
                                .collect();
                            for n in &mut restored_nodes {
                                n["trashed"] = serde_json::json!(false);
                            }
                            let sub_tree = ListTree::from_rows(&restored_nodes);
                            let height = sub_tree.subtree_height(&root_id).max(1);
                            if !active_tree.contains(parent_id)
                                || active_tree.depth(parent_id) + height > MAX_LIST_DEPTH
                            {
                                next_root["parentID"] = Value::Null;
                            }
                        }
                    }
                    bump(&root, next_root)?;

                    for r in &all {
                        if r["purged"] == true || r["trashed"] != true {
                            continue;
                        }
                        let Some(id) = r["id"].as_str() else { continue };
                        if id == root_id {
                            continue;
                        }
                        let trashed_with_root = r["trashedWith"].as_str() == Some(root_id.as_str());
                        if trashed_with_root {
                            let mut next = r.clone();
                            next["trashed"] = serde_json::json!(false);
                            next["deletedAt"] = Value::Null;
                            next["trashedWith"] = Value::Null;
                            bump(r, next)?;
                        }
                    }
                }
                "purgeCollection" => {
                    if root["trashed"] != true {
                        return Err(
                            "Move the collection to Trash before permanently deleting it".into(),
                        );
                    }
                    let mut next_root = root.clone();
                    if habit {
                        if let Some(id) = root["habit"]["sourceTask"].as_str() {
                            if let Some(task) = all
                                .iter()
                                .find(|r| r["id"] == id && r["habitOwner"] == root_id)
                            {
                                let mut next = task.clone();
                                next.as_object_mut().unwrap().remove("habitOwner");
                                organization::purge_entity(&mut next);
                                bump(task, next)?;
                            }
                        }
                        next_root["habit"] = Value::Null;
                        for record in &all {
                            if record["kind"] == "habitDay"
                                && record["checkIn"]["habitID"] == root_id
                            {
                                let mut tombstone = record.clone();
                                tombstone["checkIn"] = Value::Null;
                                tombstone["purged"] = true.into();
                                tombstone["name"] = "Deleted".into();
                                bump(record, tombstone)?;
                            }
                        }
                    }
                    organization::purge_collection(&mut next_root);
                    bump(&root, next_root)?;

                    for r in &all {
                        if r["purged"] == true || r["trashed"] != true {
                            continue;
                        }
                        let Some(id) = r["id"].as_str() else { continue };
                        if id == root_id {
                            continue;
                        }
                        let is_child_group =
                            r["kind"].as_str() == Some(primary) && group_ids.contains(id);
                        let is_member_item = r.get("kind").is_none()
                            && (r["trashedWith"].as_str() == Some(root_id.as_str())
                                || r["collectionID"]
                                    .as_str()
                                    .is_some_and(|cid| group_ids.contains(cid)));
                        if is_child_group {
                            let mut next = r.clone();
                            organization::purge_collection(&mut next);
                            bump(r, next)?;
                        } else if is_member_item {
                            let mut next = r.clone();
                            organization::purge_entity(&mut next);
                            bump(r, next)?;
                        }
                    }
                }
                _ => return Err("Unsupported collection trash command".into()),
            }
        }

        let token = serde_json::to_string(&inverse)?;
        self.commit_checked(&rows, false, &Value::Null, Some(generation))?;
        Ok(token)
    }

    // Undo is a new local write, including normal validation, Loro updates and
    // outbox delivery. A later edit to any participant invalidates the batch.
    pub fn reverse_selection(&mut self, data: &str, now: f64) -> Result<String> {
        let patches: Vec<Value> = serde_json::from_str(data)?;
        if patches.is_empty() {
            return Err("No selection".into());
        }
        let mut inverse = Vec::new();
        let mut rows = Vec::new();
        for patch in patches {
            let current = self.get(haru_model::field(&patch, "id")?)?;
            if current["revision"] != patch["revision"] || current["purged"] == true {
                return Err(haru_model::Error::Conflict(
                    "Cannot undo because an item changed.",
                ));
            }
            let mut row = current.clone();
            for (key, value) in patch["values"].as_object().ok_or("Missing changes")? {
                // A recurring task can reset checklist marks. Permit just that
                // transformation in either direction, never arbitrary text edits.
                if key == "body"
                    && self.domain == haru_model::Domain::Tasks
                    && current["recurrence"]["reset"] == true
                    && patch["values"]["recurrence"].is_object()
                {
                    let prior = haru_model::field(value, "prior")?;
                    let body = haru_model::field(&current, "body")?;
                    if haru_model::recurrence::reset(prior) == body
                        || haru_model::recurrence::reset(body) == prior
                    {
                        row["body"] = prior.into();
                        continue;
                    }
                }
                if matches!(
                    key.as_str(),
                    "kind" | "id" | "body" | "revision" | "modified"
                ) {
                    return Err("Invalid undo field".into());
                }
                let entry = value.as_object().ok_or("Invalid undo value")?;
                if (key == "board" && entry.contains_key("cards"))
                    || (key == "attachments" && entry.contains_key("items"))
                {
                    let slot = if key == "board" { "cards" } else { "items" };
                    let changes = entry[slot]
                        .as_object()
                        .ok_or("Invalid collection changes")?;
                    let map = row[key].as_object_mut().ok_or("Missing collection")?;
                    for (id, item) in changes {
                        if item.is_null() {
                            map.remove(id);
                        } else {
                            map.insert(id.clone(), item.clone());
                        }
                    }
                } else if let Some(prior) = entry.get("prior") {
                    row[key] = prior.clone();
                } else {
                    row.as_object_mut().ok_or("Missing item")?.remove(key);
                }
            }
            row["revision"] = current["revision"]
                .as_i64()
                .and_then(|r| r.checked_add(1))
                .ok_or("Invalid revision")?
                .into();
            if current.get("kind").is_none() {
                row["modified"] = now.into();
            }
            inverse.push(reversal(&current, &row)?);
            rows.push(row);
        }
        let token = serde_json::to_string(&inverse)?;
        self.commit_rows(&rows, false, &Value::Null)?;
        Ok(token)
    }
    pub fn restructure(&mut self, v: &Value) -> Result<String> {
        if self.domain != haru_model::Domain::Tasks {
            return Err("Expected Tasks".into());
        }
        let version = self.version()?;
        let (id, rows) = haru_model::workflow::restructure(self.rows()?, v, || {
            uuid::Uuid::new_v4().to_string().to_uppercase()
        })?;
        self.commit_checked(&rows, false, &Value::Null, Some(version))?;
        Ok(id)
    }
    pub fn project(&mut self, v: &Value) -> Result<()> {
        if self.domain != haru_model::Domain::Tasks {
            return Err("Expected Tasks".into());
        }
        let version = self.version()?;
        let project = self.get(haru_model::field(v, "projectID")?)?;
        let (items, _) = haru_model::organization::catalog(self.domain, self.rows()?);
        let rows = if matches!(v["command"].as_str(), Some("saveTemplate" | "instantiate")) {
            haru_model::projects::template(project, items, v, || {
                uuid::Uuid::new_v4().to_string().to_uppercase()
            })?
        } else {
            haru_model::projects::operation(project, items, v)?
        };
        self.commit_checked(&rows, false, &Value::Null, Some(version))
    }
    pub fn extract(&mut self, request: &Value) -> Result<()> {
        if self.domain != haru_model::Domain::Notes {
            return Err("Expected Notes".into());
        }
        let original = self.get(haru_model::field(request, "id")?)?;
        let pair = haru_model::notes::extract(original, request)?;
        self.commit_rows(&pair, false, &Value::Null)
    }
    pub fn capture(&mut self, v: &Value) -> Result<Vec<Value>> {
        let original = v["id"].as_str().map(|id| self.get(id)).transpose()?;
        let (mut rows, files) = crate::portable::capture(self.domain, original, v)?;
        if rows.iter().any(|r| r.get("_import").is_some()) {
            let generation = self.version()?;
            let rich_input = rows.iter().any(|r| r["_import"]["richInput"] == true);
            let mut groups =
                crate::import_catalog::decorate(self.domain, &mut rows, &self.rows()?)?;
            if rich_input {
                for row in &mut rows {
                    if row.get("richVersion").is_none() {
                        haru_model::rich::Fragment::from_row(row)?.write_document(row)?;
                    }
                }
            }
            for group in &mut groups {
                group["created"] = v["now"].clone();
            }
            let count = groups.len();
            groups.extend(rows);
            let ids = groups[count..]
                .iter()
                .map(|row| haru_model::field(row, "id").map(str::to_owned))
                .collect::<Result<Vec<_>>>()?;
            self.commit_checked(&groups, false, &files, Some(generation))?;
            return ids.iter().map(|id| self.get(id)).collect();
        }
        let ids = rows
            .iter()
            .map(|row| haru_model::field(row, "id").map(str::to_owned))
            .collect::<Result<Vec<_>>>()?;
        self.commit_rows(&rows, false, &files)?;
        ids.iter().map(|id| self.get(id)).collect()
    }
    pub fn create_tasks(&mut self, rows: &[Value]) -> Result<()> {
        self.create_tasks_idempotent(rows, None)?;
        Ok(())
    }
    pub fn create_tasks_idempotent(
        &mut self,
        rows: &[Value],
        request_id: Option<&str>,
    ) -> Result<bool> {
        self.create_tasks_with_undo(rows, request_id, &mut Vec::new())
    }
    pub fn create_tasks_with_undo(
        &mut self,
        rows: &[Value],
        request_id: Option<&str>,
        inverse: &mut Vec<Value>,
    ) -> Result<bool> {
        self.create_tasks_with_media(rows, request_id, inverse, &Value::Null)
    }

    pub fn create_tasks_with_media(
        &mut self,
        rows: &[Value],
        request_id: Option<&str>,
        inverse: &mut Vec<Value>,
        media: &Value,
    ) -> Result<bool> {
        if self.domain != haru_model::Domain::Tasks
            || rows.is_empty()
            || rows.iter().any(|r| {
                r["revision"] != 1
                    || r.get("kind").is_some()
                    || r["title"].as_str().is_none_or(|s| s.trim().is_empty())
            })
        {
            return Err("Expected new tasks".into());
        }
        let generation = self.version()?;
        let mut batch = rows.to_vec();
        if rows.iter().any(|r| r["parentID"].is_string()) {
            let all = self.rows()?;
            let now = rows[0]["modified"].as_f64().unwrap_or_default();
            haru_model::workflow::reopen_ancestors(&all, &mut batch, now)?;
            for next in &batch[rows.len()..] {
                let old = all
                    .iter()
                    .find(|r| r["id"] == next["id"])
                    .ok_or("Missing parent")?;
                inverse.push(reversal(old, next)?);
            }
        }
        if let Some(id) = request_id.filter(|s| !s.is_empty()) {
            uuid::Uuid::parse_str(id)?;
            let prior: Option<String> = self
                .db
                .query_row(
                    "SELECT entity FROM capture_receipts WHERE id=?",
                    [id],
                    |r| r.get(0),
                )
                .optional()?;
            if prior.is_some() {
                return Ok(false);
            }
            let ids: Vec<&str> = rows.iter().filter_map(|r| r["id"].as_str()).collect();
            let digest = haru_replica::key(serde_json::to_string(&ids)?.as_bytes());
            self.commit_receipted(&batch, false, media, Some(generation), Some((id, &digest)))?;
            return Ok(true);
        }
        self.commit_checked(&batch, false, media, Some(generation))?;
        Ok(true)
    }
    pub fn import_archive(&mut self, archive: &Value) -> Result<()> {
        if archive["domain"] != self.domain.name() || archive["format"] != 1 {
            return Err("Incompatible Haru archive".into());
        }
        let mut rows = vec![];
        for key in ["groups", "items"] {
            for value in archive[key].as_array().ok_or("Missing archive section")? {
                if !value.is_object() || value.get("kind").is_some() != (key == "groups") {
                    return Err("Invalid archive section".into());
                }
                let mut row = value.clone();
                row["revision"] = Value::from(1);
                rows.push(row);
            }
        }
        self.commit_rows(&rows, true, &archive["media"])
    }
    fn commit_rows(&mut self, rows: &[Value], importing: bool, media: &Value) -> Result<()> {
        self.commit_checked(rows, importing, media, None)
    }
    fn commit_checked(
        &mut self,
        rows: &[Value],
        importing: bool,
        media: &Value,
        expected: Option<i64>,
    ) -> Result<()> {
        self.commit_receipted(rows, importing, media, expected, None)
    }
    pub(crate) fn commit_receipted(
        &mut self,
        rows: &[Value],
        importing: bool,
        media: &Value,
        expected: Option<i64>,
        receipt: Option<(&str, &str)>,
    ) -> Result<()> {
        self.commit_inner(rows, importing, media, expected, receipt, None)
    }

    fn commit_inner(
        &mut self,
        rows: &[Value],
        importing: bool,
        media: &Value,
        expected: Option<i64>,
        receipt: Option<(&str, &str)>,
        board_keys: Option<&[String]>,
    ) -> Result<()> {
        debug_assert!(
            board_keys.is_none()
                || (self.domain == haru_model::Domain::Notes
                    && rows.len() == 1
                    && expected.is_some()
                    && !importing)
        );
        let table = self.table;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        if let Some(expected) = expected {
            let version: i64 =
                tx.query_row("SELECT generation FROM transport", [], |r| r.get(0))?;
            if expected != version {
                return Err(haru_model::Error::Conflict("Library changed. Try again."));
            }
        }
        let prepared;
        let rows = if self.domain == haru_model::Domain::Tasks {
            prepared = crate::identifiers::prepare(&tx, rows, importing)?;
            prepared.as_ref()
        } else {
            rows
        };
        let mut materialized = Vec::with_capacity(rows.len());
        for row in rows {
            let mut next = row.clone();
            if next.get("kind").is_none() {
                if let Some(id) = next["id"].as_str() {
                    let prior: Option<String> = tx
                        .query_row(&format!("SELECT data FROM {table} WHERE id=?"), [id], |r| {
                            r.get(0)
                        })
                        .optional()?;
                    if let Some(stored) = prior
                        .as_deref()
                        .and_then(|raw| serde_json::from_str::<Value>(raw).ok())
                        .filter(|stored| stored["richVersion"] == 3)
                    {
                        if next["richVersion"] != 3 {
                            if next["richVersion"] == 2 {
                                return Err("A V3 document cannot be overwritten by a legacy document write".into());
                            }
                            let plain_body_write = next.get("richVersion").is_none()
                                && next.get("richBlocks").is_none()
                                && next.get("richRuns").is_none();
                            if plain_body_write && next["body"] != stored["body"] {
                                let semantic: haru_model::editor_v3::DocumentV3 =
                                    serde_json::from_value(stored["richDocumentV3"].clone())?;
                                if !plain_v3_document(&semantic) {
                                    return Err(
                                        "Plain text cannot replace a formatted V3 document".into(),
                                    );
                                }
                                let body = next["body"].as_str().ok_or("Missing body")?.to_owned();
                                for key in ["body", "richVersion", "richBlocks", "richDocumentV3"] {
                                    if let Some(value) = stored.get(key) {
                                        next[key] = value.clone();
                                    }
                                }
                                haru_model::rich::replace_plain_text(&mut next, &body)?;
                            } else {
                                let blocks_unchanged = next.get("richBlocks").is_none()
                                    || next["richBlocks"] == stored["richBlocks"];
                                if next["body"] != stored["body"] || !blocks_unchanged {
                                    return Err("A V3 document cannot be overwritten by a legacy document write".into());
                                }
                                for key in ["body", "richVersion", "richBlocks", "richDocumentV3"] {
                                    if let Some(value) = stored.get(key) {
                                        next[key] = value.clone();
                                    } else if let Some(object) = next.as_object_mut() {
                                        object.remove(key);
                                    }
                                }
                            }
                        }
                    }
                }
                if next["richVersion"] != 3 {
                    haru_model::rich::upgrade_document(&mut next)?;
                }
            }
            if next.get("richVersion") == Some(&Value::from(3)) {
                let semantic: haru_model::editor_v3::DocumentV3 =
                    serde_json::from_value(next["richDocumentV3"].clone())?;
                haru_model::editor_v3::validate(&semantic)?;
                next.as_object_mut()
                    .ok_or("Invalid entity")?
                    .remove("richBlocks");
                if let Some(blocks) = haru_model::editor_v3::v2::project_to_v2(
                    &semantic,
                    next["body"].as_str().ok_or("Missing body")?,
                )? {
                    next["richBlocks"] = blocks;
                }
            }
            materialized.push(next);
        }
        let rows = materialized.as_slice();
        let deferred = importing || expected.is_some() && rows.iter().all(|r| r["revision"] == 1);
        if importing {
            let bound: bool =
                tx.query_row("SELECT account IS NOT NULL FROM transport", [], |r| {
                    r.get(0)
                })?;
            if bound {
                return Err("Restore into a local library before enabling sync".into());
            }
        }
        if self.domain == haru_model::Domain::Tasks {
            check_task_hierarchy(&tx, rows)?;
        }
        crate::media::write(&tx, self.domain, rows, media, importing)?;
        for v in rows {
            let (id, rev) = validate(self.domain, v)?;
            if let Some(origin) = &self.automation {
                origin.check(&tx, table, self.domain, v, id, rev)?;
                origin.record(&tx, id, rev)?;
            }
            // A typed board edit cannot change collection, tag, or task edges.
            // Its revision and generation still have to match under this lock.
            if !deferred && board_keys.is_none() {
                check_edges(&tx, table, self.domain, v, false, &mut None)?;
            }
            let data = v.to_string();
            let count = if rev == 1 {
                tx.execute(
                    &format!("INSERT INTO {table} VALUES(?1,1,?2)"),
                    params![id, data],
                )?
            } else {
                tx.execute(
                    &format!(
                        "UPDATE {table} SET revision=?2,data=?3 WHERE id=?1 AND revision=?2-1"
                    ),
                    params![id, rev, data],
                )?
            };
            if count != 1 {
                return Err(
                    "This item changed elsewhere. Export your draft before reopening.".into(),
                );
            }
            // Search terms come from title, aliases, body and attachments.
            if board_keys.is_none() {
                crate::search::update(&tx, v)?;
            }
            if v["purged"] == true {
                tx.execute("DELETE FROM rich_original WHERE entity=?1", [id])?;
                tx.execute("DELETE FROM history WHERE entity=?1", [id])?;
            }
            crate::replication::local_change(&tx, self.domain, self.peer, id, v, board_keys)?;
            tx.execute(
                "INSERT OR REPLACE INTO pending VALUES(?1,?2)",
                params![id, rev],
            )?;
        }
        // All parents must be present before validating an unordered archive.
        if deferred {
            // No writes during deferred validation. All rows see the same forest.
            let mut projects = None;
            for row in rows {
                check_edges(&tx, table, self.domain, row, true, &mut projects)?;
            }
        }
        if let Some((id, digest)) = receipt {
            tx.execute(
                "INSERT INTO capture_receipts VALUES(?,?,?)",
                params![
                    id,
                    digest,
                    serde_json::to_string(&rows.iter().map(|row| &row["id"]).collect::<Vec<_>>())?
                ],
            )?;
        }
        tx.commit()?;
        Ok(())
    }
}

// The task table also stores lists, tags and other groups. Read only the raw
// task edges under the same IMMEDIATE lock as revision checks and replication.
// Skip a forest walk for ordinary field edits and independent root inserts.
fn check_task_hierarchy(tx: &rusqlite::Transaction, rows: &[Value]) -> Result<()> {
    use haru_model::task_hierarchy::{validate_changes, Parents};

    let mut changes = Parents::new();
    let mut structural = false;
    let mut previous =
        tx.prepare_cached("SELECT json_extract(data,'$.parentID') FROM tasks WHERE id=?")?;
    let mut waiting = tx.prepare_cached(
        "SELECT EXISTS (SELECT 1 FROM tasks WHERE json_type(data,'$.kind') IS NULL
         AND json_extract(data,'$.parentID')=?)",
    )?;
    for row in rows.iter().filter(|row| row.get("kind").is_none()) {
        let id = haru_model::field(row, "id")?;
        let parent = row["parentID"].as_str();
        if !structural {
            structural = if row["revision"] == 1 {
                // Even a new root can join previously unresolved remote edges.
                parent.is_some() || waiting.query_row([id], |r| r.get::<_, bool>(0))?
            } else {
                let old = previous
                    .query_row([id], |r| r.get::<_, Option<String>>(0))
                    .optional()?;
                old.flatten().as_deref() != parent
            };
        }
        changes.insert(id.to_owned(), parent.map(str::to_owned));
    }
    if !structural {
        return Ok(());
    }
    let mut query = tx.prepare(
        "SELECT id, json_extract(data,'$.parentID') FROM tasks WHERE json_type(data,'$.kind') IS NULL",
    )?;
    let parents = query
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<Parents>>()?;
    validate_changes(parents, changes)
}

// Validate changed edges under the same lock as the revision check. Remote
// dependencies may arrive in either order, so unchanged edges can be unresolved.
fn check_edges(
    tx: &rusqlite::Transaction,
    table: &str,
    domain: haru_model::Domain,
    row: &Value,
    deferred: bool,
    projects: &mut Option<haru_model::hierarchy::ListTree>,
) -> Result<()> {
    use haru_model::organization::{parent_kind, primary};
    use rusqlite::OptionalExtension;
    let read = |id: &str| -> Result<Value> {
        let data: Option<String> = tx
            .query_row(&format!("SELECT data FROM {table} WHERE id=?"), [id], |r| {
                r.get(0)
            })
            .optional()?;
        match data {
            Some(s) => Ok(serde_json::from_str(&s)?),
            None if id.starts_with("legacy:") => Ok(serde_json::json!({"kind":primary(domain)})),
            None => Err("Referenced item unavailable".into()),
        }
    };
    let id = row["id"].as_str().unwrap();
    let old = if row["revision"] == 1 {
        Value::Null
    } else {
        read(id)?
    };
    if !old.is_null() && old["kind"] != row["kind"] {
        return Err("Cannot change entity kind".into());
    }
    if let Some(group) = row["collectionID"].as_str() {
        if old["collectionID"] != group && read(group)?["kind"] != primary(domain) {
            return Err("Wrong collection type".into());
        }
    }
    for tag in row["tagIDs"].as_array().into_iter().flatten() {
        if !old["tagIDs"]
            .as_array()
            .is_some_and(|values| values.contains(tag))
            && read(tag.as_str().unwrap())?["kind"] != "tag"
        {
            return Err("Expected a tag".into());
        }
    }
    if row["planning"]["requires"] != old["planning"]["requires"] {
        let mut stack = vec![row.clone()];
        let mut seen = std::collections::HashSet::new();
        while let Some(project) = stack.pop() {
            for p in project["planning"]["requires"]
                .as_array()
                .into_iter()
                .flatten()
            {
                let key = p.as_str().ok_or("Invalid project")?;
                if key == id {
                    return Err("Circular project dependency".into());
                }
                if seen.insert(key.to_owned()) {
                    let target = read(key)?;
                    if target["kind"] != "project" {
                        return Err("Expected project".into());
                    }
                    stack.push(target);
                }
            }
        }
    }
    if row["dependencies"] != old["dependencies"] {
        let mut visited = std::collections::HashSet::new();
        let mut stack: Vec<_> = row["dependencies"]
            .as_array()
            .into_iter()
            .flatten()
            .filter(|v| {
                !old["dependencies"]
                    .as_array()
                    .is_some_and(|a| a.contains(v))
            })
            .cloned()
            .collect();
        while let Some(dep) = stack.pop() {
            let key = dep.as_str().ok_or("Invalid dependency")?;
            if key == id {
                return Err("Circular task dependency".into());
            }
            if !visited.insert(key.to_owned()) {
                continue;
            }
            let other = read(key)?;
            if other.get("kind").is_some() || domain != haru_model::Domain::Tasks {
                return Err("Expected task dependency".into());
            }
            stack.extend(
                other["dependencies"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .cloned(),
            );
        }
    }
    // Task parent edges are validated as one proposed forest, never against
    // a partial batch (which may even contain a transient cycle).
    let task = domain == haru_model::Domain::Tasks && row.get("kind").is_none();
    if !task && row["parentID"] != old["parentID"] {
        let mut seen = std::collections::HashSet::from([id.to_owned()]);
        let mut current = row.clone();
        let mut ancestor_count = 0usize;
        while let Some(parent) = current["parentID"].as_str() {
            if !seen.insert(parent.to_owned()) {
                return Err("Cannot move an item under itself".into());
            }
            let target = read(parent)?;
            if target["kind"].as_str() != parent_kind(&current)? {
                return Err("Wrong parent type".into());
            }
            if domain == haru_model::Domain::Tasks && row["kind"] == "project" {
                if target["trashed"] == true
                    || target["purged"] == true
                    || target["archived"] == true
                {
                    return Err("Destination list is unavailable".into());
                }
                ancestor_count += 1;
            }
            current = target;
        }
        if domain == haru_model::Domain::Tasks && row["kind"] == "project" && ancestor_count > 0 {
            // Before insertion a new ID cannot have a subtree in ListTree.
            // Deferred inserts are already stored and can have children.
            let height = if !deferred && old.is_null() {
                1
            } else {
                if projects.is_none() {
                    let mut stmt = tx.prepare(&format!(
                        "SELECT data FROM {table} WHERE json_extract(data,'$.kind')='project'"
                    ))?;
                    let mut rows = Vec::new();
                    for data in stmt.query_map([], |r| r.get::<_, String>(0))? {
                        rows.push(serde_json::from_str::<Value>(&data?)?);
                    }
                    *projects = Some(haru_model::hierarchy::ListTree::from_rows(&rows));
                }
                projects.as_ref().unwrap().subtree_height(id).max(1)
            };
            if ancestor_count + height > haru_model::hierarchy::MAX_LIST_DEPTH {
                return Err("Lists can only be nested up to 4 levels deep".into());
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod task_move_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn project_depth_checks_new_children_and_existing_subtrees() {
        let mut db = rusqlite::Connection::open_in_memory().unwrap();
        let tx = db.transaction().unwrap();
        tx.execute("CREATE TABLE items(id TEXT PRIMARY KEY, data TEXT)", [])
            .unwrap();
        let domain = haru_model::Domain::Tasks;
        let project = |id: &str, parent: Option<&str>| json!({"kind":"project", "id":id, "revision":1, "parentID":parent});
        let mut parent = None;
        let mut rows = Vec::new();
        for id in ["a", "b", "c", "d"] {
            let row = project(id, parent);
            check_edges(&tx, "items", domain, &row, false, &mut None).unwrap();
            tx.execute("INSERT INTO items VALUES(?,?)", [id, &row.to_string()])
                .unwrap();
            parent = Some(id);
            rows.push(row);
        }
        let mut tree = None;
        for row in rows.iter().rev() {
            check_edges(&tx, "items", domain, row, true, &mut tree).unwrap();
        }
        assert!(tree.is_some());
        let fifth = project("e", Some("d"));
        assert!(check_edges(&tx, "items", domain, &fifth, false, &mut None).is_err());
        let root = project("z", None);
        tx.execute("INSERT INTO items VALUES(?,?)", ["z", &root.to_string()])
            .unwrap();
        let mut moved = project("a", Some("z"));
        moved["revision"] = json!(2);
        assert!(check_edges(&tx, "items", domain, &moved, false, &mut None).is_err());
    }

    #[test]
    fn sparse_moves_preserve_order_and_leave_room() {
        for mut ranks in [vec![None; 60], (0..60).map(Some).collect()] {
            for i in 0..300 {
                let from = (i * 43) % 60;
                let to = if i < 100 { 0 } else { (i * 13) % 60 };
                let value = ranks.remove(from);
                ranks.insert(to, value);
                let (a, base, step, b) = move_ranks(&ranks, to, 1);
                for (j, slot) in ranks[a..b].iter_mut().enumerate() {
                    *slot = Some(base + step * j as u64);
                }
                assert!(ranks
                    .windows(2)
                    .all(|w| w[1].is_none() || w[0].is_some() && w[0] < w[1]));
            }
        }
        assert_eq!(move_ranks(&[None; 1000], 0, 1).3, 1);
        let mut dense: Vec<_> = (0..1000).map(Some).collect();
        dense.swap(0, 1);
        assert_eq!(move_ranks(&dense, 1, 1), (0, 0, 1, 3));
    }

    fn temp_store(name: &str) -> Store {
        let dir =
            std::env::temp_dir().join(format!("haru_task_move_{}_{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("tasks.sqlite");
        Store::open(path.to_str().unwrap(), haru_model::Domain::Tasks).unwrap()
    }

    fn seed_task(store: &mut Store, id: &str, title: &str, parent: Option<&str>, pos: u64) {
        let mut row = json!({
            "id": id,
            "revision": 1,
            "title": title,
            "body": "",
            "created": 100.0,
            "modified": 100.0,
            "project": "",
            "links": [],
            "pinned": false,
            "trashed": false,
            "position": pos,
        });
        if let Some(pid) = parent {
            row["parentID"] = json!(pid);
        }
        store.save(&row).unwrap();
    }

    fn chain(depth: usize) -> Vec<Value> {
        (0..=depth)
            .map(|n| {
                let mut row = json!({"id":format!("t{n}"),"title":format!("Depth {n}"),"revision":1,
                "body":"","project":"","created":100.0,"modified":100.0,"pinned":false,
                "links":[],"trashed":false});
                if n > 0 {
                    row["parentID"] = format!("t{}", n - 1).into();
                }
                row
            })
            .collect()
    }

    fn depth_error<T>(result: Result<T>) {
        assert!(matches!(
            result,
            Err(haru_model::Error::TaskDepth { limit: 6 })
        ));
    }

    #[test]
    fn task_depth_batch_archive_and_generic_updates_are_atomic() {
        let mut store = temp_store("depth_batch");
        let mut batch = chain(7);
        batch.reverse();
        let generation = store.version().unwrap();
        depth_error(store.create_tasks(&batch));
        depth_error(store.import_archive(&json!({
            "domain":store.domain.name(),"format":1,"groups":[],"items":batch,
        })));
        assert_eq!(store.version().unwrap(), generation);
        assert!(store.rows().unwrap().is_empty());

        // Child-first batches through depth six are legal.
        store.create_tasks(&batch[1..]).unwrap();
        depth_error(store.save(&batch[0]));
        seed_task(&mut store, "loose", "Loose", None, 0);
        let mut loose = store.get("loose").unwrap();
        loose["parentID"] = json!("t6");
        loose["revision"] = json!(2);
        let mut root = store.get("t0").unwrap();
        root["revision"] = json!(2);
        root["title"] = json!("Also roll back");
        let generation = store.version().unwrap();
        depth_error(store.commit_rows(&[root, loose], false, &Value::Null));
        assert_eq!(store.version().unwrap(), generation);
        assert_eq!(store.get("t0").unwrap()["revision"], 1);
        assert!(store.get("loose").unwrap()["parentID"].is_null());
    }

    #[test]
    fn task_depth_validates_final_edges_and_hidden_descendants() {
        let mut store = temp_store("depth_move");
        store.create_tasks(&chain(5)).unwrap();
        seed_task(&mut store, "a", "Parent", None, 0);
        seed_task(&mut store, "b", "Hidden", Some("a"), 0);
        seed_task(&mut store, "c", "Other root", None, 1);
        let mut b = store.get("b").unwrap();
        b["revision"] = json!(2);
        b["completed"] = json!(110.0);
        store.save(&b).unwrap();
        depth_error(store.change_selection(
            &json!({
                "command":"move","now":200.0,
                "targets":[{"id":"c","revision":1},{"id":"a","revision":1}],
                "value":{"parent":"t5"}
            }),
            true,
        ));
        for id in ["a", "c"] {
            assert!(store.get(id).unwrap()["parentID"].is_null());
        }

        // The first edit would make b depth seven, but the second detaches it.
        let mut a = store.get("a").unwrap();
        a["revision"] = json!(2);
        a["parentID"] = json!("t5");
        b["revision"] = json!(3);
        b["parentID"] = Value::Null;
        store.commit_rows(&[a, b], false, &Value::Null).unwrap();

        // Reverse a parent-child relationship in one transaction. A temporary
        // cycle is not a real cycle in the final forest.
        let mut first = store.get("t0").unwrap();
        first["parentID"] = json!("t1");
        first["revision"] = json!(2);
        assert!(store.save(&first).is_err());
        let mut second = store.get("t1").unwrap();
        second["parentID"] = Value::Null;
        second["revision"] = json!(2);
        store
            .commit_rows(&[first, second], false, &Value::Null)
            .unwrap();
    }

    #[test]
    fn task_depth_revalidates_redo_after_descendants_change() {
        let mut store = temp_store("depth_redo");
        store.create_tasks(&chain(5)).unwrap();
        seed_task(&mut store, "branch", "Branch", None, 0);
        let undo = store
            .change_selection(
                &json!({
                    "command":"move","now":200.0,"targets":[{"id":"branch","revision":1}],
                    "value":{"parent":"t5"}
                }),
                true,
            )
            .unwrap();
        let (redo, _) = store.reverse_stack(&undo, 210.0, vec![]).unwrap();
        seed_task(&mut store, "child", "Child", Some("branch"), 0);
        depth_error(store.reverse_stack(&redo, 220.0, vec![]));
        assert!(store.get("branch").unwrap()["parentID"].is_null());
    }

    #[test]
    fn task_depth_allows_incremental_repair_of_legacy_rows() {
        let mut store = temp_store("depth_legacy");
        store.create_tasks(&chain(6)).unwrap();
        seed_task(&mut store, "a", "Parent", None, 0);
        seed_task(&mut store, "b", "Child", Some("a"), 0);
        // Simulate a pre-limit or replicated relationship bypassing local writes.
        store
            .db
            .execute(
                "UPDATE tasks SET data=json_set(data,'$.parentID','t6') WHERE id='a'",
                [],
            )
            .unwrap();
        let mut a = store.get("a").unwrap();
        a["revision"] = json!(2);
        a["parentID"] = json!("t5");
        store.save(&a).unwrap(); // deepest descendant moves from eight to seven
        a["revision"] = json!(3);
        a["parentID"] = json!("t6");
        depth_error(store.save(&a));
        a["parentID"] = json!("t4");
        store.save(&a).unwrap();
        assert_eq!(store.get("b").unwrap()["parentID"], "a");
    }

    #[test]
    fn batch_date_edits_undo_and_redo_as_one_change() {
        let mut store = temp_store("task-date");
        seed_task(&mut store, "a", "First", None, 0);
        seed_task(&mut store, "b", "Second", None, 1);
        let date = json!({"kind":"timeRange","start":100.0,"end":3700.0,"zone":"UTC"});
        let request = json!({"command":"schedule","now":20.0,"targets":[
            {"id":"a","revision":1},{"id":"b","revision":1}],"value":date});
        let undo = store.change_selection(&request, true).unwrap();
        for id in ["a", "b"] {
            assert_eq!(store.get(id).unwrap()["taskDate"], date);
        }
        let (redo, _) = store.reverse_stack(&undo, 30.0, vec![]).unwrap();
        for id in ["a", "b"] {
            assert!(store.get(id).unwrap()["taskDate"].is_null());
        }
        store.reverse_stack(&redo, 40.0, vec![]).unwrap();
        for id in ["a", "b"] {
            assert_eq!(store.get(id).unwrap()["taskDate"], date);
        }
    }

    #[test]
    fn matrix_move_preserves_matching_axes_and_undo_restores_selection() {
        let mut store = temp_store("matrix");
        seed_task(&mut store, "a", "Overdue", None, 0);
        seed_task(&mut store, "b", "Pinned", None, 1);
        let mut a = store.get("a").unwrap();
        a["date"] = json!(150.0);
        a["revision"] = json!(2);
        store.save(&a).unwrap();
        let mut b = store.get("b").unwrap();
        b["pinned"] = json!(true);
        b["priority"] = json!(3);
        b["revision"] = json!(2);
        store.save(&b).unwrap();

        let mut request = json!({
            "command": "move", "now": 200.0,
            "targets": [{"id":"a","revision":2},{"id":"b","revision":2}],
            "value": {"matrix":{"quadrant":0,"dayEnd":300.0}}
        });
        let token = store.change_selection(&request, true).unwrap();
        let first = store.get("a").unwrap();
        assert_eq!(first["date"], 150.0);
        assert_eq!(first["priority"], 2);
        let second = store.get("b").unwrap();
        assert_eq!(second["taskDate"]["start"], 200.0);
        assert_eq!(second["priority"], 3);
        assert_eq!(second["pinned"], true);
        store.reverse_stack(&token, 210.0, vec![]).unwrap();
        assert!(store.get("a").unwrap()["priority"].is_null());
        assert!(store.get("b").unwrap()["date"].is_null());

        request["targets"] = json!([{"id":"b","revision":store.get("b").unwrap()["revision"]}]);
        request["value"]["matrix"]["quadrant"] = json!(2);
        store.change_selection(&request, true).unwrap();
        let delegated = store.get("b").unwrap();
        assert_eq!(delegated["pinned"], false);
        assert_eq!(delegated["priority"], 1);
        assert_eq!(delegated["taskDate"]["start"], 200.0);
    }

    #[test]
    fn append_includes_hidden_children_and_ignores_foreign_hints() {
        let mut store = temp_store("hidden_append");
        seed_task(&mut store, "parent", "Parent", None, 0);
        seed_task(&mut store, "a", "Visible", Some("parent"), 0);
        seed_task(&mut store, "b", "Hidden", Some("parent"), 9);
        seed_task(&mut store, "foreign", "Unrelated", None, 1);
        seed_task(&mut store, "moving", "Loose", None, 2);
        let mut request = json!({
            "command":"move", "now":200.0, "targets":[{"id":"moving","revision":1}],
            "value":{"parent":"parent","orderField":"position","siblingIDs":["foreign","a"],
                     "after":true, "anchorID":"foreign"}
        });
        assert!(store.change_selection(&request, true).is_err());
        request["value"].as_object_mut().unwrap().remove("anchorID");
        let token = store.change_selection(&request, true).unwrap();
        assert!(store.get("moving").unwrap()["position"].as_u64().unwrap() > 9);
        assert_eq!(store.get("foreign").unwrap()["revision"], 1);
        store.reverse_stack(&token, 210.0, vec![]).unwrap();
        assert!(store.get("moving").unwrap()["parentID"].is_null());
    }

    #[test]
    fn atomic_reparent_and_anchor_reorder_with_single_undo() {
        let mut store = temp_store("reparent_reorder");
        seed_task(&mut store, "t1", "Parent", None, 0);
        seed_task(&mut store, "t2", "Child A", Some("t1"), 0);
        seed_task(&mut store, "t3", "Loose", None, 1);

        let token = store
            .change_selection(
                &json!({
                    "command": "move",
                    "now": 200.0,
                    "targets": [{"id": "t3", "revision": 1}],
                    "value": {
                        "parent": "t1",
                        "orderField": "position",
                        "anchorID": "t2",
                        "after": false
                    }
                }),
                true,
            )
            .unwrap();

        let t3 = store.get("t3").unwrap();
        let t2 = store.get("t2").unwrap();
        assert_eq!(t3["parentID"], json!("t1"));
        assert_eq!(t3["position"], json!(0));
        assert_eq!(t2["position"], json!(1));

        // Single undo reverts both reparent and sibling reorder.
        let (_redo, _) = store.reverse_stack(&token, 210.0, vec![]).unwrap();
        let t3_reverted = store.get("t3").unwrap();
        let t2_reverted = store.get("t2").unwrap();
        assert!(t3_reverted["parentID"].is_null());
        assert_eq!(t3_reverted["position"], json!(1));
        assert_eq!(t2_reverted["position"], json!(0));
    }

    #[test]
    fn rejects_cycle_when_moving_parent_under_descendant() {
        let mut store = temp_store("cycle");
        seed_task(&mut store, "p", "Parent", None, 0);
        seed_task(&mut store, "c", "Child", Some("p"), 0);
        seed_task(&mut store, "g", "Grandchild", Some("c"), 0);

        let err = store.change_selection(
            &json!({
                "command": "move",
                "now": 200.0,
                "targets": [{"id": "p", "revision": 1}],
                "value": { "parent": "g" }
            }),
            true,
        );
        assert!(err.is_err());
        assert!(store.get("p").unwrap()["parentID"].is_null());
    }

    #[test]
    fn normalizes_parent_and_child_in_same_selection() {
        let mut store = temp_store("normalize");
        seed_task(&mut store, "dest", "Dest", None, 0);
        seed_task(&mut store, "p", "Parent", None, 1);
        seed_task(&mut store, "c", "Child", Some("p"), 0);

        store
            .change_selection(
                &json!({
                    "command": "move",
                    "now": 200.0,
                    "targets": [
                        {"id": "p", "revision": 1},
                        {"id": "c", "revision": 1}
                    ],
                    "value": { "parent": "dest" }
                }),
                true,
            )
            .unwrap();

        assert_eq!(store.get("p").unwrap()["parentID"], json!("dest"));
        // Child stays under p rather than being flattened into dest.
        assert_eq!(store.get("c").unwrap()["parentID"], json!("p"));
    }

    #[test]
    fn trash_detaching_children_is_one_transaction_and_undo() {
        let mut store = temp_store("trash_detach");
        seed_task(&mut store, "parent", "Parent", None, 0);
        seed_task(&mut store, "child", "Child", Some("parent"), 0);
        seed_task(&mut store, "grandchild", "Grandchild", Some("child"), 0);
        seed_task(&mut store, "other", "Other", None, 1);

        let token = store
            .change_selection(
                &json!({
                    "command": "trashDetachingChildren",
                    "now": 200.0,
                    "targets": [{"id": "parent", "revision": 1}]
                }),
                true,
            )
            .unwrap();
        let parent = store.get("parent").unwrap();
        let child = store.get("child").unwrap();
        assert_eq!(parent["trashed"], true);
        assert_eq!(parent["deletedAt"], json!(200.0));
        assert!(child["parentID"].is_null());
        assert_eq!(child["revision"], json!(2));
        assert_eq!(store.get("grandchild").unwrap()["parentID"], json!("child"));
        assert_eq!(store.get("other").unwrap()["revision"], json!(1));

        let (_redo, _) = store.reverse_stack(&token, 210.0, vec![]).unwrap();
        assert_eq!(store.get("parent").unwrap()["trashed"], false);
        assert_eq!(store.get("child").unwrap()["parentID"], json!("parent"));
    }

    #[test]
    fn pin_and_subscription_batches_share_one_undo() {
        let mut store = temp_store("batch_flags");
        for (i, id) in ["a", "b", "c"].into_iter().enumerate() {
            seed_task(&mut store, id, id, None, i as u64);
        }
        let targets = |store: &Store| {
            json!(["a", "b", "c"]
                .map(|id| json!({"id": id, "revision": store.get(id).unwrap()["revision"]})))
        };

        let pin = store
            .change_selection(
                &json!({"command": "pin", "now": 200.0, "targets": targets(&store)}),
                true,
            )
            .unwrap();
        assert!(["a", "b", "c"]
            .iter()
            .all(|id| store.get(id).unwrap()["pinned"] == true));
        let (_redo, _) = store.reverse_stack(&pin, 210.0, vec![]).unwrap();
        assert!(["a", "b", "c"]
            .iter()
            .all(|id| store.get(id).unwrap()["pinned"] == false));

        let unsubscribe = store
            .change_selection(
                &json!({"command": "unsubscribe", "now": 220.0, "targets": targets(&store)}),
                true,
            )
            .unwrap();
        assert!(["a", "b", "c"]
            .iter()
            .all(|id| store.get(id).unwrap()["subscribed"] == false));
        store.reverse_stack(&unsubscribe, 230.0, vec![]).unwrap();
        assert!(["a", "b", "c"]
            .iter()
            .all(|id| store.get(id).unwrap()["subscribed"].is_null()));
        store
            .change_selection(
                &json!({"command": "subscribe", "now": 240.0, "targets": targets(&store)}),
                true,
            )
            .unwrap();
        assert!(["a", "b", "c"]
            .iter()
            .all(|id| store.get(id).unwrap()["subscribed"].is_null()));
    }
}
