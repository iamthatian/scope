//! A read-only, pinned archive for the native document picker. No extraction
//! directory, path joins or access to files outside the selected archive.
use crate::HaruFailure;
use std::{
    collections::{BTreeMap, HashSet},
    fs::{File, OpenOptions},
    io::Read,
    sync::{Arc, Mutex},
};
use zip::ZipArchive;

const MIB: u64 = 1024 * 1024;
fn invalid(_: impl std::fmt::Display) -> HaruFailure {
    HaruFailure::Invalid {
        message: "Unreadable, unsafe or unsupported ZIP archive.".into(),
    }
}
fn limit() -> HaruFailure {
    HaruFailure::Invalid {
        message: "ZIP exceeds import limits. Select a smaller export.".into(),
    }
}

#[derive(uniffi::Object)]
pub struct ImportArchive {
    files: BTreeMap<String, (String, usize)>,
    archive: Mutex<ZipArchive<File>>,
}

#[uniffi::export]
impl ImportArchive {
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Arc<Self>, HaruFailure> {
        let mut options = OpenOptions::new();
        options.read(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
        }
        let file = options.open(path).map_err(invalid)?;
        let meta = file.metadata().map_err(invalid)?;
        if !meta.is_file() || meta.len() > 512 * MIB {
            return Err(limit());
        }
        let mut archive = ZipArchive::new(file).map_err(invalid)?;
        if archive.len() > haru_text::MAX_IMPORT_FILES + haru_text::MAX_IMPORT_ITEMS {
            return Err(limit());
        }
        if archive.has_duplicate_names() || archive.has_overlapping_entries().map_err(invalid)? {
            return Err(invalid("overlap"));
        }
        let mut files = BTreeMap::new();
        let mut seen = HashSet::new();
        let mut total = 0u64;
        for i in 0..archive.len() {
            let entry = archive.by_index_data(i).map_err(invalid)?;
            let name = entry.name().map_err(invalid)?;
            let path = name.strip_suffix('/').unwrap_or(&name);
            let mode = entry.unix_mode().unwrap_or_default() & 0o170000;
            if entry.is_symlink()
                || entry.encrypted()
                || !matches!(mode, 0 | 0o100000 | 0o040000)
                || path.len() > 4096
                || path.contains(['\\', ':'])
                || path.chars().any(char::is_control)
                || path.split('/').any(|s| matches!(s, "" | "." | ".."))
                || !seen.insert(haru_text::filename(path))
            {
                return Err(invalid("entry"));
            }
            total = total.checked_add(entry.size()).ok_or_else(limit)?;
            if total > 512 * MIB {
                return Err(limit());
            }
            if entry.is_dir()
                || path
                    .split('/')
                    .any(|s| s.starts_with('.') || s == "__MACOSX")
            {
                continue;
            }
            files.insert(haru_text::filename(path), (path.to_owned(), i));
        }
        Ok(Arc::new(Self {
            files,
            archive: Mutex::new(archive),
        }))
    }
    pub fn names(&self) -> Vec<String> {
        self.files.values().map(|(path, _)| path.clone()).collect()
    }
    pub fn read(&self, name: String, budget: u64) -> Result<Vec<u8>, HaruFailure> {
        // Foundation may round-trip a virtual file URL in decomposed Unicode.
        // Inventory construction rejects collisions under this same normalization.
        let (_, index) =
            self.files
                .get(&haru_text::filename(&name))
                .ok_or_else(|| HaruFailure::Invalid {
                    message: "Selected file is missing from the ZIP archive.".into(),
                })?;
        let mut archive = self.archive.lock().map_err(invalid)?;
        let file = archive.by_index(*index).map_err(invalid)?;
        let size = file.size();
        if size > budget.min(haru_text::MAX_FILE_BYTES as u64) {
            return Err(limit());
        }
        let mut data = Vec::new();
        file.take(size + 1)
            .read_to_end(&mut data)
            .map_err(invalid)?;
        if data.len() as u64 != size {
            return Err(invalid("length"));
        }
        Ok(data)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    fn archive(names: &[&str]) -> Result<Arc<ImportArchive>, HaruFailure> {
        let file = tempfile::NamedTempFile::new().unwrap();
        let mut zip = zip::ZipWriter::new(file.reopen().unwrap());
        for name in names {
            zip.start_file(*name, zip::write::SimpleFileOptions::default())
                .unwrap();
            zip.write_all(b"hello").unwrap();
        }
        zip.finish().unwrap();
        ImportArchive::open(file.path().to_str().unwrap().into())
    }
    #[test]
    fn selected_entries_only() {
        let archive = archive(&["Vault/하루.md", "Vault/image.jpg", "__MACOSX/info"]).unwrap();
        assert_eq!(archive.names().len(), 2);
        assert_eq!(archive.read("Vault/하루.md".into(), 5).unwrap(), b"hello");
        assert!(archive.read("Vault/image.jpg".into(), 4).is_err());
        assert!(archive.read("../image.jpg".into(), 5).is_err());
    }
    #[test]
    fn normalized_lookup() {
        let archive = archive(&["Trip photos/하루.png", "Café.md"]).unwrap();
        assert_eq!(
            archive.read("Trip photos/하루.png".into(), 5).unwrap(),
            b"hello"
        );
        assert_eq!(archive.read("Cafe\u{301}.md".into(), 5).unwrap(), b"hello");
    }
    #[test]
    fn collisions_are_rejected() {
        assert!(archive(&["one.md", "ONE.md"]).is_err());
        assert!(archive(&["é.md", "e\u{301}.md"]).is_err());
    }
}
