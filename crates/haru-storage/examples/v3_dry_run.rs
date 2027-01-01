use haru_model::Domain;
use haru_storage::Store;
use std::{env, process};

fn main() {
    if let Err(error) = run() {
        eprintln!("V3 dry-run failed: {error}");
        process::exit(1);
    }
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = env::args().skip(1);
    let domain = match args.next().as_deref() {
        Some("Tasks") => Domain::Tasks,
        Some("Notes") => Domain::Notes,
        Some("Journal") => Domain::Journal,
        _ => return Err("usage: v3_dry_run <Tasks|Notes|Journal> <copied-sqlite-path>".into()),
    };
    let path = args.next().ok_or("missing copied SQLite path")?;
    if args.next().is_some() {
        return Err("unexpected arguments".into());
    }

    let store = Store::open(&path, domain)?;
    let status = store.library_status()?;
    let summary = store.v3_dry_run_summary()?;
    println!(
        "domain={} schema={} rows={} documents={} typed_rows={} v3={} legacy={} invalid={} recovery_tickets={} recovery_only={} media_rows={} media_bytes={} revision_sum={} attachment_refs={} {}",
        format!("{domain:?}"),
        summary.schema,
        summary.rows,
        summary.documents,
        summary.typed_rows,
        summary.v3,
        summary.legacy,
        summary.invalid,
        summary.recovery_tickets,
        summary.recovery_only,
        summary.media_rows,
        summary.media_bytes,
        summary.revision_sum,
        summary.attachment_references,
        status
    );
    if summary.schema != 16
        || summary.v3 != summary.documents
        || summary.legacy != 0
        || summary.invalid != 0
        || summary.recovery_tickets != 0
        || summary.recovery_only
    {
        return Err("copy did not pass V3 dry-run validation".into());
    }
    Ok(())
}
