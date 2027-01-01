//! Migrate in the same directory under an exclusive SQLite lock. Never use
//! sqlite3_backup across cipher settings. SQLCipher has its own export API.
use crate::Store;
use haru_model::{Domain, Result};
use rusqlite::{params, Connection};
use std::{
    fs::{self, File, OpenOptions},
    os::unix::fs::OpenOptionsExt,
    path::Path,
};
use zeroize::Zeroizing;

pub(crate) fn raw_key(bytes: &[u8]) -> Result<Zeroizing<String>> {
    if bytes.len() != 32 {
        return Err("A library key must contain 32 bytes".into());
    }
    let mut text = Zeroizing::new(String::with_capacity(67));
    text.push_str("x'");
    for b in bytes {
        use std::fmt::Write;
        write!(text, "{b:02x}")?;
    }
    text.push('\'');
    Ok(text)
}
pub(crate) fn keyed(path: &Path, key: &str) -> Result<Connection> {
    let db = Connection::open(path)?;
    // SAFETY: sqlite3_key copies the supplied buffer during this call. The
    // connection is newly created and has no other users or statements.
    let status =
        unsafe { rusqlite::ffi::sqlite3_key(db.handle(), key.as_ptr().cast(), key.len() as i32) };
    if status != rusqlite::ffi::SQLITE_OK {
        return Err("Failed to install library key".into());
    }
    db.query_row("PRAGMA cipher_version", [], |r| r.get::<_, String>(0))?;
    db.query_row("SELECT count(*) FROM sqlite_master", [], |_| Ok(()))
        .map_err(|_| "Unable to unlock library. Check the recovery key.")?;
    db.execute_batch("PRAGMA temp_store=MEMORY;")?;
    Ok(db)
}

pub(crate) fn keyed_readonly(path: &Path, key: &str) -> Result<Connection> {
    let db = Connection::open_with_flags(
        path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    // SAFETY: sqlite3_key copies the supplied buffer during this call.
    let status =
        unsafe { rusqlite::ffi::sqlite3_key(db.handle(), key.as_ptr().cast(), key.len() as i32) };
    if status != rusqlite::ffi::SQLITE_OK {
        return Err("Failed to install library key".into());
    }
    db.query_row("PRAGMA cipher_version", [], |r| r.get::<_, String>(0))?;
    db.query_row("SELECT count(*) FROM sqlite_master", [], |_| Ok(()))
        .map_err(|_| "Unable to unlock library. Check the recovery key.")?;
    Ok(db)
}

pub(crate) fn copy_encrypted_snapshot(source: &Path, target: &Path, key: &[u8]) -> Result<()> {
    if target.exists() {
        return Err("Refusing to overwrite a dry-run snapshot".into());
    }
    let raw = raw_key(key)?;
    // SQLCipher requires a writable primary connection when exporting into an
    // attached encrypted destination. This path issues no write to the source.
    let source_db = keyed(source, &raw)?;
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(target)?;
    let result = (|| -> Result<()> {
        // The read transaction pins one consistent SQLite snapshot, including
        // committed WAL frames, while sqlcipher_export writes the same-key copy.
        source_db.execute_batch("BEGIN DEFERRED;")?;
        source_db.query_row("SELECT count(*) FROM sqlite_master", [], |r| {
            r.get::<_, i64>(0)
        })?;
        let app_id: i64 = source_db.query_row("PRAGMA application_id", [], |r| r.get(0))?;
        let version: i64 = source_db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        source_db.execute(
            "ATTACH DATABASE ?1 AS v3_dry_run KEY ?2",
            params![target.to_str().ok_or("Invalid snapshot path")?, &*raw],
        )?;
        source_db.query_row("SELECT sqlcipher_export('v3_dry_run')", [], |_| Ok(()))?;
        source_db.execute_batch(&format!(
            "PRAGMA v3_dry_run.application_id={app_id}; PRAGMA v3_dry_run.user_version={version};"
        ))?;
        source_db.execute_batch("COMMIT; DETACH DATABASE v3_dry_run;")?;
        let check = keyed_readonly(target, &raw)?;
        let integrity: String = check.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
        let copied_app_id: i64 = check.query_row("PRAGMA application_id", [], |r| r.get(0))?;
        let copied_version: i64 = check.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        if integrity != "ok" || copied_app_id != app_id || copied_version != version {
            return Err("SQLCipher snapshot verification failed".into());
        }
        file.sync_all()?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(target);
        for suffix in ["-journal", "-wal", "-shm"] {
            let mut sidecar = target.as_os_str().to_owned();
            sidecar.push(suffix);
            let _ = fs::remove_file(Path::new(&sidecar));
        }
    }
    result
}
fn migrate(path: &Path, key: &str, domain: Option<Domain>) -> Result<()> {
    let db = Connection::open(path)?;
    db.busy_timeout(std::time::Duration::from_secs(2))?;
    let tag: i64 = db.query_row("PRAGMA application_id", [], |r| r.get(0))?;
    let version: i64 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    if let Some(domain) = domain {
        let expected = match domain {
            Domain::Tasks => 101,
            Domain::Notes => 102,
            Domain::Journal => 103,
        };
        if tag != expected || !(1..=crate::database::SCHEMA_VERSION).contains(&version) {
            return Err("Cannot encrypt an incompatible library".into());
        }
    } else if tag != 0 || version != 0 || !db.table_exists(None, "backlinks")? {
        return Err("Unexpected integration cache".into());
    }
    // Switching away from WAL checkpoints committed frames and fails if another
    // app has the library open. Keep exclusive ownership through replacement.
    db.execute_batch(
        "PRAGMA locking_mode=EXCLUSIVE; PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE; COMMIT;",
    )?;
    let mode: String = db.query_row("PRAGMA journal_mode", [], |r| r.get(0))?;
    if mode != "delete" {
        return Err("Close all Haru apps and reopen to encrypt".into());
    }
    // Only the lock holder uses this staging path. The original still owns
    // all committed data until rename. Discard only our reserved scratch file.
    let mut staging = path.as_os_str().to_owned();
    staging.push(".haru-migration.tmp");
    let tmp = Path::new(&staging);
    match fs::remove_file(tmp) {
        Ok(()) => (),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
        Err(e) => return Err(e.into()),
    }
    let file = OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(0o600)
        .open(tmp)?;
    let result = (|| -> Result<()> {
        db.execute(
            "ATTACH DATABASE ?1 AS secured KEY ?2",
            params![tmp.to_str().ok_or("Invalid path")?, key],
        )?;
        db.query_row("SELECT sqlcipher_export('secured')", [], |_| Ok(()))?;
        db.execute_batch(&format!("PRAGMA secured.application_id={tag}; PRAGMA secured.user_version={version}; DETACH DATABASE secured;"))?;
        let check = keyed(tmp, key)?;
        let integrity: String = check.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
        if integrity != "ok" {
            return Err("Encrypted copy failed verification".into());
        }
        let mut q = db.prepare(
            "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
        )?;
        for name in q.query_map([], |r| r.get::<_, String>(0))? {
            let sql = format!("SELECT count(*) FROM \"{}\"", name?.replace('"', "\"\""));
            let count = |c: &Connection| c.query_row(&sql, [], |r| r.get::<_, i64>(0));
            if count(&db)? != count(&check)? {
                return Err("Encrypted table count mismatch".into());
            }
        }
        drop(check);
        file.sync_all()?;
        #[cfg(test)]
        if std::env::var_os("HARU_TEST_EXIT_BEFORE_RENAME").as_deref() == Some(path.as_os_str()) {
            std::process::exit(76);
        }
        fs::rename(tmp, path)?;
        File::open(path.parent().ok_or("Missing parent")?)?.sync_all()?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(tmp);
    }
    result
}
pub(crate) fn protected_cache(path: &str, secret: &[u8]) -> Result<Connection> {
    let file = Path::new(path);
    let key = raw_key(secret)?;
    let lock = OpenOptions::new()
        .create(true)
        .truncate(false)
        .read(true)
        .write(true)
        .mode(0o600)
        .open(file.with_extension("encryption.lock"))?;
    lock.lock()?;
    match keyed(file, &key) {
        Ok(db) => Ok(db),
        Err(_) => {
            migrate(file, &key, None)?;
            keyed(file, &key)
        }
    }
}

impl Store {
    pub fn open_encrypted(path: &str, domain: Domain, bytes: &[u8]) -> Result<Self> {
        let key = raw_key(bytes)?;
        let file = Path::new(path);
        let guard = OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .mode(0o600)
            .open(file.with_extension("encryption.lock"))?;
        guard.lock()?;
        // Opening and closing an ordinary descriptor for a SQLite file can
        // release other threads' POSIX locks. Probe through SQLite itself.
        let db = match keyed(file, &key) {
            Ok(db) => db,
            Err(error) => {
                let plain =
                    Connection::open_with_flags(file, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
                if plain
                    .query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))
                    .is_err()
                {
                    return Err(error);
                }
                drop(plain);
                migrate(file, &key, Some(domain))?;
                keyed(file, &key)?
            }
        };
        let mut store =
            Self::from_connection_with_checkpoint(db, domain, Some((file, Some(&key))))?;
        store.key_id = Some(haru_replica::key(bytes));
        Ok(store)
    }
    pub fn accepts_key(&self, bytes: Option<&[u8]>) -> bool {
        self.key_id == bytes.map(haru_replica::key)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn migration_round_trip() -> Result<()> {
        let scratch = tempfile::tempdir().unwrap();
        let dir = scratch.path();
        for d in [Domain::Notes, Domain::Journal, Domain::Tasks] {
            let path = dir.join(format!("{}.sqlite", d.name()));
            let p = path.to_str().unwrap();
            let key = [23; 32];
            let asset = crate::media::file_key(d, b"secret_asset")?;
            let mut db = Store::open(p, d)?;
            let v = json!({"now":10,"data":json!([{"id":"test","title":"title","body":format!("private_body\n[file](haru-file:{asset})")}]).to_string()});
            let mut row = db.capture(&v)?.remove(0);
            row["revision"] = json!(2);
            row["modified"] = json!(11);
            db.save_with_files(
                &row,
                &json!({asset.clone():haru_replica::encode(b"secret_asset")}),
            )?;
            db.recognize(&asset, "private_ocr")?;
            let before = db.library_status()?;
            assert!(Store::open_encrypted(p, d, &key).is_err());
            drop(db);
            let encrypted = Store::open_encrypted(p, d, &key)?;
            assert!(before.ends_with(" encrypted=0"));
            assert_eq!(
                before.replace(" encrypted=0", " encrypted=1"),
                encrypted.library_status()?
            );
            assert_eq!(encrypted.search("private_ocr")?, vec!["test"]);
            assert_eq!(encrypted.search("privtae~")?, vec!["test"]);
            assert_eq!(
                encrypted.file(&asset)?,
                haru_replica::encode(b"secret_asset")
            );
            assert_eq!(
                encrypted.recognized(&asset)?.as_deref(),
                Some("private_ocr")
            );
            assert_eq!(encrypted.rows()?[0]["body"], row["body"]);
            assert!(encrypted.accepts_key(Some(&key)) && !encrypted.accepts_key(None));
            drop(encrypted);
            assert!(Store::open(p, d).is_err());
            assert!(Store::open_encrypted(p, d, &[42; 32]).is_err());
            assert_eq!(Store::open_encrypted(p, d, &key)?.rows()?.len(), 1);
            for f in fs::read_dir(dir)? {
                let bytes = fs::read(f?.path())?;
                for text in [
                    "private_body",
                    "secret_asset",
                    "private_ocr",
                    "SQLite format 3",
                ] {
                    assert!(!bytes.windows(text.len()).any(|w| w == text.as_bytes()));
                }
            }
        }
        Ok(())
    }
}

// Fault injection uses only disposable stores in a child test process.
#[cfg(test)]
mod recovery_tests {
    use super::*;
    use serde_json::json;
    const CHILD: &str = "HARU_RECOVERY_CHILD_PATH";
    const KEY: [u8; 32] = [91; 32];

    #[test]
    fn crash_worker() -> Result<()> {
        let Ok(path) = std::env::var(CHILD) else {
            return Ok(());
        };
        let domain = Domain::parse(&std::env::var("HARU_RECOVERY_DOMAIN")?)?;
        let mut db = Store::open_encrypted(&path, domain, &KEY)?;
        db.sync(&json!({"action":"syncBind","account":"original"}))?;
        db.sync(&json!({"action":"syncState","account":"original","state":"saved"}))?;
        db.capture(&json!({"now":10,"data":json!([{"id":"one","date":10,"body":"committed 한글","title":"test"}]).to_string()}))?;
        // Force dirty pages into WAL and exit without destructors or a commit.
        db.db.execute_batch(
            "PRAGMA cache_size=2; BEGIN IMMEDIATE; DELETE FROM outbound;
            UPDATE transport SET state='lost'; DELETE FROM documents;
            CREATE TABLE crash_probe(data BLOB); INSERT INTO crash_probe VALUES(zeroblob(200000));",
        )?;
        std::process::exit(75);
    }

    #[test]
    fn interrupted_migration_retries_from_original() -> Result<()> {
        let scratch = tempfile::tempdir().unwrap();
        let dir = scratch.path();
        for domain in [Domain::Notes, Domain::Tasks, Domain::Journal] {
            let file = dir.join(domain.name());
            let path = file.to_str().unwrap();
            let mut db = Store::open(path, domain)?;
            db.capture(&json!({"now":10,"data":json!([{"id":"source","date":10,"body":"before","title":"test"}]).to_string()}))?;
            let before = db.get("source")?;
            drop(db);
            let status = std::process::Command::new(std::env::current_exe()?)
                .args(["--exact", "cipher::recovery_tests::crash_worker"])
                .env(CHILD, path)
                .env("HARU_RECOVERY_DOMAIN", domain.name())
                .env("HARU_TEST_EXIT_BEFORE_RENAME", path)
                .status()?;
            assert_eq!(status.code(), Some(76));
            let tmp = format!("{path}.haru-migration.tmp");
            assert!(Path::new(&tmp).exists());
            assert_eq!(Store::open(path, domain)?.get("source")?, before);
            let encrypted = Store::open_encrypted(path, domain, &KEY)?;
            assert!(!Path::new(&tmp).exists());
            assert_eq!(encrypted.get("source")?, before);
            assert!(Store::open(path, domain).is_err());
        }
        Ok(())
    }

    #[test]
    fn interrupted_wal_account_fence_and_disk_full() -> Result<()> {
        let scratch = tempfile::tempdir().unwrap();
        let dir = scratch.path();
        for domain in [Domain::Notes, Domain::Tasks, Domain::Journal] {
            let file = dir.join(domain.name());
            let path = file.to_str().unwrap();
            let status = std::process::Command::new(std::env::current_exe()?)
                .args(["--exact", "cipher::recovery_tests::crash_worker"])
                .env(CHILD, path)
                .env("HARU_RECOVERY_DOMAIN", domain.name())
                .status()?;
            assert_eq!(status.code(), Some(75));
            assert!(Store::open_encrypted(path, domain, &[92; 32]).is_err());
            let mut db = Store::open_encrypted(path, domain, &KEY)?;
            let pending = json!({"action":"syncPending","account":"original"});
            let queued = db.sync(&pending)?;
            assert!(!queued["records"].as_array().unwrap().is_empty());
            let before = db.get("one")?;
            assert_eq!(before["body"], "committed 한글");
            let generation = db.version()?;
            for action in [
                "syncBind",
                "syncPending",
                "syncState",
                "syncImport",
                "syncAck",
            ] {
                let err=db.sync(&json!({"action":action,"account":"other","state":"invalid","names":[queued["records"][0]["name"]]})).unwrap_err();
                assert!(err.to_string().contains("another account"));
            }
            let pages: i64 = db.db.query_row("PRAGMA page_count", [], |r| r.get(0))?;
            db.db
                .execute_batch(&format!("PRAGMA max_page_count={pages}"))?;
            let mut edit = before.clone();
            edit["revision"] = json!(2);
            haru_model::rich::replace_plain_text(&mut edit, &"overflow ".repeat(1100))?;
            let err = db.save(&edit).unwrap_err();
            assert!(err.to_string().contains("full"), "{err}");
            drop(db);
            let mut db = Store::open_encrypted(path, domain, &KEY)?;
            assert_eq!(db.get("one")?, before);
            assert_eq!(db.version()?, generation);
            assert_eq!(db.sync(&pending)?, queued);
            assert_eq!(
                db.sync(&json!({"action":"syncBind","account":"original"}))?["state"],
                "saved"
            );
            assert!(db
                .library_status()?
                .starts_with("integrity=ok rows=1 documents=1"));
            db.save(&edit)?;
        }
        Ok(())
    }
}
