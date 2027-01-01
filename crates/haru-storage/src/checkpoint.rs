//! Verified physical pre-upgrade checkpoints for both plaintext and SQLCipher databases.
//! Captures the complete database state (rows, Loro snapshots, history, outbound/inbox
//! packets, recovery tickets, transport state, and exact schema) before a schema upgrade.
use haru_model::Result;
use rusqlite::{params, Connection};
use std::{
    fs::{self, File, OpenOptions},
    os::unix::fs::OpenOptionsExt,
    path::{Path, PathBuf},
};

/// Returns the deterministic path for a pre-upgrade checkpoint between two schema versions.
pub fn checkpoint_path(db_path: &Path, from_version: i64, to_version: i64) -> PathBuf {
    let mut name = db_path.as_os_str().to_owned();
    name.push(format!(
        ".pre-upgrade-v{from_version}-to-v{to_version}.checkpoint"
    ));
    PathBuf::from(name)
}

/// Creates and verifies a consistent pre-upgrade checkpoint of `db` before mutating it.
/// Preserves any existing checkpoint for the same transition so retries never overwrite
/// the original pre-upgrade state.
pub(crate) fn create_pre_upgrade_checkpoint(
    db: &Connection,
    db_path: &Path,
    key: Option<&str>,
    from_version: i64,
    to_version: i64,
) -> Result<PathBuf> {
    let dest = checkpoint_path(db_path, from_version, to_version);
    if dest.exists() {
        return Ok(dest);
    }

    let mut staging = db_path.as_os_str().to_owned();
    staging.push(format!(".checkpoint-{}.tmp", std::process::id()));
    let tmp = PathBuf::from(staging);
    match fs::remove_file(&tmp) {
        Ok(()) => (),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
        Err(e) => return Err(e.into()),
    }

    let file = OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(0o600)
        .open(&tmp)?;

    let result = (|| -> Result<()> {
        if let Some(raw_key) = key {
            let tag: i64 = db.query_row("PRAGMA application_id", [], |r| r.get(0))?;
            let version: i64 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
            db.execute(
                "ATTACH DATABASE ?1 AS pre_upgrade_ckpt KEY ?2",
                params![tmp.to_str().ok_or("Invalid checkpoint path")?, raw_key],
            )?;
            let export_res = (|| -> Result<()> {
                db.query_row(
                    "SELECT sqlcipher_export('pre_upgrade_ckpt')",
                    [],
                    |_| Ok(()),
                )?;
                db.execute_batch(&format!(
                    "PRAGMA pre_upgrade_ckpt.application_id={tag}; PRAGMA pre_upgrade_ckpt.user_version={version};"
                ))?;
                Ok(())
            })();
            let _ = db.execute_batch("DETACH DATABASE pre_upgrade_ckpt;");
            export_res?;

            let check = crate::cipher::keyed(&tmp, raw_key)?;
            let integrity: String = check.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
            if integrity != "ok" {
                return Err("Encrypted pre-upgrade checkpoint failed verification".into());
            }
        } else {
            // SQLite backup API includes committed WAL frames consistently.
            db.backup("main", &tmp, None)?;
            let check = Connection::open(&tmp)?;
            check.execute_batch("PRAGMA journal_mode=DELETE;")?;
            let integrity: String = check.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
            if integrity != "ok" {
                return Err("Pre-upgrade checkpoint failed verification".into());
            }
        }
        file.sync_all()?;
        fs::rename(&tmp, &dest)?;
        if let Some(parent) = dest.parent() {
            if let Ok(dir) = File::open(parent) {
                let _ = dir.sync_all();
            }
        }
        Ok(())
    })();

    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result?;
    Ok(dest)
}
