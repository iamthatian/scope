//! Offline import from a previous local directory. The original remains usable
//! until the caller switches paths. Never overwrite an existing destination.
use haru_model::{Domain, Result};
use rusqlite::{Connection, OpenFlags};
use std::{fs, path::Path};

pub fn snapshot(domain: Domain, source: &Path, dest: &Path) -> Result<()> {
    let expected = match domain {
        Domain::Tasks => 101,
        Domain::Notes => 102,
        Domain::Journal => 103,
    };
    let read = |path: &Path| -> Result<Connection> {
        let db = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        let owner: i64 = db.query_row("PRAGMA application_id", [], |row| row.get(0))?;
        let check: String = db.query_row("PRAGMA quick_check", [], |row| row.get(0))?;
        if owner != expected || check != "ok" {
            return Err("Invalid migration source or domain".into());
        }
        Ok(db)
    };
    let db = read(source)?;
    let temp = dest.with_extension(format!("staging-{}", std::process::id()));
    let file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp)?;
    let result = (|| -> Result<()> {
        // SQLite includes committed WAL frames in the snapshot.
        db.backup("main", &temp, None)?;
        // Publish a standalone file. The destination re-enables WAL on open.
        Connection::open(&temp)?.execute_batch("PRAGMA journal_mode=DELETE;")?;
        drop(read(&temp)?);
        file.sync_all()?;
        fs::hard_link(&temp, dest)?;
        Ok(())
    })();
    fs::remove_file(&temp)?;
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn preserves_wal_and_refuses_overwrite() {
        let dir = std::env::temp_dir().join(format!("haru-migration-{}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        let src = dir.join("old.sqlite");
        let dest = dir.join("new.sqlite");
        let db = Connection::open(&src).unwrap();
        db.execute_batch("PRAGMA journal_mode=WAL; PRAGMA application_id=101; CREATE TABLE items(id INTEGER); INSERT INTO items VALUES(1); BEGIN; INSERT INTO items VALUES(2);").unwrap();
        assert!(snapshot(Domain::Journal, &src, &dest).is_err());
        assert!(!dest.exists());
        snapshot(Domain::Tasks, &src, &dest).unwrap();
        db.execute_batch("COMMIT").unwrap();
        assert!(snapshot(Domain::Tasks, &src, &dest).is_err());
        let count = |path: &Path| {
            Connection::open(path)
                .unwrap()
                .query_row("SELECT count(*) FROM items", [], |r| r.get::<_, i64>(0))
                .unwrap()
        };
        assert_eq!(count(&dest), 1);
        assert_eq!(count(&src), 2);
        drop(db);
        fs::remove_dir_all(dir).unwrap();
    }
}
