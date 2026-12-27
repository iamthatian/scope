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

fn raw_key(bytes: &[u8]) -> Result<Zeroizing<String>> {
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
fn keyed(path: &Path, key: &str) -> Result<Connection> {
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
fn migrate(path: &Path, key: &str, domain: Domain) -> Result<()> {
    let db = Connection::open(path)?;
    db.busy_timeout(std::time::Duration::from_secs(2))?;
    let tag: i64 = db.query_row("PRAGMA application_id", [], |r| r.get(0))?;
    let version: i64 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    let expected = match domain {
        Domain::Tasks => 101,
        Domain::Notes => 102,
        Domain::Journal => 103,
    };
    if tag != expected || !(1..=8).contains(&version) {
        return Err("Cannot encrypt an incompatible library".into());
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
    let tmp = path.with_extension(format!("{}.encrypted", uuid::Uuid::new_v4()));
    let file = OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(0o600)
        .open(&tmp)?;
    let result = (|| -> Result<()> {
        db.execute(
            "ATTACH DATABASE ?1 AS secured KEY ?2",
            params![tmp.to_str().ok_or("Invalid path")?, key],
        )?;
        db.query_row("SELECT sqlcipher_export('secured')", [], |_| Ok(()))?;
        db.execute_batch(&format!("PRAGMA secured.application_id={tag}; PRAGMA secured.user_version={version}; DETACH DATABASE secured;"))?;
        let check = keyed(&tmp, key)?;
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
        fs::rename(&tmp, path)?;
        File::open(path.parent().ok_or("Missing parent")?)?.sync_all()?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(tmp);
    }
    result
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
                migrate(file, &key, domain)?;
                keyed(file, &key)?
            }
        };
        let mut store = Self::from_connection(db, domain)?;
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
        let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        fs::create_dir(&dir)?;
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
            for f in fs::read_dir(&dir)? {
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
        fs::remove_dir_all(dir)?;
        Ok(())
    }
}
