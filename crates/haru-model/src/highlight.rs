//! Use grammar-specific captures for source styling
//! and always leave the original fenced source and offsets intact.
use std::{ops::Range, sync::OnceLock};
use tree_sitter::{
    InputEdit, Language, Parser, Point, Query, QueryCursor, StreamingIterator, Tree,
};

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
        if lower.contains("python") {
            return Some("python");
        }
        if lower.contains("bash") || lower.contains("/sh") || lower.contains("zsh") {
            return Some("bash");
        }
        if lower.contains("node") || lower.contains("deno") {
            return Some("javascript");
        }
        if lower.contains("swift") {
            return Some("swift");
        }
    }
    // 2. Git diff / unified patch
    if first_line.starts_with("diff --git ")
        || first_line.starts_with("@@ -")
        || (trimmed.contains("\n--- ") && trimmed.contains("\n+++ "))
        || (trimmed.lines().count() >= 2
            && trimmed.lines().any(|l| l.starts_with("+ "))
            && trimmed.lines().any(|l| l.starts_with("- "))
            && trimmed.lines().all(|l| {
                l.starts_with('+')
                    || l.starts_with('-')
                    || l.starts_with(' ')
                    || l.starts_with("@@")
            }))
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
    if trimmed.contains("fn ")
        && (trimmed.contains("-> ")
            || trimmed.contains("pub fn ")
            || trimmed.contains("impl ")
            || trimmed.contains("let mut "))
    {
        return Some("rust");
    }
    if trimmed.contains("func ")
        && (trimmed.contains("-> ")
            || trimmed.contains("struct ")
            || trimmed.contains("guard let ")
            || trimmed.contains("@MainActor")
            || trimmed.contains("import SwiftUI"))
    {
        return Some("swift");
    }
    if (trimmed.contains("def ") && trimmed.contains(":\n"))
        || trimmed.contains("if __name__ == \"__main__\":")
    {
        return Some("python");
    }
    if trimmed.contains("package main") && trimmed.contains("func ") {
        return Some("go");
    }
    if trimmed.starts_with("<!DOCTYPE html")
        || (trimmed.starts_with('<')
            && trimmed.contains("</")
            && (trimmed.contains("<div")
                || trimmed.contains("<html")
                || trimmed.contains("<table")))
    {
        return Some("html");
    }
    let upper = trimmed.to_ascii_uppercase();
    if (upper.starts_with("SELECT ")
        || upper.starts_with("CREATE TABLE ")
        || upper.starts_with("INSERT INTO "))
        && (upper.contains(" FROM ") || upper.contains(" VALUES ") || upper.contains(" WHERE "))
    {
        return Some("sql");
    }
    if (trimmed.contains("interface ")
        || trimmed.contains(": string")
        || trimmed.contains(": number"))
        && (trimmed.contains("const ")
            || trimmed.contains("function ")
            || trimmed.contains("export "))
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
            } else if content.starts_with("diff ")
                || content.starts_with("index ")
                || content.starts_with("--- ")
                || content.starts_with("+++ ")
            {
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

fn capture_spans(
    grammar: &Grammar,
    tree: &Tree,
    source: &str,
    offset_base: usize,
    query_range: Option<Range<usize>>,
    out: &mut Vec<(Range<usize>, &'static str)>,
) {
    let mut cursor = QueryCursor::new();
    if let Some(range) = query_range {
        cursor.set_byte_range(range);
    }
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
        let node_range = cap.node.byte_range();
        if node_range.is_empty() {
            continue;
        }
        let start_byte = offset_base + node_range.start;
        let mut start = start_byte;
        for line in source[node_range].split_inclusive('\n') {
            let end = start + line.trim_end_matches(['\r', '\n']).len();
            if start < end {
                out.push((start..end, kind));
            }
            start += line.len();
        }
    }
}

// Captures are emitted in query order, which is not guaranteed to be source
// order for overlapping patterns. Normalize to one deterministic, non-overlapping
// stream so both full and incremental updates produce identical coordinates.
fn normalize_spans(
    mut spans: Vec<(Range<usize>, &'static str)>,
) -> Vec<(Range<usize>, &'static str)> {
    if spans.is_empty() {
        return spans;
    }
    spans.sort_by_key(|(range, _)| range.start);
    let mut out: Vec<(Range<usize>, &'static str)> = Vec::with_capacity(spans.len());
    let mut last_end = 0usize;
    for (range, kind) in spans {
        if range.is_empty() {
            continue;
        }
        if out.is_empty() || range.start >= last_end {
            last_end = range.end;
            out.push((range, kind));
        }
    }
    out
}

fn collect(
    grammar: &Grammar,
    tree: &Tree,
    source: &str,
    offset_base: usize,
    out: &mut Vec<(Range<usize>, &'static str)>,
) {
    let mut spans = Vec::new();
    capture_spans(grammar, tree, source, offset_base, None, &mut spans);
    out.extend(normalize_spans(spans));
}

fn line_start(source: &str, byte: usize) -> usize {
    source[..byte.min(source.len())]
        .rfind('\n')
        .map_or(0, |index| index + 1)
}

fn line_end(source: &str, byte: usize) -> usize {
    let byte = byte.min(source.len());
    source[byte..]
        .find('\n')
        .map_or(source.len(), |index| byte + index + 1)
}

fn merge_ranges(mut ranges: Vec<Range<usize>>) -> Vec<Range<usize>> {
    ranges.retain(|range| range.start < range.end);
    ranges.sort_by_key(|range| range.start);
    let mut merged: Vec<Range<usize>> = Vec::with_capacity(ranges.len());
    for range in ranges {
        if let Some(last) = merged.last_mut() {
            if range.start <= last.end {
                last.end = last.end.max(range.end);
                continue;
            }
        }
        merged.push(range);
    }
    merged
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
    let Some(grammar) = grammar(effective_lang) else {
        return;
    };
    let mut parser = Parser::new();
    if parser.set_language(&grammar.language).is_err() {
        return;
    }
    let source = &text[range.clone()];
    let Some(tree) = parser.parse(source, None) else {
        return;
    };
    collect(&grammar, &tree, source, range.start, out);
}

fn to_utf16(
    source: &str,
    byte_spans: &[(Range<usize>, &'static str)],
) -> Vec<(usize, usize, &'static str)> {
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
        .iter()
        .filter_map(|(r, kind)| {
            let start = *utf16.get(r.start)?;
            let end = *utf16.get(r.end)?;
            (end > start).then_some((start, end - start, *kind))
        })
        .collect()
}

/// Highlights a single code block and returns block-local UTF-16 `(start, length, kind)` spans.
/// Unsupported or empty languages return an empty vec so plain text / pseudocode stays neutral.
pub fn highlight_utf16(language: &str, source: &str) -> Vec<(usize, usize, &'static str)> {
    if source.is_empty() || source.len() > 128 * 1024 {
        return vec![];
    }
    let mut byte_spans = vec![];
    tokens(source, language, 0..source.len(), &mut byte_spans);
    to_utf16(source, &byte_spans)
}

fn point_at(text: &str, byte: usize) -> Point {
    let mut point = Point { row: 0, column: 0 };
    for (i, ch) in text.char_indices() {
        if i >= byte {
            break;
        }
        if ch == '\n' {
            point.row += 1;
            point.column = 0;
        } else {
            point.column += ch.len_utf8();
        }
    }
    point
}

fn text_edit(old: &str, new: &str) -> Option<InputEdit> {
    if old == new {
        return None;
    }
    let mut prefix = 0usize;
    let mut old_chars = old.char_indices();
    let mut new_chars = new.char_indices();
    loop {
        match (old_chars.next(), new_chars.next()) {
            (Some((i, a)), Some((_, b))) if a == b => prefix = i + a.len_utf8(),
            _ => break,
        }
    }
    let mut suffix = 0usize;
    let mut old_tail = old[prefix..].chars().rev();
    let mut new_tail = new[prefix..].chars().rev();
    loop {
        match (old_tail.next(), new_tail.next()) {
            (Some(a), Some(b)) if a == b => suffix += a.len_utf8(),
            _ => break,
        }
    }
    let old_end = old.len().saturating_sub(suffix);
    let new_end = new.len().saturating_sub(suffix);
    Some(InputEdit {
        start_byte: prefix,
        old_end_byte: old_end,
        new_end_byte: new_end,
        start_position: point_at(old, prefix),
        old_end_position: point_at(old, old_end),
        new_end_position: point_at(new, new_end),
    })
}

/// Reusable Tree-sitter state for one editable code block. Consecutive edits are
/// parsed incrementally through `Tree::edit` + reparse instead of a fresh parse.
pub struct CodeHighlightSession {
    language: String,
    parser: Option<Parser>,
    tree: Option<Tree>,
    source: String,
    byte_spans: Vec<(Range<usize>, &'static str)>,
    utf16_spans: Vec<(usize, usize, &'static str)>,
}

impl Default for CodeHighlightSession {
    fn default() -> Self {
        Self {
            language: String::new(),
            parser: None,
            tree: None,
            source: String::new(),
            byte_spans: Vec::new(),
            utf16_spans: Vec::new(),
        }
    }
}

impl CodeHighlightSession {
    pub fn new() -> Self {
        Self::default()
    }

    fn reset(&mut self) {
        self.language.clear();
        self.parser = None;
        self.tree = None;
        self.source.clear();
        self.byte_spans.clear();
        self.utf16_spans.clear();
    }

    fn finish(
        &mut self,
        source: &str,
        byte_spans: Vec<(Range<usize>, &'static str)>,
    ) -> Vec<(usize, usize, &'static str)> {
        let utf16 = to_utf16(source, &byte_spans);
        self.source = source.to_owned();
        self.byte_spans = byte_spans;
        self.utf16_spans = utf16.clone();
        utf16
    }

    /// Returns block-local UTF-16 spans for `source`, reusing the previous tree
    /// with an explicit byte/point edit when the language is unchanged.
    /// Changed-range queries avoid recollecting captures for untouched code.
    pub fn highlight(&mut self, language: &str, source: &str) -> Vec<(usize, usize, &'static str)> {
        if source.len() > 128 * 1024 {
            self.reset();
            return vec![];
        }
        let normalized = language
            .split_whitespace()
            .next()
            .unwrap_or("")
            .to_ascii_lowercase();
        let detected: Option<String> = if normalized == "auto" {
            detect_language(source).map(str::to_owned)
        } else {
            Some(normalized)
        };
        let Some(effective) = detected else {
            self.reset();
            return vec![];
        };
        if source.is_empty() {
            self.reset();
            return vec![];
        }
        if matches!(effective.as_str(), "diff" | "patch") {
            if self.language == effective && self.source == source {
                return self.utf16_spans.clone();
            }
            self.reset();
            let mut spans = vec![];
            highlight_diff(source, 0..source.len(), &mut spans);
            let utf16 = to_utf16(source, &spans);
            self.language = effective;
            self.source = source.to_owned();
            self.byte_spans = spans;
            self.utf16_spans = utf16.clone();
            return utf16;
        }
        let Some(grammar) = grammar(&effective) else {
            self.reset();
            return vec![];
        };
        let language_changed = self.language != effective || self.parser.is_none();
        if language_changed {
            let mut parser = Parser::new();
            if parser.set_language(&grammar.language).is_err() {
                self.reset();
                return vec![];
            }
            self.parser = Some(parser);
            self.tree = None;
            self.byte_spans.clear();
            self.utf16_spans.clear();
            self.source.clear();
            self.language = effective;
        }
        if self.tree.is_some() && self.source == source {
            return self.utf16_spans.clone();
        }
        let edit = if language_changed {
            None
        } else {
            text_edit(&self.source, source)
        };
        let mut old_tree = if language_changed {
            None
        } else {
            self.tree.take()
        };
        if let (Some(tree), Some(edit)) = (old_tree.as_mut(), edit.as_ref()) {
            tree.edit(edit);
        }
        let Some(parser) = self.parser.as_mut() else {
            self.reset();
            return vec![];
        };
        let Some(tree) = parser.parse(source, old_tree.as_ref()) else {
            self.reset();
            return vec![];
        };
        let byte_spans = if let (Some(old), Some(edit)) = (old_tree.as_ref(), edit.as_ref()) {
            // Recollect whole lines that intersect a structural change so any
            // token crossing the edit boundary is replaced consistently.
            let mut ranges: Vec<Range<usize>> = old
                .changed_ranges(&tree)
                .filter(|range| range.start_byte <= source.len() && range.end_byte <= source.len())
                .map(|range| line_start(source, range.start_byte)..line_end(source, range.end_byte))
                .collect();
            if edit.start_byte <= source.len() && edit.new_end_byte <= source.len() {
                ranges
                    .push(line_start(source, edit.start_byte)..line_end(source, edit.new_end_byte));
            }
            let query_ranges = merge_ranges(ranges);
            let delta = edit.new_end_byte as isize - edit.old_end_byte as isize;
            let mut combined: Vec<(Range<usize>, &'static str)> =
                Vec::with_capacity(self.byte_spans.len());
            for (range, kind) in &self.byte_spans {
                let mapped = if range.end <= edit.start_byte {
                    Some(range.clone())
                } else if range.start >= edit.old_end_byte {
                    let start = range.start as isize + delta;
                    let end = range.end as isize + delta;
                    (start >= 0 && end > start).then_some(start as usize..end as usize)
                } else {
                    None
                };
                let Some(mapped) = mapped else {
                    continue;
                };
                if mapped.end > source.len() {
                    continue;
                }
                if query_ranges
                    .iter()
                    .any(|query| mapped.end > query.start && mapped.start < query.end)
                {
                    continue;
                }
                combined.push((mapped, *kind));
            }
            for range in &query_ranges {
                capture_spans(
                    &grammar,
                    &tree,
                    source,
                    0,
                    Some(range.clone()),
                    &mut combined,
                );
            }
            normalize_spans(combined)
        } else {
            let mut spans = Vec::new();
            collect(&grammar, &tree, source, 0, &mut spans);
            spans
        };
        self.tree = Some(tree);
        self.finish(source, byte_spans)
    }
}

#[test]
fn incremental_session_matches_stateless_across_unicode_edits() {
    use crate::highlight::CodeHighlightSession;
    let mut session = CodeHighlightSession::new();
    let mut source = String::from("let value = 42\nfunc demo() { print(\"안녕\") }");
    let first = session.highlight("swift", &source);
    assert_eq!(first, highlight_utf16("swift", &source));
    let edits = [
        "let value = 43\nfunc demo() { print(\"안녕\") }",
        "let value = 43\nfunc demo() {\n  // 🌱 주석\n  print(\"안녕\")\n}",
        "let value = 43\nfunc demo() {\n  print(\"안녕\")\n}",
        "let value = 43\nfunc demo() { print(\"hello\") }",
        "let value = 43\nlet extra = \"👩🏽‍💻\"\nfunc demo() { print(\"hello\") }",
        "let value = 43",
        "let value = 43\nfunc demo() { print(\"hello\") }",
    ];
    for next in edits {
        source = next.to_string();
        let incremental = session.highlight("swift", &source);
        let baseline = highlight_utf16("swift", &source);
        assert_eq!(incremental, baseline, "mismatch for {source:?}");
    }
}

#[test]
fn incremental_session_matches_stateless_across_structural_edits() {
    let fixtures: [(&str, &[&str]); 3] = [
        (
            "swift",
            &[
                "let value = 1\nfunc demo() { print(\"hi\") }",
                "let  value = 1\nfunc demo() { print(\"hi\") }",
                "// comment\nlet  value = 1\nfunc demo() { print(\"hi\") }",
                "/* multi\nline */\nlet  value = 1\nfunc demo() { print(\"hi\") }",
                "/* multi\nline changed */\nlet  value = 1\n\nfunc demo() { print(\"hi\") }",
                "/* multi\nline changed */\nlet  value = 1\n\nfunc demo() { print(\"hi\"); }",
                "/* multi\nline changed */\nlet  value = 1\nfunc demo() { print(\"hi\"); }",
                "let  value = 1\nfunc demo() { print(\"hi\"); }",
                "",
                "let value = 1",
            ],
        ),
        (
            "python",
            &[
                "def f():\n    return \"\"\"one\ntwo\"\"\"",
                "def f():\n    return \"\"\"one\nthree\nfour\"\"\"",
                "def f():\n    x = 1  # note\n    return \"\"\"one\nthree\nfour\"\"\"",
                "def f():\n    x = 2  # noted\n    return \"\"\"one\nthree\nfour\"\"\"",
                "def f():\n    return \"\"\"one\nthree\nfour\"\"\"",
            ],
        ),
        (
            "rust",
            &[
                "fn main() { let x = 1; }",
                "fn main() {\n    let x = 1;\n}",
                "fn main() {\n    // 댓글 🌱\n    let x = 1;\n}",
                "fn main() {\n    // 댓글 🌱 changed\n    let x = 2;\n}",
                "fn main() {\n    let x = 2;\n}",
            ],
        ),
    ];
    for (language, sources) in fixtures {
        let mut session = CodeHighlightSession::new();
        for source in sources {
            let incremental = session.highlight(language, source);
            let baseline = highlight_utf16(language, source);
            assert_eq!(
                incremental, baseline,
                "incremental mismatch for {language}: {source:?}"
            );
        }
    }
}

#[test]
fn incremental_session_resets_on_language_change_and_auto_detect() {
    use crate::highlight::CodeHighlightSession;
    let mut session = CodeHighlightSession::new();
    let swift = session.highlight("swift", "func demo() { let x = 1 }");
    assert!(!swift.is_empty());
    let rust = session.highlight("rust", "fn demo() { let x = 1 }");
    assert_eq!(rust, highlight_utf16("rust", "fn demo() { let x = 1 }"));
    let auto = session.highlight("auto", "fn main() -> i32 { 1 }");
    assert_eq!(auto, highlight_utf16("rust", "fn main() -> i32 { 1 }"));
    let diff = session.highlight("diff", "+added\n-removed");
    assert_eq!(diff, highlight_utf16("diff", "+added\n-removed"));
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
        spans
            .iter()
            .any(|&(s, l, k)| k == "keyword" && extract(s, l) == "let"),
        "Missing swift keyword: {spans:?}"
    );
    assert!(
        spans
            .iter()
            .any(|&(s, l, k)| k == "codeString" && extract(s, l).contains("👩🏽‍💻")),
        "Emoji/CJK string misaligned: {spans:?}"
    );
    assert!(
        spans
            .iter()
            .any(|&(s, l, k)| k == "codeComment" && extract(s, l) == "// 주석"),
        "Korean comment misaligned: {spans:?}"
    );
    assert!(
        spans
            .iter()
            .any(|&(s, l, k)| k == "codeNumber" && extract(s, l) == "42"),
        "Trailing number misaligned after surrogate pairs: {spans:?}"
    );
}

#[test]
fn diff_highlighting_and_conservative_auto_detection() {
    let diff_src =
        "@@ -1,2 +1,2 @@\n- let status = Status::Pending;\n+ let status = Status::Ready;";
    let spans = highlight_utf16("diff", diff_src);
    assert!(
        spans.iter().any(|&(_, _, k)| k == "codeType"),
        "Missing hunk header"
    );
    assert!(
        spans.iter().any(|&(_, _, k)| k == "codeDiffDelete"),
        "Missing diff delete"
    );
    assert!(
        spans.iter().any(|&(_, _, k)| k == "codeDiffAdd"),
        "Missing diff add"
    );

    // Auto detection recognizes clear diff/Rust/Swift/JSON and rejects pseudocode.
    assert_eq!(detect_language(diff_src), Some("diff"));
    assert_eq!(
        detect_language("fn is_actionable(task: &Task) -> bool { true }"),
        Some("rust")
    );
    assert_eq!(detect_language("{\"a\": 1, \"b\": true}"), Some("json"));
    assert_eq!(
        detect_language("Actionable =\n    unfinished\n    AND active workflow"),
        None
    );
    assert!(highlight_utf16("auto", "Actionable =\n    unfinished").is_empty());
    assert!(!highlight_utf16("auto", "fn demo() -> i32 { 1 }").is_empty());
}
