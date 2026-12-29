//! Keep capture and index keys identical without loading search dictionaries.
pub mod markdown;

pub const MAX_FILE_BYTES: usize = 32 * 1024 * 1024;
pub const MAX_MEDIA_BYTES: usize = 64 * 1024 * 1024;
pub const MAX_IMPORT_ITEMS: usize = 5000;
pub const MAX_IMPORT_FILES: usize = 100_000;
use unicode_normalization::UnicodeNormalization;

use icu_properties::{props::Script, CodePointMapData};
fn script(c: char) -> Script {
    CodePointMapData::<Script>::new().get(c)
}
pub fn han(c: char) -> bool {
    script(c) == Script::Han
}
pub fn kana(c: char) -> bool {
    matches!(script(c), Script::Katakana | Script::Hiragana)
        || matches!(c, 'ー' | 'ｰ' | 'ﾞ' | 'ﾟ' | '・' | '゙' | '゚')
}
pub fn hangul(c: char) -> bool {
    script(c) == Script::Hangul
}
pub fn joined_script(c: char) -> bool {
    han(c) || kana(c) || hangul(c) || script(c) == Script::Thai
}
pub fn hangul_initial_index(c: char) -> Option<usize> {
    ('가'..='힣')
        .contains(&c)
        .then(|| (c as usize - '가' as usize) / 588)
}
pub fn utf16_len(text: &str) -> usize {
    text.encode_utf16().count()
}
pub fn byte_at_utf16(text: &str, mut units: usize) -> Option<usize> {
    for (i, c) in text.char_indices() {
        if units == 0 {
            return Some(i);
        }
        units = units.checked_sub(c.len_utf16())?;
    }
    (units == 0).then_some(text.len())
}
#[test]
fn textkit_offsets() {
    assert_eq!(byte_at_utf16("a😀", 2), None);
    assert_eq!(byte_at_utf16("a😀", 3), Some(5));
    assert_eq!(byte_at_utf16("a😀", 4), None);
    assert!(han('𠀀') && kana('ー') && hangul('ᄀ'));
}

pub fn key_chars(text: &str) -> impl Iterator<Item = char> + '_ {
    text.nfc().flat_map(char::to_lowercase)
}

pub fn normalize(text: &str) -> String {
    key_chars(text).collect()
}

// File lookup historically applies contextual lowercase (e.g. final sigma).
pub fn filename(text: &str) -> String {
    text.nfc().collect::<String>().to_lowercase()
}

#[test]
fn equivalent_spellings() {
    assert_eq!(normalize("E\u{301}"), normalize("é"));
    assert_eq!(filename("ΟΣ"), "ος");
    assert_eq!(normalize("ΟΣ"), "οσ");
}
