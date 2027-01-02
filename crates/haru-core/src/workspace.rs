use haru_api::Command;
use haru_model::{field, permitted, Domain, Result};
use haru_storage::Store;
use serde_json::{json, Value};
use std::{
    cell::RefCell,
    collections::HashMap,
    sync::{Arc, Mutex, OnceLock},
};
type NativeEditorSessions =
    HashMap<String, Arc<Mutex<haru_replica::editor_session::EditorSession>>>;
static NATIVE_EDITOR_SESSIONS: OnceLock<Mutex<NativeEditorSessions>> = OnceLock::new();
fn native_editor_sessions() -> &'static Mutex<NativeEditorSessions> {
    NATIVE_EDITOR_SESSIONS.get_or_init(|| Mutex::new(HashMap::new()))
}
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
        Command::LocalSchedule(q) => {
            store.local_schedule(q.version, &serde_json::from_str(&q.data)?)
        }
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
            let bodies = items
                .iter()
                .chain(&groups)
                .flat_map(haru_storage::media::row_references)
                .map(|id| json!(format!("](haru-file:{id})")))
                .collect::<Vec<_>>();
            let media = store.export_files(&bodies)?;
            if store.version()? != version {
                return Err(haru_model::Error::Conflict(
                    "Library changed during backup. Try again.",
                ));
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
        Command::Filter(_) if v["filter"].get("pageSize").is_some() => {
            store.search_page(&v["filter"])
        }
        Command::Filter(_) => Ok(json!({"rows":store.filtered(&v["filter"])?})),
        Command::Search(_) => Ok(json!({"rows":store.search(field(v,"data")?)?})),
        Command::Load(_) | Command::LoadChanges(_) | Command::Previews(_) => {
            if v["version"].as_i64() == Some(version) && !store.recovery_only() {
                return Ok(json!({}));
            }
            if !store.recovery_only() {
                if let Command::LoadChanges(q) = command {
                    if let Ok(Some(rows)) = store.changed_items(q.version, version) {
                        return Ok(json!({"rows":rows,"version":version,"changed":true}));
                    }
                }
            }
            // A document can also become unreadable after a successful upgrade.
            // Retry the full load once after preserving the affected records.
            let (catalog, version) = match store.rows() {
                Ok(rows) => (rows, version),
                Err(haru_model::Error::Json(_) | haru_model::Error::Invalid(_))
                    if !store.recovery_only() =>
                {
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
            let start = edges
                .first()
                .and_then(Value::as_f64)
                .ok_or("Missing date range")?;
            let end = edges
                .last()
                .and_then(Value::as_f64)
                .ok_or("Missing date range")?;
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
            let count = store.import_ticktick(
                &q.body,
                &q.parse_zone,
                v["now"].as_f64().ok_or("Missing time")?,
            )?;
            refresh(store);
            Ok(json!({"changed":true,"name":count.to_string()}))
        }
        Command::CreateTasks(q) => {
            // Legacy clients send a bare array. The envelope commits media in the same receipt.
            let payload: Value = serde_json::from_str(field(v, "data")?)?;
            let rows = payload
                .as_array()
                .or_else(|| payload["tasks"].as_array())
                .ok_or("Missing tasks")?;
            let mut inverse = creation_patches(rows);
            let created = store.create_tasks_with_media(
                rows,
                q.requestID.as_deref(),
                &mut inverse,
                &payload["media"],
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
            if store.domain() == Domain::Tasks
                && (token.is_some()
                    || (row.get("kind").is_none()
                        && row["taskReference"].is_null()
                        && row["collectionID"].is_string()))
            {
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
    request_value(haru_api::decode_json(input)?, key)
}
pub fn request_value(v: Value, key: Option<&[u8]>) -> Result<Value> {
    if v.get("action").and_then(Value::as_str) == Some("editorV3") {
        return dispatch_editor_v3(&v);
    }
    let command = decode_native(&v)?;
    // Only fixed schema identifiers are allowed in diagnostics.
    let _span =
        tracing::debug_span!(target:"haru.operations","request", action=command.action()).entered();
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

fn checked_dispatch(
    store: &mut Store,
    key: Option<&[u8]>,
    domain: Domain,
    command: &Command,
    v: &Value,
) -> Result<Value> {
    if !store.accepts_key(key) {
        return Err(haru_model::Error::Conflict(
            "Library protection changed. Quit all Haru apps and reopen.",
        ));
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
        Command::Input(q) => Domain::parse(field(v, "domain").unwrap_or(""))
            .and_then(|domain| haru_input::analyze(domain, q, chrono::Utc::now())),
        Command::CapturePlan(q) => crate::capture::plan(
            &q.body,
            q.zone.as_deref().unwrap_or("UTC"),
            q.locale.as_deref(),
        ),
        Command::SpokenTasks(q) => Ok(json!(haru_model::productivity::extract(&q.body))),
        Command::FocusPhases(q) => {
            haru_model::productivity::phases(q.start, q.minutes.into()).map(Value::Array)
        }
        Command::Tracking(q) => {
            haru_model::productivity::tracking(v["rows"].as_array()?.as_slice(), &q.today)
        }
        Command::TickTick(q) => haru_model::ticktick::parse(&q.body, &q.zone),
        Command::CaptureTitles(q) => Ok(json!(tasks::capture_titles(&q.body))),
        Command::Outline(q) => Ok(writing::outline(&q.body)),
        Command::Schedule(_) => tasks::plan(v),
        Command::ShiftList(q) => Ok(json!(lists::shift(&q.body, q.line as usize, q.inward))),
        Command::NormalizeLists(q) => Ok(json!(lists::normalize(&q.before, &q.body))),
        Command::ListMarker(q) => Ok(lists::marker(&q.line)),
        _ => return None,
    })
}

fn slice_replacement(
    v: &Value,
    base_revision: u64,
) -> Result<haru_replica::editor_session::NativeEdit> {
    if serde_json::to_vec(&v["slice"])?.len() > haru_model::clipboard::MAX_FRAGMENT_BYTES {
        return Err("Clipboard slice exceeds fragment size limit".into());
    }
    Ok(haru_replica::editor_session::NativeEdit::ReplaceSlice {
        base_revision,
        selection: serde_json::from_value(v["selection"].clone())?,
        slice: serde_json::from_value(v["slice"].clone())?,
        editable: v["editable"].as_bool().unwrap_or(false),
        single_line: v["singleLine"].as_bool().unwrap_or(false),
        allowed_resources: v
            .get("allowedResources")
            .cloned()
            .map(serde_json::from_value)
            .transpose()?
            .unwrap_or_default(),
        require_native_projection: v["requireNativeProjection"].as_bool().unwrap_or(false),
    })
}

fn editor_transaction_response(edit: haru_replica::editor_session::PreparedEdit) -> Value {
    let haru_replica::editor_session::PreparedEdit {
        doc,
        result,
        before,
        projection,
    } = edit;
    use haru_replica::editor_session::NodeLocation;
    use std::collections::BTreeSet;
    let location = |loc: NodeLocation| json!({"parentId":loc.parent,"index":loc.index});
    let mut changed: BTreeSet<_> = result.changed_nodes.into_iter().map(|id| id.0).collect();
    let mut removed: BTreeSet<_> = result.removed_nodes.into_iter().map(|id| id.0).collect();
    // A step can remove an entire subtree while naming just its root. Report
    // every displaced descendant so clients never retain orphaned endpoints.
    let mut structural = Vec::new();
    for change in before.changes(&doc) {
        if change.after.is_none() {
            removed.insert(change.node_id.0.clone());
        } else {
            changed.insert(change.node_id.0.clone());
            removed.remove(change.node_id.as_str());
        }
        structural.push(json!({"nodeId":change.node_id,
            "before":change.before.map(location), "after":change.after.map(location)}));
    }
    changed.retain(|id| !removed.contains(id));
    let mut response = json!({"revision":result.revision,"selection":result.selection,
        "changedNodes":changed,"removedNodes":removed,
        "positionMap":result.position_map.transforms,"structuralChanges":structural,
        "outline":haru_model::editor_v3::OutlineIndex::derive(&doc),"doc":doc});
    if let Some((blocks, body)) = projection {
        response["blocks"] = blocks;
        response["body"] = body.into();
    }
    response
}

fn dispatch_editor_v3(v: &Value) -> Result<Value> {
    use haru_model::editor_v3::{
        execute_command, migrate_from_v2, normalize, search, validate, DocumentV3, EditorCommand,
        EditorEngine, OutlineIndex, SearchOptions, Transaction,
    };
    let op = field(v, "op")?;
    match op {
        "command" => {
            let doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            let mut engine = EditorEngine::new(doc)?;
            if let Some(selection) = v.get("selection") {
                let selection: haru_model::editor_v3::Selection = serde_json::from_value(selection.clone())?;
                if selection.validate(&engine.doc).is_err() {
                    return Err("Invalid command selection".into());
                }
                engine.selection = selection;
            }
            let command: EditorCommand = serde_json::from_value(v["command"].clone())?;
            let result = execute_command(&mut engine, command)?;
            Ok(json!({
                "revision": result.revision,
                "selection": result.selection,
                "changedNodes": result.changed_nodes,
                "removedNodes": result.removed_nodes,
                "positionMap": result.position_map.transforms,
                "outline": OutlineIndex::derive(&engine.doc),
                "doc": engine.doc,
            }))
        }
        "listPrefixes" => {
            let lines: Vec<String> = serde_json::from_value(v["lines"].clone())?;
            let patches =
                haru_model::editor_v3::v2::plan_list_prefixes(&lines, field(v, "command")?)?;
            Ok(
                json!({"patches": patches.into_iter().map(|p| json!({"remove":p.remove,"text":p.text})).collect::<Vec<_>>()}),
            )
        }
        "sessionOpen" => {
            let session_id = field(v, "sessionId")?.to_owned();
            if session_id.is_empty() {
                return Err("Empty editor session id".into());
            }
            let document_id = v["documentId"].as_str().unwrap_or(&session_id).to_owned();
            let peer_id = v["peerId"].as_u64().unwrap_or(1);
            let doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            let mut session = haru_replica::editor_session::EditorSession::with_document(
                document_id,
                peer_id,
                &doc,
            )?;
            session.use_native_history();
            if let Some(revision) = v["revision"].as_u64() {
                session.initialize_revision(revision)?;
            }
            let mut state = editor_history_state(&session);
            state["doc"] = serde_json::to_value(session.prepare_publications()?)?;
            let mut sessions = native_editor_sessions()
                .lock()
                .map_err(|_| "Editor session registry unavailable")?;
            if sessions.contains_key(&session_id) {
                return Err("Editor session already exists".into());
            }
            sessions.insert(session_id, Arc::new(Mutex::new(session)));
            Ok(state)
        }
        "sessionDispatch"
        | "sessionReplaceSlice"
        | "sessionPreparePublication"
        | "sessionFinishPublication" => {
            let session = native_editor_sessions()
                .lock()
                .map_err(|_| "Editor session registry unavailable")?
                .get(field(v, "sessionId")?)
                .cloned()
                .ok_or("Unknown editor session")?;
            let mut session = session.lock().map_err(|_| "Editor session unavailable")?;
            let expected = v["expectedRevision"]
                .as_u64()
                .ok_or("Missing expectedRevision")?;
            let expected_document = v["expectedDocumentRevision"]
                .as_u64()
                .ok_or("Missing expectedDocumentRevision")?;
            let operation_id = field(v, "operationId")?;
            if op == "sessionPreparePublication" {
                let map = session.prepare_native_publication(
                    operation_id,
                    expected,
                    expected_document,
                    serde_json::from_value(v.clone())?,
                )?;
                return Ok(
                    json!({"operationId":operation_id, "positionMap":map.map(|m|m.transforms)}),
                );
            }
            if op == "sessionFinishPublication" {
                let history_ids = session.finish_native_publication(
                    operation_id,
                    expected,
                    expected_document,
                    v["accepted"]
                        .as_bool()
                        .ok_or("Missing publication outcome")?,
                )?;
                return Ok(
                    json!({"operationId":operation_id, "sessionRevision":session.revision(),
                    "revision":session.native_document_revision(),"historyIds":history_ids,
                    "undo":session.history_ids(),"redo":session.redo_history_ids()}),
                );
            }
            if session.publication_pending() {
                return Err("Publication in progress".into());
            }
            if session.replay_pending() {
                return Err("History replay in progress".into());
            }
            let edit = if op == "sessionReplaceSlice" {
                slice_replacement(v, v["baseRevision"].as_u64().ok_or("Missing baseRevision")?)?
            } else {
                serde_json::from_value::<Transaction>(v["tx"].clone())?.into()
            };
            let input = v
                .get("input")
                .cloned()
                .map(serde_json::from_value)
                .transpose()?;
            let prepared =
                session.dispatch_native(operation_id, expected, expected_document, input, edit)?;
            let mut response = editor_transaction_response(prepared);
            response["sessionRevision"] = session.revision().into();
            response["operationId"] = operation_id.into();
            Ok(response)
        }
        "extractSlice" => {
            let doc = serde_json::from_value(v["doc"].clone())?;
            let selection = serde_json::from_value(v["selection"].clone())?;
            use haru_model::editor_v3::slice::{DocumentSlice, SliceExtraction};
            match DocumentSlice::extract_selection(&doc, &selection)? {
                SliceExtraction::Empty => {
                    Ok(json!({"status":"empty","slice":null,"plainText":null}))
                }
                SliceExtraction::Unsupported => {
                    Ok(json!({"status":"unsupported","slice":null,"plainText":null}))
                }
                SliceExtraction::Content { selection, slice } => {
                    let plain = slice.plain_text()?;
                    Ok(
                        json!({"status":"content","selection":selection,"slice":slice,"plainText":plain}),
                    )
                }
            }
        }
        "replaceSlice" => {
            let doc = serde_json::from_value(v["doc"].clone())?;
            let edit = slice_replacement(v, v["baseRevision"].as_u64().unwrap_or_default())?;
            Ok(editor_transaction_response(edit.prepare(doc)?))
        }
        "sessionClose" => {
            let mut sessions = native_editor_sessions()
                .lock()
                .map_err(|_| "Editor session registry unavailable")?;
            let id = field(v, "sessionId")?;
            if let Some(session) = sessions.get(id) {
                if session
                    .lock()
                    .map_err(|_| "Editor session unavailable")?
                    .replay_pending()
                {
                    return Err("History replay in progress".into());
                }
            }
            let removed = sessions.remove(id).is_some();
            Ok(json!({"closed":removed}))
        }
        "historyRecord" | "historyUndo" | "historyRedo" | "historyDrop" | "historyClear"
        | "historyClose" | "historyPrepare" | "historyFinish" | "historySnapshot"
        | "historyMap" => {
            let session = native_editor_sessions()
                .lock()
                .map_err(|_| "Editor session registry unavailable")?
                .get(field(v, "sessionId")?)
                .cloned()
                .ok_or("Unknown editor session")?;
            let mut session = session.lock().map_err(|_| "Editor session unavailable")?;
            if session.publication_pending() {
                return Err("Publication in progress".into());
            }
            if session.replay_pending() && op != "historyFinish" {
                return Err("History replay in progress".into());
            }
            let key = if op == "historyRecord" {
                "baseRevision"
            } else {
                "expectedRevision"
            };
            let expected = v[key].as_u64().ok_or("Missing history revision")?;
            if session.revision() != expected || expected == u64::MAX {
                return Err("Stale editor revision".into());
            }
            let mut moved = None;
            let mut event = None;
            match op {
                "historyRecord" if v.get("record").is_some() => {
                    session.record_native(
                        field(v, "txId")?.to_owned(),
                        serde_json::from_value(v["record"].clone())?,
                    )?;
                }
                "historySnapshot" => return Ok(json!({"events":session.native_snapshot()})),
                "historyMap" => {
                    let maps: Vec<_> = serde_json::from_value(v["maps"].clone())?;
                    session.remap_native(&maps)?;
                }
                "historyRecord" => {
                    session.history_record(
                        field(v, "txId")?.to_owned(),
                        v["merge"].as_bool().unwrap_or(false),
                    )?;
                }
                "historyPrepare" => {
                    event = session.native_event(field(v, "txId")?);
                    session.prepare_replay(
                        field(v, "token")?,
                        field(v, "txId")?,
                        v["undo"].as_bool().ok_or("Missing replay direction")?,
                    )?;
                }
                "historyFinish" => {
                    moved = session.finish_replay(
                        field(v, "token")?,
                        v["applied"].as_bool().ok_or("Missing replay outcome")?,
                    )?;
                }
                "historyUndo" => moved = Some(session.history_undo(field(v, "txId")?)?),
                "historyRedo" => moved = Some(session.history_redo(field(v, "txId")?)?),
                "historyDrop" => {
                    let ids: Vec<String> = serde_json::from_value(v["ids"].clone())?;
                    session.history_drop(&ids);
                }
                "historyClear" => session.history_clear(),
                "historyClose" => {
                    session.close_native_group();
                    session.close_history();
                }
                _ => unreachable!(),
            }
            if op == "historyRecord" || moved.is_some() {
                session.advance_external_revision(expected)?;
            }
            let mut state = editor_history_state(&session);
            if let Some(event) = event {
                state["event"] = event;
            }
            if let Some(tx_id) = moved {
                state["txId"] = tx_id.into();
            }
            Ok(state)
        }
        "nativeProjection" => {
            let doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            let (blocks, body) = haru_model::editor_v3::v2::project_to_v2_derived(&doc)?
                .ok_or("Cannot project this document without losing content")?;
            Ok(json!({ "blocks": blocks, "body": body }))
        }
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
        "planReplaceAll" => {
            let doc: DocumentV3 = serde_json::from_value(v["doc"].clone())?;
            let query = field(v, "query")?;
            let replacement = field(v, "replacement")?;
            let opts = SearchOptions {
                case_sensitive: v["caseSensitive"].as_bool().unwrap_or(false),
                whole_word: v["wholeWord"].as_bool().unwrap_or(false),
            };
            let engine = EditorEngine::new(doc)?;
            let steps = haru_model::editor_v3::search::replacement_steps(
                &engine,
                query,
                replacement,
                opts,
            )?;
            Ok(json!({"steps":steps}))
        }
        _ => Err("Unknown editorV3 operation".into()),
    }
}

fn editor_history_state(session: &haru_replica::editor_session::EditorSession) -> Value {
    json!({"revision":session.revision(),"documentRevision":session.native_document_revision(),"undo":session.history_ids(),"redo":session.redo_history_ids(),
        "canUndo":!session.history_ids().is_empty(),"canRedo":!session.redo_history_ids().is_empty()})
}

#[cfg(test)]
mod editor_session_dispatch_tests {
    use super::*;
    #[test]
    fn publication_validates_all_history_before_acceptance_and_retries_once() {
        use haru_model::editor_v3::{DocumentV3, Node};
        let id = uuid::Uuid::new_v4().to_string();
        let send = |mut request: Value| {
            request["sessionId"] = json!(id);
            dispatch_editor_v3(&request)
        };
        let initial = Node::paragraph("p", "a");
        send(json!({"op":"sessionOpen","doc":DocumentV3::new(vec![initial.clone()])})).unwrap();
        let entry = |tx, start, text| {
            json!({"txId":tx,"record":{
            "view":"one","origin":"userKeyboard","intent":"typing","policy":"coalesce",
            "time":start,"interval":500,"bytes":32,"before":{"document":{}},"after":{"document":{}},
            "operation":{"replaceText":{"range":[start,0],"removed":{"text":"","runs":[]},
                "inserted":{"text":text,"runs":[]}}}}})
        };
        let prepare = json!({"op":"sessionPreparePublication","operationId":"typing","expectedRevision":0,
            "expectedDocumentRevision":0,"baseRevision":0,"start":0,"removed":[initial],
            "inserted":[Node::paragraph("p", "abc")],"history":[entry("b",1,"b"),entry("c",2,"c")]});
        let mut finish = json!({"op":"sessionFinishPublication","operationId":"typing","expectedRevision":0,
            "expectedDocumentRevision":0,"accepted":false});
        let mut invalid = prepare.clone();
        invalid["history"][1]["record"]["origin"] = json!("remoteSync");
        assert!(send(invalid).is_err());
        let mut duplicate = prepare.clone();
        duplicate["history"][1]["txId"] = json!("b");
        assert!(send(duplicate).is_err());
        send(prepare.clone()).unwrap();
        let refused = send(finish.clone()).unwrap();
        assert_eq!(refused["sessionRevision"], 0);
        assert_eq!(refused["revision"], 0);
        assert_eq!(refused["undo"], json!([]));
        assert_eq!(
            send(json!({"op":"historySnapshot","expectedRevision":0})).unwrap()["events"],
            json!({})
        );
        send(prepare).unwrap();
        finish["accepted"] = true.into();
        let committed = send(finish.clone()).unwrap();
        assert_eq!(committed["sessionRevision"], 1);
        assert_eq!(committed["revision"], 1);
        assert_eq!(committed["historyIds"], json!(["b", "b"]));
        assert_eq!(committed["undo"], json!(["b"]));
        assert!(send(finish).is_err());
        let event = send(json!({"op":"historyPrepare","expectedRevision":1,"token":"undo","txId":"b","undo":true})).unwrap();
        assert_eq!(
            event["event"]["payload"]["operations"]
                .as_array()
                .unwrap()
                .len(),
            2
        );
        let undone =
            send(json!({"op":"historyFinish","expectedRevision":1,"token":"undo","applied":true}))
                .unwrap();
        assert_eq!(undone["undo"], json!([]));
        assert_eq!(undone["redo"], json!(["b"]));
        send(json!({"op":"sessionClose"})).unwrap();
    }

    #[test]
    fn publication_requires_matching_ack_and_preserves_mark_only_changes() {
        use haru_model::editor_v3::{DocumentV3, Node, Selection};
        let id = uuid::Uuid::new_v4().to_string();
        let send = |mut request: Value| {
            request["sessionId"] = json!(id);
            dispatch_editor_v3(&request)
        };
        let initial = Node::paragraph("p", "é");
        let next = Node::paragraph("p", "e\u{301}🌱");
        send(json!({"op":"sessionOpen", "doc":DocumentV3::new(vec![initial.clone()])})).unwrap();
        let prepare = json!({"op":"sessionPreparePublication","operationId":"typing","expectedRevision":0,
            "expectedDocumentRevision":0,"baseRevision":9,"start":0,"removed":[initial],"inserted":[next]});
        let finish = json!({"op":"sessionFinishPublication","operationId":"typing","expectedRevision":0,
            "expectedDocumentRevision":0,"accepted":true});
        let map = send(prepare.clone()).unwrap();
        assert_eq!(
            map["positionMap"],
            json!([{"kind":"replaceText","nodeId":"p","start":0,"removedLen":1,"insertedLen":4}])
        );
        assert!(send(prepare.clone()).is_err());
        assert!(send(json!({"op":"historyClear","expectedRevision":0})).is_err());
        let mut wrong = finish.clone();
        wrong["operationId"] = "other".into();
        assert!(send(wrong).is_err());
        let mut refused = finish.clone();
        refused["accepted"] = false.into();
        assert_eq!(send(refused).unwrap()["sessionRevision"], 0);
        send(prepare.clone()).unwrap();
        assert_eq!(send(finish.clone()).unwrap()["revision"], 10);
        assert!(send(finish.clone()).is_err());
        let mut style = prepare;
        style["expectedRevision"] = json!(1);
        style["baseRevision"] = json!(10);
        style["expectedDocumentRevision"] = json!(10);
        style["removed"] = json!([next]);
        style["inserted"][0]["content"]["marks"] =
            json!([{"kind":{"type":"bold"},"start":2,"length":2}]);
        assert!(send(style.clone()).is_err());
        style["operationId"] = "style".into();
        for (key, invalid) in [
            ("expectedRevision", 0),
            ("expectedDocumentRevision", 9),
            ("start", 1),
        ] {
            let mut stale = style.clone();
            stale[key] = json!(invalid);
            assert!(send(stale).is_err());
        }
        let mut invalid = style.clone();
        invalid["inserted"][0]["content"]["marks"][0]["length"] = json!(1);
        assert!(send(invalid).is_err());
        assert_eq!(send(style).unwrap()["positionMap"], json!([]));
        send(
            json!({"op":"sessionFinishPublication","operationId":"style","expectedRevision":1,
            "expectedDocumentRevision":10,"accepted":true}),
        )
        .unwrap();
        let command = send(
            json!({"op":"sessionDispatch","operationId":"command","expectedRevision":2,
            "expectedDocumentRevision":11, "tx":{"base_revision":11,"origin":"command",
            "steps":[{"step":"replaceText","node_id":"p","start":0,"removed_len":0,"text":"!"}],
            "selection_before":Selection::caret("p",0)}}),
        )
        .unwrap();
        assert_eq!(
            command["doc"]["nodes"][0]["content"]["marks"][0]["start"],
            3
        );
        assert_eq!(command["doc"]["nodes"][0]["content"]["text"], "!e\u{301}🌱");
        send(json!({"op":"sessionClose"})).unwrap();
    }

    #[test]
    fn native_semantic_command_and_history_share_revision_and_reject_replay() {
        let id = uuid::Uuid::new_v4().to_string();
        let source =
            haru_model::editor_v3::DocumentV3::new(vec![haru_model::editor_v3::Node::paragraph(
                "p", "🌱",
            )]);
        dispatch_editor_v3(&json!({"op":"sessionOpen", "sessionId":id, "doc":source})).unwrap();
        let request = json!({"op":"sessionDispatch","expectedRevision":0,"sessionId":id,"operationId":"op-1","expectedDocumentRevision":0,
            "tx":{"base_revision":0,"origin":"command","steps":[
                {"step":"replaceText","node_id":"p","start":2,"removed_len":0,"text":"!"}],
                "selection_before":haru_model::editor_v3::Selection::caret("p",2)}});
        let mut invalid = request.clone();
        invalid["tx"]["steps"][0]["start"] = json!(1);
        assert!(dispatch_editor_v3(&invalid).is_err());
        let result = dispatch_editor_v3(&request).unwrap();
        assert_eq!(result["doc"]["nodes"][0]["content"]["text"], "🌱!");
        assert_eq!(result["sessionRevision"], 1);
        assert_eq!(result["operationId"], "op-1");
        assert_eq!(
            result["positionMap"],
            json!([{"kind":"replaceText","nodeId":"p","start":2,"removedLen":0,"insertedLen":1}])
        );
        assert_eq!(result["structuralChanges"], json!([]));
        let mut duplicate = request.clone();
        duplicate["expectedRevision"] = json!(1);
        duplicate["expectedDocumentRevision"] = json!(1);
        duplicate["tx"]["base_revision"] = json!(1);
        assert!(dispatch_editor_v3(&duplicate).is_err());
        assert!(dispatch_editor_v3(&request).is_err());
        let mut stale = request.clone();
        stale["expectedRevision"] = json!(1);
        stale["operationId"] = json!("op-2");
        stale["input"] = json!(source);
        assert!(dispatch_editor_v3(&stale).is_err());
        stale.as_object_mut().unwrap().remove("input");
        stale["expectedDocumentRevision"] = json!(1);
        assert!(dispatch_editor_v3(&stale).is_err());
        stale["tx"]["base_revision"] = json!(1);
        stale["tx"]["selection_after"] = json!(haru_model::editor_v3::Selection::caret("p", 1));
        assert!(dispatch_editor_v3(&stale).is_err());
        let recorded = dispatch_editor_v3(&json!({"op":"historyRecord","sessionId":id,
            "baseRevision":1,"txId":"native-1"}))
        .unwrap();
        assert_eq!(recorded["undo"], json!(["native-1"]));
        assert_eq!(recorded["revision"], 2);
        dispatch_editor_v3(&json!({"op":"sessionClose","sessionId":id})).unwrap();
        assert!(dispatch_editor_v3(&request).is_err());
    }

    #[test]
    fn ordered_maps_include_utf16_and_sibling_changes() {
        use haru_model::editor_v3::{DocumentV3, Node, Selection};
        let id = uuid::Uuid::new_v4().to_string();
        let doc = DocumentV3::new(vec![Node::paragraph("p", "ab"), Node::paragraph("q", "c")]);
        dispatch_editor_v3(&json!({"op":"sessionOpen","sessionId":id,"doc":doc})).unwrap();
        let request = json!({"op":"sessionDispatch","sessionId":id,"operationId":"split",
            "expectedRevision":0,"expectedDocumentRevision":0,
            "tx":{"base_revision":0,"origin":"command","selection_before":Selection::caret("p",2),
                "steps":[{"step":"replaceText","node_id":"p","start":1,"removed_len":0,"text":"🌱"},
                         {"step":"splitNode","node_id":"p","offset":3,"new_node_id":"mid"}]}});
        let response = dispatch_editor_v3(&request).unwrap();
        assert_eq!(
            response["positionMap"],
            json!([
            {"kind":"replaceText","nodeId":"p","start":1,"removedLen":0,"insertedLen":2},
            {"kind":"splitNode","originalId":"p","newId":"mid","splitOffset":3}])
        );
        assert_eq!(response["selection"], json!(Selection::caret("mid", 1)));
        assert_eq!(
            response["structuralChanges"],
            json!([
            {"nodeId":"q","before":{"parentId":null,"index":1},"after":{"parentId":null,"index":2}},
            {"nodeId":"mid","before":null,"after":{"parentId":null,"index":1}}])
        );
        dispatch_editor_v3(&json!({"op":"sessionClose","sessionId":id})).unwrap();
    }

    #[test]
    fn headless_slice_replace_requires_editable_destination() {
        use haru_model::editor_v3::{DocumentV3, Node, Selection};
        let doc = DocumentV3::new(vec![Node::paragraph("p", "ab")]);
        let extracted =
            dispatch_editor_v3(&json!({"op":"extractSlice","doc":doc,"selection":Selection::All}))
                .unwrap();
        assert_eq!(extracted["plainText"], "ab");
        let mut replace = json!({"op":"replaceSlice","doc":doc,"selection":Selection::All,"slice":extracted["slice"]});
        assert!(dispatch_editor_v3(&replace).is_err());
        replace["editable"] = json!(true);
        let result = dispatch_editor_v3(&replace).unwrap();
        assert_eq!(result["doc"]["nodes"][0]["content"]["text"], "ab");
        assert_ne!(result["doc"]["nodes"][0]["id"], "p");
    }

    #[test]
    fn persistent_slice_requires_lossless_projection_before_publication() {
        use haru_model::editor_v3::{DocumentV3, Node, Selection};
        let id = uuid::Uuid::new_v4().to_string();
        let source = DocumentV3::new(vec![Node::paragraph("p", "old")]);
        dispatch_editor_v3(&json!({"op":"sessionOpen","sessionId":id,"doc":source})).unwrap();
        let extracted = dispatch_editor_v3(
            &json!({"op":"extractSlice","doc":source,"selection":Selection::All}),
        )
        .unwrap();
        assert_eq!(extracted["status"], "content");
        let mut request = json!({"op":"sessionReplaceSlice","sessionId":id,"operationId":"paste",
            "expectedRevision":0,"expectedDocumentRevision":0,"baseRevision":4,
            "selection":Selection::All,"slice":extracted["slice"],"editable":true,
            "requireNativeProjection":true});
        request["slice"]["nodes"][0]["content"]["text"] = json!("multiple\nlines");
        assert!(dispatch_editor_v3(&request)
            .unwrap_err()
            .to_string()
            .contains("without losing content"));
        request["slice"]["nodes"][0]["content"]["text"] = json!("new");
        let response = dispatch_editor_v3(&request).unwrap();
        assert_eq!(response["revision"], 5);
        assert_eq!(response["sessionRevision"], 1);
        assert_eq!(response["body"], "new");
        assert_eq!(response["blocks"][0]["text"], "new");
        assert_eq!(response["removedNodes"], json!(["p"]));
        assert!(dispatch_editor_v3(&request).is_err());
        let inserted = &response["doc"]["nodes"][0]["id"];
        let next = json!({"op":"sessionDispatch","sessionId":id,"operationId":"typing",
            "expectedRevision":1,"expectedDocumentRevision":5,
            "tx":{"base_revision":5,"origin":"nativeTyping","selection_before":response["selection"],
                  "steps":[{"step":"replaceText","node_id":inserted,"start":3,"removed_len":0,"text":"!"}]}});
        assert_eq!(
            dispatch_editor_v3(&next).unwrap()["doc"]["nodes"][0]["content"]["text"],
            "new!"
        );
        dispatch_editor_v3(&json!({"op":"sessionClose","sessionId":id})).unwrap();
    }

    #[test]
    fn native_history_replays_grouped_payload_after_view_handoff_and_discards_abandoned_branch() {
        let id = uuid::Uuid::new_v4().to_string();
        let send = |mut input: Value| {
            input["sessionId"] = json!(id);
            dispatch_editor_v3(&input)
        };
        let doc =
            haru_model::editor_v3::DocumentV3::new(vec![haru_model::editor_v3::Node::paragraph(
                "p", "Hello",
            )]);
        send(json!({"op":"sessionOpen", "doc":doc})).unwrap();
        let caret = |offset| {
            json!({"text":{"anchor":{"offset":offset,"blockID":"p"},
            "head":{"offset":offset,"blockID":"p"},"affinity":"upstream"}})
        };
        let record = |revision: u64, start: usize, view: &str, tx: &str, text: &str| {
            let length = text.encode_utf16().count();
            send(
                json!({"op":"historyRecord","baseRevision":revision,"txId":tx,
                "record":{"view":view,"origin":"userKeyboard","intent":"typing","policy":"coalesce",
                    "time":revision * 100, "interval":500,
                    "bytes":132,"before":caret(start),"after":caret(start+length),
                    "operation":{"replaceText":{"range":[start,0],"removed":{"text":"","runs":[]},
                        "inserted":{"text":text,"runs":[]}}}}}),
            )
            .unwrap()
        };
        record(0, 5, "one", "a", "하");
        assert_eq!(record(1, 6, "one", "b", "😀")["undo"], json!(["a"]));
        assert_eq!(record(2, 8, "two", "c", "!")["undo"], json!(["a", "c"]));
        let replay = |rev, tx, undo, applied| {
            let response = send(json!({"op":"historyPrepare","expectedRevision":rev,
                "token":"token","txId":tx,"undo":undo}))
            .unwrap();
            send(json!({"op":"historyFinish","expectedRevision":rev,"token":"token","applied":applied})).unwrap();
            response["event"].clone()
        };
        replay(3, "c", true, true);
        let refused = replay(4, "a", true, false);
        let event = replay(4, "a", true, true);
        assert_eq!(event, refused);
        assert_eq!(event["view"], "one");
        assert_eq!(event["payload"]["before"], caret(5));
        assert_eq!(event["payload"]["after"], caret(8));
        assert_eq!(
            event["payload"]["operations"][1]["replaceText"]["inserted"]["text"],
            "😀"
        );
        assert_eq!(event, replay(5, "a", false, true));
        let branch = record(6, 8, "one", "new", "?");
        assert_eq!(branch["redo"], json!([]));
        assert_eq!(branch["undo"], json!(["a", "new"]));
        let snapshot = send(json!({"op":"historySnapshot","expectedRevision":7})).unwrap();
        assert!(snapshot["events"].get("c").is_none());
        send(json!({"op":"sessionClose"})).unwrap();
    }

    #[test]
    fn history_dispatch_refusal_preserves_order_and_allows_retry_in_both_directions() {
        let id = uuid::Uuid::new_v4().to_string();
        let send = |mut input: Value| {
            input["sessionId"] = json!(id);
            dispatch_editor_v3(&input)
        };
        let doc =
            haru_model::editor_v3::DocumentV3::new(vec![haru_model::editor_v3::Node::paragraph(
                "p", "Hello",
            )]);
        send(json!({"op":"sessionOpen", "doc":doc})).unwrap();
        for (revision, tx) in ["a", "b", "c"].iter().enumerate() {
            send(json!({"op":"historyRecord","baseRevision":revision,"txId":tx})).unwrap();
        }
        send(json!({"op":"historyUndo","expectedRevision":3,"txId":"c"})).unwrap();
        for (revision, undo) in [(4, true), (5, false)] {
            let before = send(json!({"op":"historyClose","expectedRevision":revision})).unwrap();
            let prepare = |token| {
                send(json!({"op":"historyPrepare","expectedRevision":revision,
                "txId":"b","undo":undo,"token":token}))
            };
            let finish = |token, applied| {
                send(json!({"op":"historyFinish",
                "expectedRevision":revision,"token":token,"applied":applied}))
            };
            assert_eq!(prepare("first").unwrap(), before);
            assert!(prepare("second").is_err());
            assert!(send(json!({"op":"historyClear","expectedRevision":revision})).is_err());
            assert!(send(json!({"op":"sessionClose"})).is_err());
            assert!(finish("wrong", true).is_err());
            assert_eq!(finish("first", false).unwrap(), before);
            assert_eq!(prepare("retry").unwrap(), before);
            assert!(finish("first", true).is_err());
            let after = finish("retry", true).unwrap();
            assert_eq!(after["revision"], revision + 1);
            assert_eq!(after["documentRevision"], before["documentRevision"]);
            assert_eq!(after["txId"], "b");
            assert_eq!(
                after["undo"],
                if undo {
                    json!(["a"])
                } else {
                    json!(["a", "b"])
                }
            );
            assert_eq!(
                after["redo"],
                if undo {
                    json!(["b", "c"])
                } else {
                    json!(["c"])
                }
            );
            assert!(finish("retry", true).is_err());
        }
        send(json!({"op":"sessionClose"})).unwrap();
    }

    #[test]
    fn history_dispatch_rejects_stale_revisions_without_mutation() {
        let session_id = format!("history-dispatch-test-{}", uuid::Uuid::new_v4());
        let document = json!({"version":3,"nodes":[{"id":"p1","kind":"paragraph","content":{"text":"Hello","marks":[]}}]});
        let opened = dispatch_editor_v3(&json!({"op":"sessionOpen","sessionId":session_id,"documentId":"doc","peerId":1,"revision":9,"doc":document})).unwrap();
        assert_eq!(opened["revision"], 9);
        assert!(dispatch_editor_v3(&json!({"op":"historyRecord","sessionId":session_id,"baseRevision":8,"txId":"tx-1","merge":false})).is_err());
        let recorded = dispatch_editor_v3(&json!({"op":"historyRecord","sessionId":session_id,"baseRevision":9,"txId":"tx-1","merge":false})).unwrap();
        assert_eq!(recorded["revision"], 10);
        assert_eq!(recorded["undo"], json!(["tx-1"]));
        assert!(dispatch_editor_v3(
            &json!({"op":"historyUndo","sessionId":session_id,"expectedRevision":9,"txId":"tx-1"})
        )
        .is_err());
        for op in ["historyClose", "historyDrop", "historyClear"] {
            for revision in [Value::Null, json!(9)] {
                assert!(dispatch_editor_v3(&json!({"op":op,"sessionId":session_id,
                    "expectedRevision":revision,"ids":["tx-1"]}))
                .is_err());
            }
        }
        let still_recorded = dispatch_editor_v3(&json!({"op":"historyClose",
            "sessionId":session_id,"expectedRevision":10}))
        .unwrap();
        assert_eq!(still_recorded["undo"], json!(["tx-1"]));
        assert_eq!(still_recorded["revision"], 10);
        let undone = dispatch_editor_v3(
            &json!({"op":"historyUndo","sessionId":session_id,"expectedRevision":10,"txId":"tx-1"}),
        )
        .unwrap();
        assert_eq!(undone["txId"], "tx-1");
        assert_eq!(undone["undo"], json!([]));
        assert_eq!(undone["redo"], json!(["tx-1"]));
        let redone = dispatch_editor_v3(
            &json!({"op":"historyRedo","sessionId":session_id,"expectedRevision":11,"txId":"tx-1"}),
        )
        .unwrap();
        assert_eq!(redone["revision"], 12);
        assert_eq!(redone["undo"], json!(["tx-1"]));
        assert_eq!(redone["redo"], json!([]));
        assert_eq!(
            dispatch_editor_v3(&json!({"op":"sessionClose","sessionId":session_id})).unwrap()
                ["closed"],
            true
        );
    }

    #[test]
    fn section_commands_roundtrip_through_editor_v3_ffi() {
        use haru_model::editor_v3::{DocumentV3, NodeKind};
        let doc = json!({"version":3,"nodes":[
            {"id":"p","kind":"paragraph","content":{"text":"Title","marks":[]}}
        ]});
        let wrapped = dispatch_editor_v3(&json!({
            "op":"command","doc":doc,
            "selection":{"kind":"text",
                "anchor":{"node_id":"p","offset":0,"affinity":"downstream"},
                "head":{"node_id":"p","offset":0,"affinity":"downstream"}},
            "command":{"command":"wrapInSection"}
        }))
        .unwrap();
        let next: DocumentV3 = serde_json::from_value(wrapped["doc"].clone()).unwrap();
        assert!(matches!(next.nodes[0].kind, NodeKind::Section { .. }));
        let section = &next.nodes[0];
        let title = section.children().unwrap()[0].id.0.clone();
        let entered = dispatch_editor_v3(&json!({
            "op":"command","doc":wrapped["doc"],
            "selection":{"kind":"text",
                "anchor":{"node_id":title,"offset":0,"affinity":"downstream"},
                "head":{"node_id":title,"offset":0,"affinity":"downstream"}},
            "command":{"command":"enterSectionBody"}
        }))
        .unwrap();
        let doc: DocumentV3 = serde_json::from_value(entered["doc"].clone()).unwrap();
        let NodeKind::Section { children } = &doc.nodes[0].kind else {
            panic!("expected section");
        };
        assert_eq!(children.len(), 2);
        let body = children[1].id.0.clone();
        assert_eq!(entered["selection"]["head"]["node_id"], json!(body));
        let unwrapped = dispatch_editor_v3(&json!({
            "op":"command","doc":entered["doc"],
            "selection":entered["selection"],
            "command":{"command":"unwrapSection"}
        }))
        .unwrap();
        let doc: DocumentV3 = serde_json::from_value(unwrapped["doc"].clone()).unwrap();
        assert_eq!(doc.nodes.len(), 2);
        assert!(matches!(doc.nodes[0].kind, NodeKind::Paragraph { .. }));
        assert_eq!(doc.nodes[0].id.0, "p");
    }
}
