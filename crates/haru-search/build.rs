use std::{env, fs, path::PathBuf};
fn main() {
    println!("cargo:rerun-if-env-changed=LINDERA_WORK_DIR");
    let source = PathBuf::from(
        env::var_os("LINDERA_WORK_DIR")
            .expect("Run scripts/search-dictionaries.sh from the workspace"),
    );
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    for lang in ["lindera-ko-dic", "lindera-ipadic"] {
        let dir = source.join(lang);
        println!("cargo:rerun-if-changed={}", dir.display());
        fs::create_dir_all(out.join(lang)).unwrap();
        for name in [
            "dict.trie",
            "dict.valsidx",
            "dict.vals",
            "dict.wordsidx",
            "dict.words",
            "matrix.mtx",
            "metadata.json",
            "char_def.bin",
            "unk.bin",
        ] {
            let data = fs::read(dir.join(name)).unwrap_or_else(|_| {
                panic!("Missing {lang}/{name}. Run scripts/search-dictionaries.sh")
            });
            let compressed = zstd::bulk::compress(&data, 10).unwrap();
            let mut file = (data.len() as u32).to_le_bytes().to_vec();
            file.extend_from_slice(&compressed);
            fs::write(out.join(lang).join(name), file).unwrap();
        }
    }
}
