//! Use grammar-specific captures for source styling
//! and always leave the original fenced source and offsets intact.
use std::{ops::Range, sync::OnceLock};
use tree_sitter::{Language, Parser, Query, QueryCursor, StreamingIterator};

struct Grammar {
    language: Language,
    query: Query,
}

fn grammar(info: &str) -> Option<&'static Grammar> {
    macro_rules! syntax {
        ($module:ident,$query:ident) => {
            syntax!($module::LANGUAGE, $module::$query, "")
        };
        ($lang:expr,$query:expr,$base:expr) => {{
            static CACHE: OnceLock<Option<Grammar>> = OnceLock::new();
            CACHE
                .get_or_init(|| {
                    let language = $lang.into();
                    let query = Query::new(&language, &format!("{}\n{}", $base, $query)).ok()?;
                    Some(Grammar { language, query })
                })
                .as_ref()
        }};
    }
    match info
        .split_whitespace()
        .next()
        .unwrap_or("")
        .to_ascii_lowercase()
        .as_str()
    {
        "rust" | "rs" => syntax!(tree_sitter_rust, HIGHLIGHTS_QUERY),
        "swift" => syntax!(tree_sitter_swift, HIGHLIGHTS_QUERY),
        "python" | "py" => syntax!(tree_sitter_python, HIGHLIGHTS_QUERY),
        "javascript" | "js" | "jsx" => syntax!(tree_sitter_javascript, HIGHLIGHT_QUERY),
        "ts" | "typescript" => syntax!(
            tree_sitter_typescript::LANGUAGE_TYPESCRIPT,
            tree_sitter_typescript::HIGHLIGHTS_QUERY,
            tree_sitter_javascript::HIGHLIGHT_QUERY
        ),
        "tsx" => syntax!(
            tree_sitter_typescript::LANGUAGE_TSX,
            tree_sitter_typescript::HIGHLIGHTS_QUERY,
            tree_sitter_javascript::HIGHLIGHT_QUERY
        ),
        "json" => syntax!(tree_sitter_json, HIGHLIGHTS_QUERY),
        "bash" | "sh" | "shell" | "zsh" => syntax!(tree_sitter_bash, HIGHLIGHT_QUERY),
        "sql" => syntax!(tree_sitter_sequel, HIGHLIGHTS_QUERY),
        "html" => syntax!(tree_sitter_html, HIGHLIGHTS_QUERY),
        "css" => syntax!(tree_sitter_css, HIGHLIGHTS_QUERY),
        "yaml" | "yml" => syntax!(tree_sitter_yaml, HIGHLIGHTS_QUERY),
        "toml" => syntax!(tree_sitter_toml_ng, HIGHLIGHTS_QUERY),
        "c" => syntax!(tree_sitter_c, HIGHLIGHT_QUERY),
        "cpp" | "c++" | "cc" => syntax!(
            tree_sitter_cpp::LANGUAGE,
            tree_sitter_cpp::HIGHLIGHT_QUERY,
            tree_sitter_c::HIGHLIGHT_QUERY
        ),
        "go" | "golang" => syntax!(tree_sitter_go, HIGHLIGHTS_QUERY),
        _ => None,
    }
}

/// High-confidence heuristic language detector used only when language mode is `auto`.
/// Intentionally conservative: returns `None` (Plain text) for pseudocode or ambiguous snippets.
pub fn detect_language(source: &str) -> Option<&'static str> {
    let trimmed = source.trim();
    if trimmed.is_empty() {
        return None;
    }
    let first_line = trimmed.lines().next().unwrap_or("").trim();
    // 1. Shebangs
    if let Some(rest) = first_line.strip_prefix("#!") {
        let lower = rest.to_ascii_lowercase();
        if lower.contains("python") { return Some("python"); }
        if lower.contains("bash") || lower.contains("/sh") || lower.contains("zsh") { return Some("bash"); }
        if lower.contains("node") || lower.contains("deno") { return Some("javascript"); }
        if lower.contains("swift") { return Some("swift"); }
    }
    // 2. Git diff / unified patch
    if first_line.starts_with("diff --git ")
        || first_line.starts_with("@@ -")
        || (trimmed.contains("\n--- ") && trimmed.contains("\n+++ "))
        || (trimmed.lines().count() >= 2
            && trimmed.lines().any(|l| l.starts_with("+ "))
            && trimmed.lines().any(|l| l.starts_with("- "))
            && trimmed.lines().all(|l| l.starts_with('+') || l.starts_with('-') || l.starts_with(' ') || l.starts_with("@@")))
    {
        return Some("diff");
    }
    // 3. Strict JSON object/array
    if (trimmed.starts_with('{') && trimmed.ends_with('}'))
        || (trimmed.starts_with('[') && trimmed.ends_with(']'))
    {
        if serde_json::from_str::<serde_json::Value>(trimmed).is_ok() {
            return Some("json");
        }
    }
    // 4. High-confidence language markers
    if trimmed.contains("fn ") && (trimmed.contains("-> ") || trimmed.contains("pub fn ") || trimmed.contains("impl ") || trimmed.contains("let mut ")) {
        return Some("rust");
    }
    if trimmed.contains("func ") && (trimmed.contains("-> ") || trimmed.contains("struct ") || trimmed.contains("guard let ") || trimmed.contains("@MainActor") || trimmed.contains("import SwiftUI")) {
        return Some("swift");
    }
    if (trimmed.contains("def ") && trimmed.contains(":\n")) || trimmed.contains("if __name__ == \"__main__\":") {
        return Some("python");
    }
    if trimmed.contains("package main") && trimmed.contains("func ") {
        return Some("go");
    }
    if trimmed.starts_with("<!DOCTYPE html") || (trimmed.starts_with('<') && trimmed.contains("</") && (trimmed.contains("<div") || trimmed.contains("<html") || trimmed.contains("<table"))) {
        return Some("html");
    }
    let upper = trimmed.to_ascii_uppercase();
    if (upper.starts_with("SELECT ") || upper.starts_with("CREATE TABLE ") || upper.starts_with("INSERT INTO "))
        && (upper.contains(" FROM ") || upper.contains(" VALUES ") || upper.contains(" WHERE "))
    {
        return Some("sql");
    }
    if (trimmed.contains("interface ") || trimmed.contains(": string") || trimmed.contains(": number"))
        && (trimmed.contains("const ") || trimmed.contains("function ") || trimmed.contains("export "))
    {
        return Some("typescript");
    }
    None
}

fn highlight_diff(source: &str, range: Range<usize>, out: &mut Vec<(Range<usize>, &'static str)>) {
    let mut pos = range.start;
    for line in source[range].split_inclusive('\n') {
        let content_len = line.trim_end_matches(['\r', '\n']).len();
        if content_len > 0 {
            let content = &line[..content_len];
            let kind = if content.starts_with("@@") {
                Some("codeType")
            } else if content.starts_with("diff ") || content.starts_with("index ") || content.starts_with("--- ") || content.starts_with("+++ ") {
                Some("codeComment")
            } else if content.starts_with('+') {
                Some("codeDiffAdd")
            } else if content.starts_with('-') {
                Some("codeDiffDelete")
            } else {
                None
            };
            if let Some(k) = kind {
                out.push((pos..pos + content_len, k));
            }
        }
        pos += line.len();
    }
}

pub(crate) fn tokens(
    text: &str,
    info: &str,
    range: Range<usize>,
    out: &mut Vec<(Range<usize>, &'static str)>,
) {
    if range.is_empty() || range.len() > 128 * 1024 {
        return;
    }
    let normalized_info = info
        .split_whitespace()
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    let effective_lang: &str = if normalized_info == "auto" {
        match detect_language(&text[range.clone()]) {
            Some(detected) => detected,
            None => return,
        }
    } else {
        normalized_info.as_str()
    };
    if matches!(effective_lang, "diff" | "patch") {
        highlight_diff(text, range, out);
        return;
    }
    let Some(grammar) = grammar(effective_lang) else { return };
    let mut parser = Parser::new();
    if parser.set_language(&grammar.language).is_err() {
        return;
    }
    let source = &text[range.clone()];
    let Some(tree) = parser.parse(source, None) else {
        return;
    };
    let mut cursor = QueryCursor::new();
    let mut captures = cursor.captures(&grammar.query, tree.root_node(), source.as_bytes());
    while let Some((m, i)) = captures.next() {
        let cap = m.captures[*i];
        let name = grammar.query.capture_names()[cap.index as usize];
        let kind = match name.split('.').next().unwrap_or_default() {
            "keyword" | "boolean" | "conditional" | "repeat" | "include" | "exception" => "keyword",
            "string" | "character" => "codeString",
            "comment" => "codeComment",
            "number" | "float" => "codeNumber",
            "constant" => {
                let node_kind = cap.node.kind();
                if node_kind.contains("integer")
                    || node_kind.contains("float")
                    || node_kind.contains("number")
                {
                    "codeNumber"
                } else {
                    "codeConstant"
                }
            }
            "function" | "method" => "codeFunction",
            "type" | "constructor" | "tag" => "codeType",
            "property" | "attribute" => "codeProperty",
            "operator" => "codeOperator",
            _ => continue,
        };
        let r = cap.node.byte_range();
        if r.is_empty() {
            continue;
        }
        let r = range.start + r.start..range.start + r.end;
        if out.last().is_none_or(|prev| prev.0.end <= r.start) {
            let mut start = r.start;
            for line in text[r].split_inclusive('\n') {
                let end = start + line.trim_end_matches(['\r', '\n']).len();
                if start < end {
                    out.push((start..end, kind));
                }
                start += line.len();
            }
        }
    }
}

/// Highlights a single code block and returns block-local UTF-16 `(start, length, kind)` spans.
/// Unsupported or empty languages return an empty vec so plain text / pseudocode stays neutral.
pub fn highlight_utf16(language: &str, source: &str) -> Vec<(usize, usize, &'static str)> {
    if source.is_empty() || source.len() > 128 * 1024 {
        return vec![];
    }
    let mut byte_spans = vec![];
    tokens(source, language, 0..source.len(), &mut byte_spans);
    if byte_spans.is_empty() {
        return vec![];
    }
    let mut utf16 = vec![0usize; source.len() + 1];
    let mut pos = 0usize;
    for (i, ch) in source.char_indices() {
        utf16[i] = pos;
        pos += ch.len_utf16();
    }
    utf16[source.len()] = pos;
    byte_spans
        .into_iter()
        .filter_map(|(r, kind)| {
            let start = *utf16.get(r.start)?;
            let end = *utf16.get(r.end)?;
            (end > start).then_some((start, end - start, kind))
        })
        .collect()
}

#[test]
fn keyword_offsets_are_utf16() {
    let body = "🌱\n~~~rust\nfn demo() { /* fn */ }\n~~~";
    let words: Vec<_> = crate::editor::spans(body)
        .into_iter()
        .filter(|s| s.kind == "keyword")
        .map(|s| (s.start, s.length))
        .collect();
    assert_eq!(words, [(11, 2)]);
}

#[test]
fn all_languages_have_working_queries() {
    for (info, source) in [
        ("rust", "fn f() {}"),
        ("swift", "let a = 2"),
        ("python", "def f(): pass"),
        ("javascript", "const x = 1"),
        ("typescript", "const x: number = 1"),
        ("tsx", "const x = <p/>"),
        ("json", r#"{"x":42}"#),
        ("bash", "echo \"hi\""),
        ("sql", "SELECT name FROM users;"),
        ("html", "<p>Hello</p>"),
        ("css", "p { color: red; }"),
        ("yaml", "key: 42"),
        ("toml", "key = 42"),
        ("c", "int x = 1;"),
        ("cpp", "class Foo {};"),
        ("go", "package main"),
    ] {
        assert!(grammar(info).is_some(), "invalid grammar query for {info}");
        let mut spans = vec![];
        tokens(source, info, 0..source.len(), &mut spans);
        assert!(!spans.is_empty(), "no captures for {info}");
    }
}
#[test]
fn code_tokens_use_original_coordinates() {
    let body = "🌱\n~~~rust\nfn demo() { /* 주석\n한 */ let x = \"한\"; let y = 42; }\n~~~";
    let utf16: Vec<_> = body.encode_utf16().collect();
    let spans = crate::editor::spans(body);
    for (kind, word) in [
        ("codeString", "\"한\""),
        ("codeComment", "/* 주석"),
        ("codeComment", "한 */"),
        ("codeNumber", "42"),
        ("codeFunction", "demo"),
    ] {
        assert!(
            spans.iter().any(|s| s.kind == kind
                && String::from_utf16(&utf16[s.start..s.start + s.length]).unwrap() == word),
            "{kind}"
        );
    }
}

#[test]
fn unlabeled_and_pseudocode_blocks_stay_plain() {
    for lang in ["", "text", "plain", "pseudocode", "unknown"] {
        assert!(
            highlight_utf16(lang, "Actionable =\n    unfinished\n    AND active").is_empty(),
            "Should not highlight {lang:?}"
        );
    }
}

#[test]
fn highlight_utf16_handles_cjk_emoji_and_combining_marks() {
    let source = "let 이름 = \"한글 🌱 👩🏽‍💻 e\u{0301} 日本語\"\n// 주석\nlet count = 42";
    let utf16: Vec<u16> = source.encode_utf16().collect();
    let spans = highlight_utf16("swift", source);
    let extract = |s: usize, l: usize| String::from_utf16(&utf16[s..s + l]).unwrap();
    assert!(
        spans.iter().any(|&(s, l, k)| k == "keyword" && extract(s, l) == "let"),
        "Missing swift keyword: {spans:?}"
    );
    assert!(
        spans.iter().any(|&(s, l, k)| k == "codeString" && extract(s, l).contains("👩🏽‍💻")),
        "Emoji/CJK string misaligned: {spans:?}"
    );
    assert!(
        spans.iter().any(|&(s, l, k)| k == "codeComment" && extract(s, l) == "// 주석"),
        "Korean comment misaligned: {spans:?}"
    );
    assert!(
        spans.iter().any(|&(s, l, k)| k == "codeNumber" && extract(s, l) == "42"),
        "Trailing number misaligned after surrogate pairs: {spans:?}"
    );
}

#[test]
fn diff_highlighting_and_conservative_auto_detection() {
    let diff_src = "@@ -1,2 +1,2 @@\n- let status = Status::Pending;\n+ let status = Status::Ready;";
    let spans = highlight_utf16("diff", diff_src);
    assert!(spans.iter().any(|&(_, _, k)| k == "codeType"), "Missing hunk header");
    assert!(spans.iter().any(|&(_, _, k)| k == "codeDiffDelete"), "Missing diff delete");
    assert!(spans.iter().any(|&(_, _, k)| k == "codeDiffAdd"), "Missing diff add");

    // Auto detection recognizes clear diff/Rust/Swift/JSON and rejects pseudocode.
    assert_eq!(detect_language(diff_src), Some("diff"));
    assert_eq!(detect_language("fn is_actionable(task: &Task) -> bool { true }"), Some("rust"));
    assert_eq!(detect_language("{\"a\": 1, \"b\": true}"), Some("json"));
    assert_eq!(detect_language("Actionable =\n    unfinished\n    AND active workflow"), None);
    assert!(highlight_utf16("auto", "Actionable =\n    unfinished").is_empty());
    assert!(!highlight_utf16("auto", "fn demo() -> i32 { 1 }").is_empty());
}
