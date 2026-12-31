use haru_api::Command;
use haru_model::{field, permitted, Domain, Result};
use haru_storage::Store;
use serde_json::{json, Value};
use std::{cell::RefCell, collections::HashMap};
pub(crate) fn creation_inverse(rows: &[Value]) -> Result<String> {
    Ok(serde_json::to_string(&creation_patches(rows))?)
}

fn creation_patches(rows: &[Value]) -> Vec<Value> {
    rows.iter().map(|row| json!({
        "id":row["id"],"revision":row["revision"],"base":0,"values":{"trashed":{"prior":true}}
    })).collect()
}

pub fn run(store: &mut Store, v: &Value) -> Result<Value> {
    let command = decode_native(v)?;
    dispatch(store, &command, v)
}

fn decode_native(v: &Value) -> Result<Command> {
    let mut arguments = v.clone();
    let obj = arguments.as_object_mut().ok_or("Invalid request")?;
    // These values are supplied by the native host, never tool arguments.
    for key in ["domain", "path", "index", "now", "autoCompleteParent"] {
        obj.remove(key);
    }
    obj.remove("action");
    Ok(Command::parse(field(v, "action")?, arguments)?)
}

pub(crate) fn dispatch(store: &mut Store, command: &Command, v: &Value) -> Result<Value> {
    // Stores are cached across requests. Always replace the host preference.
    store.set_auto_complete_parent(v["autoCompleteParent"].as_bool());
    let action = command.action();
    if action.starts_with("sync") {
        return store.sync(v);
    }
    if let Command::DocumentRecovery(q) = command {
        return store.recovery(&q.command, q.ticket);
    }
    let version = store.version()?;
    let index = v["index"].as_str().filter(|_| !store.recovery_only());
    let refresh = |store: &Store| {
        if let Some(path) = index {
            let _ = store.index(path, None);
        }
    };
    match command {
        Command::Graph(q) => {
            let incoming = if q.projection == Some(haru_api::graph::Projection::Dependencies) {
                Vec::new()
            } else {
                index
                    .map(|path| store.incoming(path))
                    .transpose()?
                    .unwrap_or_default()
            };
            let graph = haru_model::graph::snapshot(store.domain(), &store.rows()?, q, incoming)?;
            Ok(json!({"rows":[graph],"version":version}))
        }
        Command::LocalSchedule(q) => store.local_schedule(q.version, &serde_json::from_str(&q.data)?),
        Command::CalendarLinks(_) => store.calendar_links(v),
        Command::LibraryStatus(_) => Ok(json!({"dataStatus":store.library_status()?})),
        Command::Recognized(_) => Ok(json!({"name":store.recognized(field(v,"name")?)?})),
        Command::Recognize(_) => {
            store.recognize(field(v, "name")?, field(v, "data")?)?;
            Ok(json!({}))
        }
        Command::FileKey(_) => Ok(
            json!({"name":haru_storage::media::file_key(store.domain(),&haru_storage::media::decode_input(field(v,"payload")?)?)?}),
        ),
        Command::File(_) => Ok(json!({"payload":store.file(field(v,"name")?)?})),
        Command::Backup(_) => {
            if store.recovery_only() || store.recovery_count()? > 0 {
                return Err("Automatic backup paused during document recovery.".into());
            }
            let (items, groups) = haru_model::organization::catalog(store.domain(), store.rows()?);
            let bodies = items.iter().chain(&groups)
                .flat_map(haru_storage::media::row_references)
                .map(|id| json!(format!("](haru-file:{id})")))
                .collect::<Vec<_>>();
            let media = store.export_files(&bodies)?;
            if store.version()? != version {
                return Err(haru_model::Error::Conflict("Library changed during backup. Try again."));
            }
            Ok(json!({"rows":items,"groups":groups,"media":media}))
        }
        Command::Versions(_) => store.versions(v),
        Command::PreviewVersion(_) | Command::RestoreVersion(_) => {
            let result = store.version_content(v, action == "restoreVersion")?;
            if action == "restoreVersion" {
                refresh(store);
            }
            Ok(result)
        }
        Command::Markdown(_) => store.markdown(v),
        Command::CaptureDraft(_) => store.drafts(v),
        Command::QuickAdd(_) => {
            let result = store.quick_add(v)?;
            refresh(store);
            Ok(result)
        }
        Command::Capture(_) => {
            let rows = store.capture(v)?;
            refresh(store);
            Ok(json!({"rows":rows}))
        }
        Command::ExportGroups(_) => Ok(
            json!({"groups":haru_model::organization::export_groups(store.domain(),store.rows()?,&v["names"])?}),
        ),
        Command::ExportFiles(_) => Ok(
            json!({"media":store.export_files(v["bodies"].as_array().ok_or("Missing bodies")?)?}),
        ),
        Command::Filter(_) if v["filter"].get("pageSize").is_some() => store.search_page(&v["filter"]),
        Command::Filter(_) => Ok(json!({"rows":store.filtered(&v["filter"])?})),
        Command::Search(_) => Ok(json!({"rows":store.search(field(v,"data")?)?})),
        Command::Load(_) | Command::LoadChanges(_) | Command::Previews(_) => {
            if v["version"].as_i64() == Some(version) && !store.recovery_only() {
                return Ok(json!({}));
            }
            if !store.recovery_only() {
                if let Command::LoadChanges(q) = command {
                    if let Ok(Some(rows)) = store.changed_items(q.version,version) {
                        return Ok(json!({"rows":rows,"version":version,"changed":true}));
                    }
                }
            }
            // A document can also become unreadable after a successful upgrade.
            // Retry the full load once after preserving the affected records.
            let (catalog, version) = match store.rows() {
                Ok(rows) => (rows, version),
                Err(haru_model::Error::Json(_) | haru_model::Error::Invalid(_)) if !store.recovery_only() => {
                    store.reconcile_documents()?;
                    (store.rows()?, store.version()?)
                }
                Err(error) => return Err(error),
            };
            let (mut rows, groups) = haru_model::organization::catalog(store.domain(), catalog);
            if action == "previews" {
                if store.domain() != Domain::Tasks {
                    return Err("Task previews only".into());
                }
                rows = rows
                    .iter()
                    .filter_map(|r| {
                        let at=haru_model::historical_completion(r,v);
                        if at.is_none()&&!permitted(r,v){return None}
                        Some(json!({
                            "id": r["id"],
                            "title": r["title"],
                            "completed": at.map(Value::from).unwrap_or_else(||r["completed"].clone()),
                            "historical":at.is_some(),
                            "canceled":r["canceled"].is_number(),
                            "revision": r["revision"],
                            "trashed": r["trashed"]
                        }))
                    })
                    .collect();
            } else if v.get("version").is_none() {
                if let Some(path) = index {
                    let _ = store.index(path, None);
                }
            }
            if action == "previews" {
                return Ok(json!({"rows":rows,"version":version}));
            }
            let paths = haru_model::organization::paths(&groups);
            let mut reply = json!({"rows":rows,"groups":groups,"paths":paths,"version":version,
                "recoveryIDs":store.recovery_ids()?,"recoveryOnly":store.recovery_only()});
            if store.domain() == Domain::Tasks {
                reply["listTree"] = haru_model::hierarchy::ListTree::from_rows(&groups).to_json();
            }
            Ok(reply)
        }
        Command::JournalReview(_) if store.domain() == Domain::Journal => {
            let edges = v["boundaries"].as_array().ok_or("Missing date range")?;
            let start = edges.first().and_then(Value::as_f64).ok_or("Missing date range")?;
            let end = edges.last().and_then(Value::as_f64).ok_or("Missing date range")?;
            let entries = store.journal_candidates(start, end)?;
            Ok(json!({"rows":[haru_model::journal::review(&entries, v)?]}))
        }
        Command::Review(_) if store.domain() == Domain::Tasks => {
            Ok(json!({"rows":[haru_model::review::review(&store.rows()?,v)?]}))
        }
        Command::CalendarBlock(_) if store.domain() == Domain::Tasks => {
            let row = store.get(field(v, "id")?)?;
            Ok(json!({"rows":[haru_model::calendar::block(&row,v)?]}))
        }
        Command::Restructure(_) => {
            let name = store.restructure(v)?;
            refresh(store);
            Ok(json!({"name":name}))
        }
        Command::Project(_) => {
            store.project(v)?;
            refresh(store);
            Ok(json!({}))
        }
        Command::Organize(_) => {
            let token = store.change_selection(v, false)?;
            if matches!(
                v["command"].as_str(),
                Some(
                    "link"
                        | "unlink"
                        | "trash"
                        | "restore"
                        | "purge"
                        | "trashCollection"
                        | "restoreCollection"
                        | "purgeCollection"
                        | "archiveCollection"
                        | "unarchiveCollection"
                        | "moveCollection"
                        | "reorderCollections"
                        | "trackHabit"
                        | "resumeTask"
                )
            ) {
                if let Some(path) = index {
                    let _ = store.index(path, None);
                }
            }
            Ok(json!({"name":token}))
        }
        Command::ReverseSelection(_) => {
            let now = v["now"].as_f64().ok_or("Missing time")?;
            let stack: Vec<String> =
                serde_json::from_value(v.get("names").cloned().unwrap_or(json!([])))?;
            let (token, remaining) = store.reverse_stack(field(v, "data")?, now, stack)?;
            refresh(store);
            Ok(json!({"name":token,"names":remaining}))
        }
        Command::Extract(_) => {
            store.extract(v)?;
            refresh(store);
            Ok(json!({}))
        }
        Command::Related(_) if store.domain() == Domain::Notes => {
            let row = store.get(field(v, "id")?)?;
            Ok(json!({"rows":[haru_model::notes::related(&row,&store.rows()?)?]}))
        }
        Command::TaskChange(_) => {
            let token = store.change_selection(v, true)?;
            if matches!(
                v["command"].as_str(),
                Some("trash" | "trashDetachingChildren" | "restore")
            ) {
                refresh(store);
            }
            Ok(json!({"name":token}))
        }
        Command::ImportTickTick(q) => {
            let count=store.import_ticktick(&q.body,&q.parse_zone,v["now"].as_f64().ok_or("Missing time")?)?;
            refresh(store);
            Ok(json!({"changed":true,"name":count.to_string()}))
        }
        Command::CreateTasks(q) => {
            // Legacy clients send a bare array. The envelope commits media in the same receipt.
            let payload: Value = serde_json::from_str(field(v, "data")?)?;
            let rows = payload.as_array().or_else(|| payload["tasks"].as_array())
                .ok_or("Missing tasks")?;
            let mut inverse = creation_patches(rows);
            let created = store.create_tasks_with_media(
                rows, q.requestID.as_deref(), &mut inverse, &payload["media"],
            )?;
            let token = serde_json::to_string(&inverse)?;
            if created
                && rows
                    .iter()
                    .any(|r| !haru_model::graph::references(r).is_empty())
            {
                refresh(store);
            }
            Ok(json!({"name":token,"changed":created}))
        }
        Command::Duplicate(_) if store.domain() == Domain::Tasks => {
            let original = store.get(field(v, "id")?)?;
            if original["revision"] != v["revision"] {
                return Err(haru_model::Error::Conflict("Task changed. Try again."));
            }
            let copy = haru_model::tasks::duplicate(
                &original,
                field(v, "data")?,
                v["now"].as_f64().ok_or("Missing timestamp")?,
            )?;
            let rows = std::slice::from_ref(&copy);
            let mut inverse = creation_patches(rows);
            store.create_tasks_with_undo(rows, None, &mut inverse)?;
            let token = serde_json::to_string(&inverse)?;
            if let Some(path) = index {
                let _ = store.index(path, Some(&copy));
            }
            Ok(json!({"name":token}))
        }
        Command::ImportArchive(_) => {
            let archive: Value = serde_json::from_str(field(v, "data")?)?;
            store.import_archive(&archive)?;
            refresh(store);
            Ok(json!({}))
        }
        Command::EditBoard(_) => {
            let (row, token) = store.edit_board(
                field(v, "id")?,
                v["revision"].as_i64().ok_or("Missing revision")?,
                &v["changes"],
                v["now"].as_f64().ok_or("Missing timestamp")?,
                &v["media"],
            )?;
            if let Some(path) = index {
                let _ = store.index(path, Some(&row));
            }
            Ok(json!({"name":token}))
        }
        Command::Save(_) | Command::SaveProperties(_) => {
            let row: Value = serde_json::from_str(field(v, "data")?)?;
            let token = if action == "saveProperties" {
                store.save_properties(&row, &v["media"])?
            } else {
                store.save_with_files(&row, &v["media"])?;
                None
            };
            if let Some(path) = index {
                let _ = store.index(path, Some(&row));
            }
            if store.domain() == Domain::Tasks && (token.is_some() ||
                (row.get("kind").is_none() && row["taskReference"].is_null() && row["collectionID"].is_string())) {
                return Ok(json!({"name":token,"rows":[store.get(field(&row,"id")?)?]}));
            }
            Ok(json!({"name": token}))
        }
        Command::Toggle(_) if store.domain() == Domain::Tasks => {
            let row = store.get(field(v, "id")?)?;
            if !permitted(&row, v)
                || haru_model::historical_completion(&row, v).is_some()
                || row["trashed"] != false
                || row["revision"] != v["revision"]
            {
                return Err(haru_model::Error::Conflict("Task changed. Try again."));
            }
            let now = v["now"].as_f64().ok_or("Missing timestamp")?;
            store.change_tasks(&json!({"now":now,"targets":[{"id":row["id"],"revision":row["revision"]}],"command":"toggle"}))?;
            Ok(json!({}))
        }
        _ => Err("Unknown operation".into()),
    }
}
thread_local! {static STORES:RefCell<HashMap<String,Store>>=RefCell::new(HashMap::new());}
pub fn request(input: &str) -> Result<Value> {
    request_with_key(input, None)
}
pub fn request_with_key(input: &str, key: Option<&[u8]>) -> Result<Value> {
    request_value(haru_api::decode_json(input)?,key)
}
pub fn request_value(v:Value,key:Option<&[u8]>)->Result<Value> {
    if v.get("action").and_then(Value::as_str) == Some("editorV3") {
        return dispatch_editor_v3(&v);
    }
    let command = decode_native(&v)?;
    // Only fixed schema identifiers are allowed in diagnostics.
    let _span = tracing::debug_span!(target:"haru.operations","request", action=command.action()).entered();
    if let Some(reply) = pure(&command, &v) {
        return reply;
    }
    let domain = Domain::parse(field(&v, "domain")?)?;
    let path = field(&v, "path")?;
    if matches!(command, Command::MigrationSnapshot(_)) {
        haru_storage::migration::snapshot(
            domain,
            std::path::Path::new(field(&v, "data")?),
            std::path::Path::new(path),
        )?;
        return Ok(json!({}));
    }
    // A detached preparation can resume on any worker. Give local plan reads
    // a single bounded connection so they reuse the generation-checked catalog.
    // Keep writes and private in-memory databases on their original connections.
    if matches!(command, Command::LocalSchedule(_)) && std::path::Path::new(path).is_absolute() {
        use std::sync::Mutex;
        static SCHEDULER: Mutex<Option<(String, Store)>> = Mutex::new(None);
        let mut slot = SCHEDULER.lock().map_err(|_| "Scheduler unavailable")?;
        if slot.as_ref().is_none_or(|(name, _)| name != path) {
            let store = match key {
                Some(bytes) => Store::open_encrypted(path, domain, bytes)?,
                None => Store::open(path, domain)?,
            };
            *slot = Some((path.to_owned(), store));
        }
        let (_, store) = slot.as_mut().ok_or("Store unavailable")?;
        return checked_dispatch(store, key, domain, &command, &v);
    }
    STORES.with(|slot| {
        let mut stores = slot.borrow_mut();
        if !stores.contains_key(path) {
            let store = match key {
                Some(bytes) => Store::open_encrypted(path, domain, bytes)?,
                None => Store::open(path, domain)?,
            };
            stores.insert(path.to_string(), store);
        }
        let store = stores.get_mut(path).ok_or("Store unavailable")?;
        checked_dispatch(store, key, domain, &command, &v)
    })
}

fn checked_dispatch(store: &mut Store, key: Option<&[u8]>, domain: Domain, command: &Command, v: &Value) -> Result<Value> {
    if !store.accepts_key(key) {
        return Err(haru_model::Error::Conflict("Library protection changed. Quit all Haru apps and reopen."));
    }
    if store.domain() != domain {
        return Err(haru_model::Error::Denied("Wrong database owner"));
    }
    dispatch(store, command, v)
}

pub(crate) fn pure(command: &Command, v: &Value) -> Option<Result<Value>> {
    use haru_model::{editor, lists, tasks, writing};
    Some(match command {
        Command::MigrationPlan(_) => Domain::parse(v["domain"].as_str().unwrap_or_default())
            .and_then(|domain| haru_storage::plan_import(domain, v)),
        Command::Fold(q) => Ok(writing::fold(&q.body, q.caret as usize)),
        Command::NoteOrder(_) => haru_model::notes::order(v),
        Command::Sections(q) => Ok(writing::sections(&q.body)),
        Command::Occurrence(q) => Ok(writing::occurrence(
            &q.body,
            &q.query,
            q.cursor.unwrap_or(0) as usize,
            q.backward.unwrap_or(false),
        )),
        Command::Statistics(q) => Ok(writing::statistics(&q.body)),
        Command::CanvasDocument(q) => haru_model::canvas::CanvasDocument::read(&q.data)
            .and_then(|document| Ok(serde_json::to_value(document)?)),
        Command::PasteHtml(q) => haru_model::clipboard::markdown(&q.body).map(Value::String),
        Command::EditText(_) => editor::command(v),
        Command::Decorations(q) => Ok(editor::decorations(&q.body)),
        Command::Input(q) => Domain::parse(field(v,"domain").unwrap_or(""))
            .and_then(|domain|haru_input::analyze(domain,q,chrono::Utc::now())),
        Command::CapturePlan(q) => crate::capture::plan(&q.body, q.zone.as_deref().unwrap_or("UTC"), q.locale.as_deref()),
        Command::SpokenTasks(q) => Ok(json!(haru_model::productivity::extract(&q.body))),
        Command::FocusPhases(q) => haru_model::productivity::phases(q.start,q.minutes.into()).map(Value::Array),
        Command::Tracking(q) => haru_model::productivity::tracking(v["rows"].as_array()?.as_slice(),&q.today),
        Command::TickTick(q) => haru_model::ticktick::parse(&q.body,&q.zone),
        Command::CaptureTitles(q) => Ok(json!(tasks::capture_titles(&q.body))),
        Command::Outline(q) => Ok(writing::outline(&q.body)),
        Command::Schedule(_) => tasks::plan(v),
        Command::ShiftList(q) => Ok(json!(lists::shift(&q.body, q.line as usize, q.inward))),
        Command::NormalizeLists(q) => Ok(json!(lists::normalize(&q.before, &q.body))),
        Command::ListMarker(q) => Ok(lists::marker(&q.line)),
        _ => return None,
    })
}

fn dispatch_editor_v3(v: &Value) -> Result<Value> {
    use haru_model::editor_v3::{
        apply_outline_command, migrate_from_v2, normalize, replace_all, search, validate,
        DocumentV3, EditorEngine, OutlineCommand, OutlineIndex, SearchOptions, Transaction,
    };
    let op = field(v, "op")?;
    match op {
        "migrateV2" => {
            let doc = migrate_from_v2(&v["blocks"])?;
            Ok(json!({ "doc": doc }))
        }
        "validate" => {
            let doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            validate(&doc)?;
            Ok(json!({ "valid": true }))
        }
        "normalize" => {
            let mut doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            normalize(&mut doc);
            validate(&doc)?;
            Ok(json!({ "doc": doc }))
        }
        "outline" => {
            let doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            let index = OutlineIndex::derive(&doc);
            Ok(json!({ "outline": index }))
        }
        "outlineCommand" => {
            let mut doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            let cmd: OutlineCommand = serde_json::from_value(v["command"].clone())?;
            apply_outline_command(&mut doc, cmd)?;
            let index = OutlineIndex::derive(&doc);
            Ok(json!({ "doc": doc, "outline": index }))
        }
        "dispatch" => {
            let doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            let tx: Transaction = serde_json::from_value(v["tx"].clone())?;
            let mut engine = EditorEngine::new(doc)?;
            if let Some(rev) = v["revision"].as_u64() {
                engine.revision = rev;
            }
            let res = engine.dispatch(tx)?;
            Ok(json!({
                "doc": engine.doc,
                "revision": res.revision,
                "selection": res.selection,
                "changedNodes": res.changed_nodes,
                "removedNodes": res.removed_nodes,
            }))
        }
        "search" => {
            let doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            let query = field(v, "query")?;
            let opts = SearchOptions {
                case_sensitive: v["caseSensitive"].as_bool().unwrap_or(false),
                whole_word: v["wholeWord"].as_bool().unwrap_or(false),
            };
            let engine = EditorEngine::new(doc)?;
            let matches = search(&engine, query, opts);
            Ok(json!({ "matches": matches }))
        }
        "replaceAll" => {
            let doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            let query = field(v, "query")?;
            let replacement = field(v, "replacement")?;
            let opts = SearchOptions {
                case_sensitive: v["caseSensitive"].as_bool().unwrap_or(false),
                whole_word: v["wholeWord"].as_bool().unwrap_or(false),
            };
            let mut engine = EditorEngine::new(doc)?;
            let rev = engine.revision;
            let res = replace_all(&mut engine, query, replacement, opts, rev)?;
            Ok(json!({
                "doc": engine.doc,
                "revision": res.revision,
                "changedNodes": res.changed_nodes,
            }))
        }
        _ => Err("Unknown editorV3 operation".into()),
    }
}
