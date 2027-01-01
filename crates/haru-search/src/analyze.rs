use super::{fold, loose};
use lindera_segmenter::{mode::Mode, segmenter::Segmenter};
use rust_stemmers::{Algorithm, Stemmer};
use std::{borrow::Cow, sync::LazyLock};

// Keep the bundled assets compressed. Stream the large Korean tables into
// anonymous files so the OS can evict clean pages without pinning the entire
// dictionary in the heap. No query, document or user data goes into these files.
fn map_table(compressed: &[u8], size: usize) -> std::io::Result<memmap2::Mmap> {
    let mut file = tempfile::tempfile()?;
    zstd::stream::copy_decode(compressed, &mut file)?;
    if file.metadata()?.len() != size as u64 {
        return Err(std::io::ErrorKind::InvalidData.into());
    }
    // SAFETY: the anonymous file is private to this call. The only writable
    // handle is dropped on return and the read-only mapping keeps it alive.
    unsafe { memmap2::Mmap::map(&file) }
}

fn unpack(language: &str, data: &[u8]) -> lindera_dictionary::util::Data {
    let size = u32::from_le_bytes(data[..4].try_into().unwrap()) as usize;
    let compressed = &data[4..];
    if language == "lindera-ko-dic" && size >= 1024 * 1024 {
        if let Ok(table) = map_table(compressed, size) {
            return table.into();
        }
    }
    // A full disk or an unavailable temporary directory must not disable search.
    zstd::bulk::decompress(compressed, size)
        .expect("invalid bundled dictionary")
        .into()
}
macro_rules! dictionary {
    ($name:literal) => {{
        use lindera_dictionary::dictionary::{
            character_definition::CharacterDefinition,
            connection_cost_matrix::ConnectionCostMatrix, metadata::Metadata,
            prefix_dictionary::PrefixDictionary, unknown_dictionary::UnknownDictionary, Dictionary,
        };
        macro_rules! data {
            ($file:literal) => {
                unpack(
                    $name,
                    include_bytes!(concat!(env!("OUT_DIR"), "/", $name, "/", $file)),
                )
            };
        }
        let metadata = Metadata::load(&data!("metadata.json")).expect("dictionary metadata");
        metadata
            .validate_format_version()
            .expect("dictionary format");
        let dictionary = Dictionary {
            prefix_dictionary: PrefixDictionary::load(
                data!("dict.trie"),
                data!("dict.valsidx"),
                data!("dict.vals"),
                data!("dict.wordsidx"),
                data!("dict.words"),
            )
            .expect("dictionary terms")
            .into(),
            connection_cost_matrix: ConnectionCostMatrix::load(data!("matrix.mtx"))
                .expect("dictionary costs")
                .into(),
            character_definition: CharacterDefinition::load(&data!("char_def.bin"))
                .expect("character classes")
                .into(),
            unknown_dictionary: UnknownDictionary::load(&data!("unk.bin"))
                .expect("unknown words")
                .into(),
            metadata: metadata.into(),
        };
        Segmenter::new(Mode::Normal, dictionary, None)
    }};
}
static KO: LazyLock<Segmenter> = LazyLock::new(|| dictionary!("lindera-ko-dic"));
static JA: LazyLock<Segmenter> = LazyLock::new(|| dictionary!("lindera-ipadic"));
static ZH: LazyLock<jieba_rs::Jieba> = LazyLock::new(jieba_rs::Jieba::new);

#[cfg(target_vendor = "apple")]
pub fn simplified(text: &str) -> String {
    use core_foundation::{base::TCFType, string::*};
    let source = CFString::new(text);
    let transform = CFString::from_static_string("Traditional-Simplified");
    // Own the mutable copy for this call. A null range transforms the entire string.
    unsafe {
        let copy = CFStringCreateMutableCopy(std::ptr::null(), 0, source.as_concrete_TypeRef());
        if copy.is_null() {
            return text.to_owned();
        }
        let ok = CFStringTransform(
            copy,
            std::ptr::null_mut(),
            transform.as_concrete_TypeRef(),
            0,
        );
        let output = CFString::wrap_under_create_rule(copy);
        if ok == 0 {
            text.to_owned()
        } else {
            output.to_string()
        }
    }
}
#[cfg(not(target_vendor = "apple"))]
pub fn simplified(text: &str) -> String {
    text.to_owned()
}

pub use haru_text::han;
use haru_text::{hangul, kana};
fn ko_content(pos: &str) -> bool {
    pos.starts_with('N')
        || pos.starts_with('V')
        || matches!(pos, "XR" | "MAG" | "MAJ" | "SL" | "SH")
}
fn valid(s: &str) -> bool {
    !s.is_empty() && s.chars().all(char::is_alphanumeric)
}
fn morphology(s: &str, ko: bool, mut emit: impl FnMut(String, usize, usize)) {
    let segmenter = if ko { &KO } else { &JA };
    let Ok(tokens) = segmenter.segment(Cow::Borrowed(s)) else {
        return;
    };
    for mut token in tokens {
        let (a, b) = (token.byte_start, token.byte_end);
        let surface = &s[a..b];
        let fields = token.details();
        let Some(&pos) = fields.first() else { continue };
        if ko {
            let mut analyzed = false;
            if let Some(expr) = fields.get(7) {
                for component in expr.split('+') {
                    let mut parts = component.split('/');
                    if let (Some(base), Some(tag)) = (parts.next(), parts.next()) {
                        if ko_content(tag) && valid(base) {
                            emit(format!("k{base}"), a, b);
                            analyzed = true;
                        }
                    }
                }
            }
            if (!analyzed || fields.get(4) == Some(&"Compound"))
                && ko_content(pos)
                && valid(surface)
            {
                emit(format!("k{surface}"), a, b)
            }
        } else if matches!(pos, "動詞" | "形容詞" | "名詞" | "副詞") {
            let base = fields
                .get(6)
                .copied()
                .filter(|x| valid(x))
                .unwrap_or(surface);
            if valid(base) {
                emit(format!("j{}", fold(base)), a, b)
            }
        }
    }
}

// Keep script runs separate so that a Korean word never gets routed to IPADIC
// merely because it shares a paragraph with a Japanese word.
pub fn aliases(input: &str, mut emit: impl FnMut(String, usize, usize)) {
    for (start, word) in unicode_segmentation::UnicodeSegmentation::unicode_word_indices(input) {
        if word.chars().any(|c| han(c) || kana(c) || hangul(c)) {
            continue;
        }
        stems(word, |term| emit(term, start, start + word.len()));
    }
    let mut offset = 0;
    while offset < input.len() {
        let rest = &input[offset..];
        let c = rest.chars().next().unwrap();
        let ko = hangul(c);
        if !ko && !han(c) && !kana(c) {
            offset += c.len_utf8();
            continue;
        }
        let end = rest
            .char_indices()
            .take_while(|(i, c)| *i < 3072 && if ko { hangul(*c) } else { han(*c) || kana(*c) })
            .last()
            .map(|(i, c)| i + c.len_utf8())
            .unwrap();
        let run = &rest[..end];
        if ko || run.chars().any(kana) {
            morphology(run, ko, |term, a, b| emit(term, offset + a, offset + b));
        } else {
            let converted = simplified(run);
            let mut original: Vec<_> = run.char_indices().map(|(i, _)| i).collect();
            original.push(end);
            let aligned = original.len() == converted.chars().count() + 1;
            for tok in ZH.cut(&converted, false) {
                if valid(tok.word) {
                    let (a, b) = if aligned {
                        (original[tok.start], original[tok.end])
                    } else {
                        (0, end)
                    };
                    emit(format!("z{}", tok.word), offset + a, offset + b)
                }
            }
        }
        offset += end;
    }
}

fn stems(word: &str, mut emit: impl FnMut(String)) {
    use Algorithm::*;
    static STEMS: LazyLock<Vec<Stemmer>> = LazyLock::new(|| {
        [
            English, French, German, Spanish, Italian, Portuguese, Russian, Greek, Arabic, Turkish,
        ]
        .into_iter()
        .map(Stemmer::create)
        .collect()
    });
    let first = word.chars().next().unwrap();
    let languages: &[usize] = match first {
        'А'..='я' | 'Ё' | 'ё' => &[6],
        'Α'..='Ͽ' => &[7],
        '؀'..='ۿ' => &[8],
        'A'..='Z' | 'a'..='z' | 'À'..='ɏ' => &[0, 1, 2, 3, 4, 5, 9],
        _ => return,
    };
    if word.chars().count() < 3 || !valid(word) {
        return;
    }
    let lower = word.to_lowercase();
    for &lang in languages {
        let stem = loose(&STEMS[lang].stem(&lower));
        if stem.chars().count() >= 3 && valid(&stem) {
            emit(format!("s{lang}{stem}"))
        }
    }
}

/// Loads the lazy language analyzers away from latency-sensitive callers.
pub fn warm() {
    let _ = &*KO;
    let _ = &*JA;
    let _ = &*ZH;
    stems("warm", |_| {});
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn korean_tables_match_the_owned_decoder() {
        for table in [
            "dict.trie",
            "dict.valsidx",
            "dict.vals",
            "dict.wordsidx",
            "dict.words",
            "matrix.mtx",
        ] {
            let packed = std::fs::read(
                std::path::Path::new(env!("OUT_DIR"))
                    .join("lindera-ko-dic")
                    .join(table),
            )
            .unwrap();
            let size = u32::from_le_bytes(packed[..4].try_into().unwrap()) as usize;
            let expected = zstd::bulk::decompress(&packed[4..], size).unwrap();
            let actual = unpack("lindera-ko-dic", &packed);
            assert!(
                matches!(actual, lindera_dictionary::util::Data::Map(_)),
                "{table}"
            );
            assert!(
                *actual == expected[..],
                "dictionary bytes changed in {table}"
            );
        }
    }

    #[test]
    fn reject_wrong_mapped_length() {
        let packed = zstd::bulk::compress(b"table", 1).unwrap();
        let error = map_table(&packed, 6).unwrap_err();
        assert_eq!(error.kind(), std::io::ErrorKind::InvalidData);
    }
}
