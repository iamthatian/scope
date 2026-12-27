use crate::Store;
use haru_model::{validate, Result};
use rusqlite::{params, TransactionBehavior};
use serde_json::Value;
// Only retain attributes affected by an action. In particular, a tag edit
// must never copy document bodies into a separate undo history.
fn reversal(before: &Value, after: &Value) -> Result<Value> {
    let mut values = serde_json::Map::new();
    for key in before
        .as_object()
        .ok_or("Missing item")?
        .keys()
        .chain(after.as_object().ok_or("Missing item")?.keys().filter(|k| before.get(*k).is_none()))
    {
        if !matches!(key.as_str(), "id" | "revision" | "modified")
            && before.get(key) != after.get(key)
        {
            // A drag must not put every unrelated stroke in the undo stack.
            // Whole-field patches still cover missing/null boards and old tokens.
            if key == "board" {
                if let (Some(old), Some(new)) = (before[key].as_object(), after[key].as_object()) {
                    let mut cards = serde_json::Map::new();
                    for (id, card) in old {
                        if new.get(id) != Some(card) {
                            cards.insert(id.clone(), card.clone());
                        }
                    }
                    for id in new.keys().filter(|id| !old.contains_key(*id)) {
                        cards.insert(id.clone(), Value::Null);
                    }
                    let mut delta = serde_json::Map::new();
                    delta.insert("cards".into(), Value::Object(cards));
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
                if ["status", "priority", "date", "planned", "completed"]
                    .iter()
                    .any(|k| before[*k] != row[*k])
                {
                    haru_model::rules::apply(&self.get(p)?, &before, enriched, now, None)?;
                }
            }
            if before["completed"].is_null() && enriched["completed"].is_number() {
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
        self.commit_rows(std::slice::from_ref(v), false, files)
    }
    fn apply_completion(
        &self,
        rows: &mut Vec<Value>,
        inverse: &mut Vec<Value>,
        now: f64,
    ) -> Result<()> {
        if rows.iter().any(|r|r["parentID"].is_string()) ||
            self.db.query_row("SELECT EXISTS(SELECT 1 FROM tasks WHERE id GLOB 'group:*' AND (json_extract(data,'$.planning.readyOnUnblock')=1 OR json_array_length(data,'$.planning.automations')>0))",[],|r|r.get::<_,bool>(0))? {
            haru_model::workflow::cascade(&self.rows()?,rows,now,|old,next|{
                inverse.push(reversal(old,next)?);
                Ok(())
            })?;
        }
        Ok(())
    }
    pub fn change_tasks(&mut self, request: &Value) -> Result<()> {
        self.change_selection(request, true).map(drop)
    }
    pub fn change_selection(&mut self, request: &Value, tasks: bool) -> Result<String> {
        use haru_model::field;
        if tasks && self.domain != haru_model::Domain::Tasks {
            return Err("Expected Tasks".into());
        }
        let generation = self.version()?;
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
                return Err("Item changed. Try again.".into());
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
                        } else if let Some(project) = row["collectionID"].as_str() {
                            self.get(project)?["planning"]["stages"]
                                .as_array()
                                .is_some_and(|stages| {
                                    stages
                                        .iter()
                                        .any(|s| s["id"] == key && s["category"] == category)
                                })
                        } else {
                            false
                        };
                    if !valid {
                        return Err("Workflow changed. Choose a stage in this project.".into());
                    }
                }
                haru_model::tasks::change(
                    &mut row,
                    field(request, "command")?,
                    now,
                    &request["value"],
                    rows.len(),
                )?;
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
                    if request["value"]["category"] == "started"
                        && row["focusStart"].is_null()
                        && plan["startFocus"] == true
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
                completed |= before["completed"].is_null() && row["completed"].is_number();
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
        if completed {
            self.apply_completion(&mut rows, &mut inverse, now)?;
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
            if current["revision"] != patch["revision"] || current.get("kind").is_some() {
                return Err("Cannot undo because an item changed.".into());
            }
            let mut row = current.clone();
            for (key, value) in patch["values"].as_object().ok_or("Missing changes")? {
                if matches!(
                    key.as_str(),
                    "kind" | "id" | "body" | "revision" | "modified"
                ) {
                    return Err("Invalid undo field".into());
                }
                let entry = value.as_object().ok_or("Invalid undo value")?;
                if key == "board" && entry.contains_key("cards") {
                    let changes = entry["cards"].as_object().ok_or("Invalid board changes")?;
                    let board = row[key].as_object_mut().ok_or("Missing board")?;
                    for (id, card) in changes {
                        if card.is_null() {
                            board.remove(id);
                        } else {
                            board.insert(id.clone(), card.clone());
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
            row["modified"] = now.into();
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
            let mut groups =
                crate::import_catalog::decorate(self.domain, &mut rows, &self.rows()?)?;
            let count = groups.len();
            groups.extend(rows);
            self.commit_checked(&groups, false, &files, Some(generation))?;
            return Ok(groups.split_off(count));
        }
        self.commit_rows(&rows, false, &files)?;
        Ok(rows)
    }
    pub fn create_tasks(&mut self, rows: &[Value]) -> Result<()> {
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
        self.commit_rows(rows, false, &Value::Null)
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
        &mut self, rows:&[Value], importing:bool, media:&Value, expected:Option<i64>,
        receipt:Option<(&str,&str)>
    )->Result<()> {
        let table = self.table;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        if let Some(expected) = expected {
            let version: i64 =
                tx.query_row("SELECT generation FROM transport", [], |r| r.get(0))?;
            if expected != version {
                return Err("Library changed. Try again.".into());
            }
        }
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
        crate::media::write(&tx, self.domain, rows, media, importing)?;
        for v in rows {
            let (id, rev) = validate(self.domain, v)?;
            if let Some(origin) = &self.automation {
                origin.check(&tx, table, self.domain, v, id, rev)?;
                origin.record(&tx, id, rev)?;
            }
            if !deferred {
                check_edges(&tx, table, self.domain, v)?;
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
            crate::search::update(&tx, v)?;
            crate::replication::local(&tx, self.domain, self.peer, id, v)?;
            tx.execute(
                "INSERT OR REPLACE INTO pending VALUES(?1,?2)",
                params![id, rev],
            )?;
        }
        // All parents must be present before validating an unordered archive.
        if deferred {
            for row in rows {
                check_edges(&tx, table, self.domain, row)?;
            }
        }
        if let Some((id,digest))=receipt {
            tx.execute("INSERT INTO capture_receipts VALUES(?,?,?)", params![id,digest,serde_json::to_string(&rows.iter().map(|row| &row["id"]).collect::<Vec<_>>())?])?;
        }
        tx.commit()?;
        Ok(())
    }
}

// Validate changed edges under the same lock as the revision check. Remote
// dependencies may arrive in either order, so unchanged edges can be unresolved.
fn check_edges(
    tx: &rusqlite::Transaction,
    table: &str,
    domain: haru_model::Domain,
    row: &Value,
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
    if row["parentID"] != old["parentID"] {
        let mut seen = std::collections::HashSet::from([id.to_owned()]);
        let mut current = row.clone();
        while let Some(parent) = current["parentID"].as_str() {
            if !seen.insert(parent.to_owned()) {
                return Err("Cannot move an item under itself".into());
            }
            let target = read(parent)?;
            if target["kind"].as_str() != parent_kind(&current)? {
                return Err("Wrong parent type".into());
            }
            current = target;
        }
    }
    Ok(())
}
