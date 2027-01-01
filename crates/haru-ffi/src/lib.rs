uniffi::setup_scaffolding!();
mod archive;
pub use archive::ImportArchive;

#[derive(uniffi::Record)]
pub struct HaruImportLimits {
    pub file_bytes: u32,
    pub media_bytes: u32,
    pub items: u32,
    pub files: u32,
}

#[uniffi::export]
pub fn haru_import_limits() -> HaruImportLimits {
    HaruImportLimits {
        file_bytes: haru_text::MAX_FILE_BYTES as u32,
        media_bytes: haru_text::MAX_MEDIA_BYTES as u32,
        items: haru_text::MAX_IMPORT_ITEMS as u32,
        files: haru_text::MAX_IMPORT_FILES as u32,
    }
}

#[uniffi::export]
pub fn haru_max_task_depth() -> u32 {
    haru_model::MAX_TASK_DEPTH as u32
}

fn command_error(error: haru_api::Error) -> serde_json::Value {
    let mut response = serde_json::json!({"error": error.to_string()});
    if let haru_api::Error::TaskDepth { limit } = error {
        response["code"] = "task_depth".into();
        response["limit"] = limit.into();
    }
    response
}

#[uniffi::export]
pub fn haru_command(input: String) -> String {
    haru_core::request(&input)
        .unwrap_or_else(command_error)
        .to_string()
}

/// Keep key material out of the JSON command, debug descriptions and replies.
#[uniffi::export]
pub fn haru_protected_command(input: String, key: Vec<u8>) -> String {
    let key = zeroize::Zeroizing::new(key);
    haru_core::request_with_key(&input, Some(&key))
        .unwrap_or_else(command_error)
        .to_string()
}

/// Open only a caller-owned private copy, run the storage upgrade, and return
/// aggregate validation data. Key material never leaves this process.
#[uniffi::export]
pub fn haru_v3_dry_run(
    domain: String,
    source_path: String,
    work_path: String,
    key: Vec<u8>,
) -> String {
    let key = zeroize::Zeroizing::new(key);
    let run = || -> Result<serde_json::Value, String> {
        let source = std::path::Path::new(&source_path);
        let work = std::path::Path::new(&work_path);
        let work_parent = work
            .parent()
            .ok_or_else(|| "Invalid private dry-run path".to_owned())?;
        let temp_root = std::fs::canonicalize(std::env::temp_dir())
            .map_err(|_| "Cannot verify private temporary directory".to_owned())?;
        let canonical_parent = std::fs::canonicalize(work_parent)
            .map_err(|_| "Cannot verify private dry-run directory".to_owned())?;
        #[cfg(unix)]
        use std::os::unix::fs::PermissionsExt;
        if !canonical_parent.starts_with(&temp_root)
            || !work_parent
                .file_name()
                .is_some_and(|name| name.to_string_lossy().starts_with("HaruV3DryRun-"))
            || work_parent.metadata().is_err()
            || source.file_name() != work.file_name()
            || work.exists()
        {
            return Err("V3 dry-run accepts only a new private temporary copy".into());
        }
        #[cfg(unix)]
        if work_parent
            .metadata()
            .map_err(|_| "Cannot inspect private dry-run directory".to_owned())?
            .permissions()
            .mode()
            & 0o077
            != 0
        {
            return Err("V3 dry-run directory must be private".into());
        }
        let domain = match domain.as_str() {
            "Notes" => haru_model::Domain::Notes,
            "Tasks" => haru_model::Domain::Tasks,
            "Journal" => haru_model::Domain::Journal,
            _ => return Err("Unknown library domain".into()),
        };
        let before =
            haru_storage::Store::inspect_encrypted_content_totals(&source_path, domain, &key)
                .map_err(|error| error.to_string())?;
        let expected_app_id = match domain {
            haru_model::Domain::Tasks => 101,
            haru_model::Domain::Notes => 102,
            haru_model::Domain::Journal => 103,
        };
        if before.application_id != expected_app_id || before.integrity != "ok" {
            return Err("Copied library identity or integrity check failed".into());
        }
        haru_storage::Store::copy_encrypted_snapshot(&source_path, &work_path, &key)
            .map_err(|error| error.to_string())?;
        let copied =
            haru_storage::Store::inspect_encrypted_content_totals(&work_path, domain, &key)
                .map_err(|error| error.to_string())?;
        if before != copied {
            return Err("SQLCipher copy did not preserve source snapshot totals".into());
        }
        let store = haru_core::Store::open_encrypted(&work_path, domain, &key)
            .map_err(|error| error.to_string())?;
        let summary = store
            .v3_dry_run_summary()
            .map_err(|error| error.to_string())?;
        drop(store);
        let after = haru_storage::Store::inspect_encrypted_content_totals(&work_path, domain, &key)
            .map_err(|error| error.to_string())?;
        let conservation =
            haru_storage::verify_encrypted_migration_copy(&source_path, &work_path, domain, &key)
                .map_err(|error| {
                    format!(
                        "{error}; copy_summary schema={} rows={} documents={} typed_rows={} v3={} legacy={} recovery_tickets={} recovery_reasons={} promotion_diagnostics={}",
                        summary.schema,
                        summary.rows,
                        summary.documents,
                        summary.typed_rows,
                        summary.v3,
                        summary.legacy,
                        summary.recovery_tickets,
                        summary.recovery_reasons.join(","),
                        summary.promotion_diagnostics.join(",")
                    )
                })?;
        if before.rows + conservation.added_rows as i64 != after.rows
            || before.revision_sum + conservation.added_revision_sum != after.revision_sum
            || before.attachment_references + conservation.attachment_references_proven as i64
                != after.attachment_references
            || before.media_rows != after.media_rows
            || before.media_bytes != after.media_bytes
            || after.integrity != "ok"
        {
            return Err(format!(
                "V3 conversion conservation failed: before_rows={} after_rows={} before_revision_sum={} after_revision_sum={} before_attachment_refs={} after_attachment_refs={} before_media_rows={} after_media_rows={} before_media_bytes={} after_media_bytes={} after_integrity={} prior_rows={} preserved_prior_rows={} added_rows={} added_revision_sum={} recovery_ticket_proofs={} existing_row_attachment_references_proven={} added_row_attachment_references_proven={} attachment_references_proven={} removed_prior_rows={} changed_prior_rows={} recovery_rejections={} tombstone_conflicts={} media_references_missing={} media_digest_mismatches={} prior_row_checks={:?} proof_result={}",
                before.rows,
                after.rows,
                before.revision_sum,
                after.revision_sum,
                before.attachment_references,
                after.attachment_references,
                before.media_rows,
                after.media_rows,
                before.media_bytes,
                after.media_bytes,
                after.integrity,
                conservation.prior_rows,
                conservation.preserved_prior_rows,
                conservation.added_rows,
                conservation.added_revision_sum,
                conservation.recovery_ticket_proofs,
                conservation.existing_row_attachment_references_proven,
                conservation.added_row_attachment_references_proven,
                conservation.attachment_references_proven,
                conservation.removed_prior_rows,
                conservation.changed_prior_rows,
                conservation.recovery_rejections,
                conservation.tombstone_conflicts,
                conservation.media_references_missing,
                conservation.media_digest_mismatches,
                conservation.prior_row_checks,
                conservation.result
            ));
        }
        if summary.schema != 16
            || summary.v3 != summary.documents
            || summary.invalid != 0
            || summary.recovery_tickets != 0
            || summary.recovery_only
        {
            return Err(format!(
                "Copied library did not pass V3 validation: schema={} rows={} documents={} typed_rows={} v3={} legacy={} invalid={} recovery_tickets={} recovery_only={} recovery_reasons={} promotion_diagnostics={}",
                summary.schema,
                summary.rows,
                summary.documents,
                summary.typed_rows,
                summary.v3,
                summary.legacy,
                summary.invalid,
                summary.recovery_tickets,
                summary.recovery_only,
                summary.recovery_reasons.join(","),
                summary.promotion_diagnostics.join(",")
            ));
        }
        serde_json::to_value(serde_json::json!({
            "schema": summary.schema,
            "rows": summary.rows,
            "documents": summary.documents,
            "typed_rows": summary.typed_rows,
            "v3": summary.v3,
            "legacy": summary.legacy,
            "invalid": summary.invalid,
            "recovery_tickets": summary.recovery_tickets,
            "recovery_only": summary.recovery_only,
            "media_rows": summary.media_rows,
            "media_bytes": summary.media_bytes,
            "revision_sum": summary.revision_sum,
            "attachment_references": summary.attachment_references,
            "conservation": conservation,
            "integrity": after.integrity,
            "conservation": "passed"
        }))
        .map_err(|error| error.to_string())
    };
    match run() {
        Ok(summary) => serde_json::json!({"summary": summary}).to_string(),
        Err(error) => serde_json::json!({"error": error}).to_string(),
    }
}

/// Inspect the live encrypted source through a read-only SQLCipher connection.
#[uniffi::export]
pub fn haru_v3_inspect(domain: String, path: String, key: Vec<u8>) -> String {
    let key = zeroize::Zeroizing::new(key);
    let domain = match domain.as_str() {
        "Notes" => haru_model::Domain::Notes,
        "Tasks" => haru_model::Domain::Tasks,
        "Journal" => haru_model::Domain::Journal,
        _ => return serde_json::json!({"error":"Unknown library domain"}).to_string(),
    };
    match haru_storage::Store::inspect_encrypted_v3_summary(&path, domain, &key) {
        Ok(summary) => serde_json::json!({"summary": summary}).to_string(),
        Err(error) => serde_json::json!({"error":error.to_string()}).to_string(),
    }
}

/// Signed app host only. Resolve the database and Keychain material inside
/// the owning sandbox. The child cannot direct a command to another domain.
#[uniffi::export]
pub fn haru_automation(
    domain: String,
    path: String,
    index: Option<String>,
    key: Option<Vec<u8>>,
    grant: String,
    command: String,
) -> String {
    let key = key.map(zeroize::Zeroizing::new);
    let perform = || -> Result<serde_json::Value, haru_api::Error> {
        let grant: haru_api::Grant = serde_json::from_str(&grant)?;
        let domain = haru_api::Domain::parse(&domain)?;
        let command: haru_api::Command = serde_json::from_str(&command)?;
        if grant.domain != domain
            || !command.spec().allowed(&grant)
            || command.required() > grant.access
        {
            return Err(haru_model::Error::Denied("Not authorized"));
        }
        let mut store = match key.as_ref() {
            Some(key) => haru_core::Store::open_encrypted(&path, domain, key)?,
            None => haru_core::Store::open(&path, domain)?,
        };
        use haru_api::{CalendarBlock, Command, File};
        let instruction = match &command {
            Command::Ocr(q) => Some((
                Command::File(File {
                    name: q.name.clone(),
                }),
                "ocr",
            )),
            Command::PublishBlock(q) => Some((
                Command::CalendarBlock(CalendarBlock {
                    id: q.id.clone(),
                    revision: q.revision,
                    day_start: q.day_start,
                    minutes: q.minutes,
                }),
                "publishBlock",
            )),
            Command::CalendarEvents(q) => {
                return Ok(
                    serde_json::json!({"platform":"calendarEvents","date":haru_core::timestamp(&q.date)?}),
                )
            }
            _ => None,
        };
        if let Some((step, platform)) = instruction {
            let result = haru_core::execute(&mut store, &grant, &step, None)?;
            return Ok(serde_json::json!({"platform":platform,"data":result,"args":command}));
        }
        let reply = haru_core::execute(&mut store, &grant, &command, index.as_deref())?;
        Ok(serde_json::json!({"result":reply,"changed":command.required()!=haru_api::Access::Read}))
    };
    perform().unwrap_or_else(command_error).to_string()
}

#[cfg(test)]
#[path = "v3_dry_run_tests.rs"]
mod v3_dry_run_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    #[test]
    fn encrypted_automation_and_native_clients_share_revisions_and_outbox() {
        for d in haru_api::Domain::ALL {
            let scratch = tempfile::tempdir().unwrap();
            let temp = scratch.path();
            let path = temp.join("data.sqlite").to_str().unwrap().to_string();
            let key = vec![23; 32];
            let call = |grant, command: Value| {
                let grant = json!({"domain":grant,"access":"write","actor":"test"});
                serde_json::from_str::<Value>(&haru_automation(
                    d.name().into(),
                    path.clone(),
                    None,
                    Some(key.clone()),
                    grant.to_string(),
                    command.to_string(),
                ))
                .unwrap()
            };
            let mut create = json!({"action":"create","body":"private123"});
            if d != haru_api::Domain::Journal {
                create["title"] = json!("test")
            }
            assert!(call(
                if d == haru_api::Domain::Tasks {
                    haru_api::Domain::Notes
                } else {
                    haru_api::Domain::Tasks
                },
                create.clone()
            )["error"]
                .is_string());
            assert!(!std::path::Path::new(&path).exists());
            let result = call(d, create);
            let row = &result["result"]["row"];
            assert_eq!(row["body"], "private123", "{result}");
            let native = |mut q: Value| {
                q["path"] = json!(path);
                q["domain"] = json!(d);
                serde_json::from_str::<Value>(&haru_protected_command(q.to_string(), key.clone()))
                    .unwrap()
            };
            assert_eq!(native(json!({"action":"load"}))["rows"][0], *row);
            let mut updated = row.clone();
            haru_model::rich::replace_plain_text(&mut updated, "native edit").unwrap();
            updated["revision"] = json!(2);
            assert_eq!(
                native(json!({"action":"save","data":updated.to_string()})),
                json!({"name":null})
            );
            let lookup = call(d, json!({"action":"get","id":row["id"]}));
            assert_eq!(lookup["result"]["row"]["body"], "native edit");
            assert!(call(
                d,
                json!({"action":"append","id":row["id"],"revision":1,"body":"stale"})
            )["error"]
                .is_string());
            assert!(call(d, json!({"action":"syncBind","account":"test"}))["error"].is_string());
            assert!(native(json!({"action":"syncBind","account":"test"}))["error"].is_null());
            assert!(
                !native(json!({"action":"syncPending","account":"test"}))["records"]
                    .as_array()
                    .unwrap()
                    .is_empty()
            );
            let file =
                call(d, json!({"action":"fileKey","payload":"YWJj"}))["result"]["name"].clone();
            let mut media = json!({});
            media[file.as_str().unwrap()] = json!("YWJj");
            let body = format!("[file](haru-file:{})", file.as_str().unwrap());
            assert!(call(d,json!({"action":"update","id":row["id"],"revision":2,"fields":{"body":body},"media":media}))["error"].is_null());
            assert_eq!(
                call(d, json!({"action":"ocr","name":file}))["data"]["payload"],
                "YWJj"
            );
            if d != haru_api::Domain::Notes {
                assert_eq!(
                    call(d, json!({"action":"calendarEvents","date":"today"}))["platform"],
                    "calendarEvents"
                );
            }
            if d == haru_api::Domain::Tasks {
                let block = call(
                    d,
                    json!({"action":"publishBlock","id":row["id"],"revision":3,"dayStart":500}),
                );
                assert_eq!(block["data"]["rows"][0]["title"], "test");
            }
        }
    }
}

#[uniffi::export]
#[allow(clippy::too_many_arguments)]
pub fn haru_envelope(
    seal: bool,
    domain: String,
    purpose: String,
    library: Vec<u8>,
    epoch: u64,
    name: String,
    key: Vec<u8>,
    bytes: Vec<u8>,
) -> Option<Vec<u8>> {
    let key = zeroize::Zeroizing::new(key);
    let bytes = zeroize::Zeroizing::new(bytes);
    let scope = haru_crypto::Scope {
        domain: &domain,
        purpose: &purpose,
        library: &library,
        epoch,
        name: &name,
    };
    if seal {
        scope.seal(&key, &bytes)
    } else {
        scope.open(&key, &bytes)
    }
}
#[uniffi::export]
pub fn haru_policy(current: String, previous: String, write: bool) -> bool {
    haru_crypto::policy::check(&current, &previous, write)
}

#[uniffi::export]
pub fn haru_register_index(path: String, key: Vec<u8>) -> bool {
    haru_core::Store::register_index(path, key)
}

#[uniffi::export]
pub fn haru_advance_policy(
    current: String,
    rotate: bool,
    removed: bool,
    verified: bool,
    close: bool,
) -> Option<String> {
    haru_crypto::policy::advance(&current, rotate, removed, verified, close)
}

#[derive(uniffi::Record)]
pub struct HaruSpan {
    pub kind: String,
    pub start: u64,
    pub length: u64,
    pub target: Option<String>,
    pub file_name: Option<String>,
    pub file_key: Option<String>,
}

#[uniffi::export]
pub fn haru_spans(body: String) -> Vec<HaruSpan> {
    haru_model::editor::spans(&body)
        .into_iter()
        .map(|s| HaruSpan {
            kind: s.kind.into(),
            start: s.start as u64,
            length: s.length as u64,
            file_key: s
                .target
                .as_deref()
                .and_then(haru_model::markdown::file_key)
                .map(str::to_owned),
            file_name: s.file_name,
            target: s.target,
        })
        .collect()
}

fn highlight_spans(spans: Vec<(usize, usize, &'static str)>) -> Vec<HaruSpan> {
    spans
        .into_iter()
        .map(|(start, length, kind)| HaruSpan {
            kind: kind.into(),
            start: start as u64,
            length: length as u64,
            file_key: None,
            file_name: None,
            target: None,
        })
        .collect()
}

#[uniffi::export]
pub fn haru_highlight_code(language: String, source: String) -> Vec<HaruSpan> {
    highlight_spans(haru_model::highlight::highlight_utf16(&language, &source))
}

const HIGHLIGHT_SESSION_LIMIT: usize = 64;

struct HighlightSessionEntry {
    session: std::sync::Mutex<haru_model::highlight::CodeHighlightSession>,
    last_used: std::sync::atomic::AtomicU64,
}

static HIGHLIGHT_SESSIONS: std::sync::LazyLock<
    std::sync::Mutex<std::collections::HashMap<String, std::sync::Arc<HighlightSessionEntry>>>,
> = std::sync::LazyLock::new(|| std::sync::Mutex::new(std::collections::HashMap::new()));

static HIGHLIGHT_TICK: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// Parses a code block with an incremental Tree-sitter session identified by
/// `session_id`. Reusing the id across edits reuses the previous syntax tree.
/// The registry lock is held only for lookup/insertion; each session has its
/// own lock so independent code blocks can parse concurrently.
#[uniffi::export]
pub fn haru_highlight_session_parse(
    session_id: String,
    language: String,
    source: String,
) -> Vec<HaruSpan> {
    use std::sync::atomic::Ordering;
    let entry = {
        let mut sessions = HIGHLIGHT_SESSIONS
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let tick = HIGHLIGHT_TICK.fetch_add(1, Ordering::Relaxed) + 1;
        if let Some(entry) = sessions.get(&session_id) {
            entry.last_used.store(tick, Ordering::Relaxed);
            std::sync::Arc::clone(entry)
        } else {
            if sessions.len() >= HIGHLIGHT_SESSION_LIMIT {
                if let Some(oldest) = sessions
                    .iter()
                    .min_by_key(|(_, entry)| entry.last_used.load(Ordering::Relaxed))
                    .map(|(id, _)| id.clone())
                {
                    sessions.remove(&oldest);
                }
            }
            let entry = std::sync::Arc::new(HighlightSessionEntry {
                session: std::sync::Mutex::new(haru_model::highlight::CodeHighlightSession::new()),
                last_used: std::sync::atomic::AtomicU64::new(tick),
            });
            sessions.insert(session_id, std::sync::Arc::clone(&entry));
            entry
        }
    };
    let spans = {
        let mut session = entry
            .session
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        session.highlight(&language, &source)
    };
    highlight_spans(spans)
}

#[uniffi::export]
pub fn haru_highlight_session_close(session_id: String) {
    if let Ok(mut sessions) = HIGHLIGHT_SESSIONS.lock() {
        sessions.remove(&session_id);
    }
}

#[derive(uniffi::Record)]
pub struct HaruHeading {
    pub title: String,
    pub level: u64,
    pub offset: u64,
}

#[uniffi::export]
pub fn haru_outline(body: String) -> Vec<HaruHeading> {
    haru_model::writing::headings(&body)
        .into_iter()
        .map(|h| HaruHeading {
            title: h.title,
            level: h.level as u64,
            offset: h.offset as u64,
        })
        .collect()
}

#[uniffi::export]
pub fn haru_capture_titles(body: String) -> Vec<String> {
    haru_model::tasks::capture_titles(&body)
}

#[uniffi::export]
pub fn haru_plan_paste(request_json: String) -> String {
    let request: haru_model::clipboard::PastePlanRequest = match serde_json::from_str(&request_json)
    {
        Ok(req) => req,
        Err(err) => return serde_json::json!({"error": err.to_string()}).to_string(),
    };
    match haru_model::clipboard::plan_paste(&request) {
        Ok(plan) => serde_json::to_string(&plan)
            .unwrap_or_else(|e| serde_json::json!({"error": e.to_string()}).to_string()),
        Err(err) => serde_json::json!({"error": err.to_string()}).to_string(),
    }
}

#[uniffi::export]
pub fn haru_table_to_tsv(markdown: String) -> Option<String> {
    haru_model::clipboard::markdown_table_to_tsv(&markdown)
}

#[uniffi::export]
pub fn haru_smart_link_paste(url: String, selected: String) -> Option<String> {
    haru_model::clipboard::smart_link_paste(&url, &selected)
}

#[uniffi::export]
pub fn haru_sanitize_filename(name: String) -> String {
    haru_model::clipboard::sanitize_filename(&name)
}

#[uniffi::export]
pub fn haru_validate_clipboard_fragment(fragment_json: String) -> bool {
    haru_model::clipboard::ClipboardFragment::parse_and_validate(&fragment_json).is_ok()
}

#[uniffi::export]
pub fn haru_resolve_task_context(context_json: String, catalog_json: String, now: f64) -> String {
    let context: haru_model::composer::TaskCreationContext =
        serde_json::from_str(&context_json).unwrap_or_default();
    let catalog: haru_model::composer::CatalogSnapshot =
        serde_json::from_str(&catalog_json).unwrap_or_default();
    let resolved = haru_model::composer::resolve_context(&context, &catalog, now);
    serde_json::to_string(&resolved).unwrap_or_else(|_| "{}".into())
}

#[uniffi::export]
pub fn haru_revalidate_task_destination(
    draft_json: String,
    project_id: Option<String>,
    catalog_json: String,
) -> String {
    let draft: haru_model::composer::TaskDraftInput =
        serde_json::from_str(&draft_json).unwrap_or_default();
    let catalog: haru_model::composer::CatalogSnapshot =
        serde_json::from_str(&catalog_json).unwrap_or_default();
    let revalidated =
        haru_model::composer::revalidate_destination(&draft, project_id.as_deref(), &catalog);
    serde_json::to_string(&revalidated).unwrap_or_else(|_| "{}".into())
}

#[uniffi::export]
pub fn haru_validate_task_draft(draft_json: String, catalog_json: String) -> String {
    let draft: haru_model::composer::TaskDraftInput =
        serde_json::from_str(&draft_json).unwrap_or_default();
    let catalog: haru_model::composer::CatalogSnapshot =
        serde_json::from_str(&catalog_json).unwrap_or_default();
    let validation = haru_model::composer::validate_draft(&draft, &catalog);
    serde_json::to_string(&validation)
        .unwrap_or_else(|_| r#"{"valid":false,"errors":["Invalid draft"]}"#.into())
}

include!(concat!(env!("OUT_DIR"), "/operations.rs"));

#[derive(uniffi::Record)]
pub struct HaruContext {
    pub domain: String,
    pub path: String,
    pub index: Option<String>,
    pub now: Option<f64>,
    #[uniffi(default = None)]
    pub auto_complete_parent: Option<bool>,
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum HaruFailure {
    #[error("{message}")]
    Invalid { message: String },
    #[error("{message}")]
    TaskDepth { message: String, limit: u32 },
    #[error("{message}")]
    Conflict { message: String },
    #[error("{message}")]
    Denied { message: String },
    #[error("{message}")]
    Storage { message: String },
}
impl From<haru_api::Error> for HaruFailure {
    fn from(error: haru_api::Error) -> Self {
        use haru_api::Error;
        let message = error.to_string();
        match error {
            Error::TaskDepth { limit } => Self::TaskDepth {
                message,
                limit: limit as u32,
            },
            Error::Conflict(_) => Self::Conflict { message },
            Error::Denied(_) => Self::Denied { message },
            Error::Database(_) | Error::Io(_) | Error::Replica(_) => Self::Storage { message },
            _ => Self::Invalid { message },
        }
    }
}

#[uniffi::export]
pub fn haru_warm_search() {
    haru_search::warm();
}

/// The caller supplies host context and key separately. Only the native API
/// can supply a storage path. Pure commands run without an open database.
#[uniffi::export]
pub fn haru_execute(
    operation: HaruOperation,
    context: Option<HaruContext>,
    key: Option<Vec<u8>>,
) -> Result<Vec<u8>, HaruFailure> {
    let key = key.map(zeroize::Zeroizing::new);
    let mut args = operation.arguments()?;
    if let Some(ctx) = context {
        args.insert("domain".into(), ctx.domain.into());
        args.insert("path".into(), ctx.path.into());
        if let Some(index) = ctx.index {
            args.insert("index".into(), index.into());
        }
        if let Some(enabled) = ctx.auto_complete_parent {
            args.insert("autoCompleteParent".into(), enabled.into());
        }
        if let Some(now) = ctx.now {
            args.insert("now".into(), now.into());
        }
    }
    let result = haru_core::request_value(args.into(), key.as_ref().map(|k| k.as_slice()))?;
    serde_json::to_vec(&result)
        .map_err(haru_api::Error::from)
        .map_err(Into::into)
}

#[uniffi::export]
pub fn haru_entity_url(domain: String, id: String) -> Option<String> {
    Some(haru_api::Domain::parse(&domain).ok()?.link(&id))
}

#[uniffi::export]
pub fn haru_entity_id(domain: String, target: String) -> Option<String> {
    let (kind, id) = haru_api::links::entity(&target)?;
    (kind.name() == domain).then(|| id.to_owned())
}

#[uniffi::export]
pub fn haru_export_fragment(fragment_json: String) -> Option<String> {
    let fragment = serde_json::from_str(&fragment_json).ok()?;
    haru_model::rich::export_fragment(fragment)
        .ok()
        .map(|value| value.to_string())
}

#[uniffi::export]
pub fn haru_validate_rich_fragment(fragment_json: String) -> bool {
    serde_json::from_str(&fragment_json).is_ok_and(haru_model::rich::validate_fragment)
}

#[uniffi::export]
pub fn haru_import_rich(body: String, offsets: Vec<u64>) -> String {
    haru_model::rich::input(&body, &offsets).to_string()
}

#[uniffi::export]
pub fn haru_formula_mathml(source: String) -> Option<String> {
    haru_model::notation::render(&source).ok()
}

#[uniffi::export]
pub fn haru_expand_tex(source: String) -> Option<String> {
    haru_model::tex::expand(&source).ok()
}
