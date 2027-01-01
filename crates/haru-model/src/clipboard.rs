//! Shared clipboard interpretation, structured transfer fragments, and destination-aware paste planning.
//! Runs without a browser, external entities, or network I/O.
use crate::{writing::link, Result};
use html5ever::tokenizer::{BufferQueue, StartTag, Token, TokenSink, TokenSinkResult, Tokenizer};
use serde::{Deserialize, Serialize};
use std::cell::RefCell;

pub const FRAGMENT_VERSION: u32 = 1;
pub const MAX_HTML_BYTES: usize = 2 * 1024 * 1024;
pub const MAX_TEXT_BYTES: usize = 10 * 1024 * 1024;
pub const MAX_FRAGMENT_BYTES: usize = 10 * 1024 * 1024;
pub const MAX_TASK_BULK_CONFIRM_THRESHOLD: usize = 100;
pub const MAX_ITEMS_PER_FRAGMENT: usize = 1000;
pub const MAX_NESTING_DEPTH: usize = 16;

// MARK: - HTML to Markdown conversion

#[derive(Default)]
struct TableState {
    rows: Vec<Vec<(String, bool)>>,
    current_row: Vec<(String, bool)>,
    current_cell: String,
    in_cell: bool,
    cell_is_header: bool,
}

#[derive(Default)]
struct Fragment {
    text: String,
    lists: Vec<Option<u32>>,
    anchors: Vec<(usize, Option<String>)>,
    hidden: Vec<String>,
    blockquote_depth: usize,
    in_pre: bool,
    pre_lang: Option<String>,
    pre_buffer: String,
    inline_code_depth: usize,
    inline_code: Option<String>,
    table: Option<TableState>,
    pending_checkbox: Option<bool>,
    invalid: bool,
}

fn max_backtick_run(s: &str) -> usize {
    let mut best = 0;
    let mut cur = 0;
    for b in s.bytes() {
        if b == b'`' {
            cur += 1;
            if cur > best {
                best = cur;
            }
        } else {
            cur = 0;
        }
    }
    best
}

impl Fragment {
    fn push_str(&mut self, s: &str) {
        if let Some(code) = self.inline_code.as_mut() {
            for ch in s.chars() {
                if ch == '\n' || ch == '\r' {
                    if !code.ends_with(' ') {
                        code.push(' ');
                    }
                } else {
                    code.push(ch);
                }
            }
            return;
        }
        if let Some(table) = self.table.as_mut() {
            if table.in_cell {
                table.current_cell.push_str(s);
            }
            return;
        }
        if self.in_pre {
            self.pre_buffer.push_str(s);
            return;
        }
        self.text.push_str(s);
    }

    fn flush_inline_code(&mut self) {
        self.inline_code_depth = 0;
        let Some(raw) = self.inline_code.take() else {
            return;
        };
        let content = raw.trim_matches(['\n', '\r']);
        if content.is_empty() {
            return;
        }
        let ticks = "`".repeat(max_backtick_run(content) + 1);
        let pad = content.starts_with('`')
            || content.ends_with('`')
            || (content.starts_with(' ') && content.ends_with(' ') && !content.trim().is_empty());
        let formatted = if pad {
            format!("{ticks} {content} {ticks}")
        } else {
            format!("{ticks}{content}{ticks}")
        };
        self.push_str(&formatted);
    }

    fn flush_pre(&mut self) {
        if !self.in_pre {
            return;
        }
        self.in_pre = false;
        let lang = self.pre_lang.take().unwrap_or_default();
        let code = std::mem::take(&mut self.pre_buffer);
        let trimmed = code.trim_matches('\n');
        let fence = "`".repeat(max_backtick_run(trimmed).max(2) + 1);
        self.newline();
        self.text.push_str(&fence);
        self.text.push_str(&lang);
        self.text.push('\n');
        self.text.push_str(trimmed);
        self.text.push('\n');
        self.text.push_str(&fence);
        self.text.push('\n');
    }

    fn newline(&mut self) {
        if self.inline_code.is_some() {
            self.flush_inline_code();
        }
        if let Some(table) = self.table.as_mut() {
            if table.in_cell && !table.current_cell.ends_with(' ') && !table.current_cell.is_empty()
            {
                table.current_cell.push(' ');
            }
            return;
        }
        if self.in_pre {
            if !self.pre_buffer.is_empty() && !self.pre_buffer.ends_with('\n') {
                self.pre_buffer.push('\n');
            }
            return;
        }
        while self.text.ends_with('\u{2028}') {
            self.text.pop();
        }
        if !self.text.is_empty() && !self.text.ends_with('\n') {
            self.text.push('\n');
        }
        if self.blockquote_depth > 0 && self.text.ends_with('\n') {
            for _ in 0..self.blockquote_depth {
                self.text.push_str("> ");
            }
        }
    }

    fn flush_table(&mut self) {
        if self.inline_code.is_some() {
            self.flush_inline_code();
        }
        let Some(mut table) = self.table.take() else {
            return;
        };
        if table.in_cell {
            let cell = normalize_cell(&table.current_cell);
            table.current_row.push((cell, table.cell_is_header));
            table.in_cell = false;
        }
        if !table.current_row.is_empty() {
            table.rows.push(std::mem::take(&mut table.current_row));
        }
        let col_count = table.rows.iter().map(Vec::len).max().unwrap_or(0);
        if col_count == 0 || table.rows.is_empty() {
            return;
        }
        self.newline();
        if !self.text.is_empty() && !self.text.ends_with("\n\n") {
            self.text.push('\n');
        }
        for (row_idx, row) in table.rows.iter().enumerate() {
            self.text.push('|');
            for col in 0..col_count {
                let cell = row.get(col).map(|(c, _)| c.as_str()).unwrap_or("");
                self.text.push(' ');
                self.text.push_str(cell);
                self.text.push_str(" |");
            }
            self.text.push('\n');
            if row_idx == 0 {
                self.text.push('|');
                for _ in 0..col_count {
                    self.text.push_str(" --- |");
                }
                self.text.push('\n');
            }
        }
        // GFM tables require a blank line to terminate before a following paragraph;
        // without it, pulldown-cmark absorbs subsequent lines as additional table rows.
        self.text.push('\n');
    }

    fn consume(&mut self, token: Token) {
        if self.invalid {
            return;
        }
        let tag = match token {
            Token::CharacterTokens(s) if self.hidden.is_empty() => {
                if self.inline_code.is_some() {
                    self.push_str(&s);
                } else if self.in_pre {
                    self.pre_buffer.push_str(&s);
                } else if self.table.is_some() {
                    self.push_str(&s);
                } else if !(self.text.ends_with('\n') && s.trim().is_empty()) {
                    if let Some(checked) = self.pending_checkbox.take() {
                        // Replace the just-emitted bullet marker with a markdown checkbox
                        if self.text.ends_with("• ") {
                            let new_len = self.text.len() - "• ".len();
                            self.text.truncate(new_len);
                            self.text
                                .push_str(if checked { "- [x] " } else { "- [ ] " });
                        }
                    }
                    self.text.push_str(&s);
                }
                return;
            }
            Token::TagToken(tag) => tag,
            _ => return,
        };
        let name = tag.name.as_ref();
        let open = tag.kind == StartTag;
        if matches!(
            name,
            "head"
                | "script"
                | "style"
                | "object"
                | "iframe"
                | "template"
                | "svg"
                | "noscript"
                | "button"
                | "nav"
                | "select"
                | "textarea"
        ) {
            if open && !tag.self_closing {
                self.hidden.push(name.into());
            } else if !open && self.hidden.last().is_some_and(|n| n == name) {
                self.hidden.pop();
            }
            self.invalid = self.hidden.len() > 64;
            return;
        }
        if !self.hidden.is_empty() {
            return;
        }
        let attr = |key: &str| {
            tag.attrs
                .iter()
                .find(|a| a.name.local.as_ref() == key)
                .map(|a| a.value.as_ref())
        };

        // Table handling
        match name {
            "table" if open => {
                self.flush_inline_code();
                if self.table.is_none() {
                    self.table = Some(TableState::default());
                }
                return;
            }
            "table" => {
                self.flush_table();
                return;
            }
            "tr" if self.table.is_some() => {
                self.flush_inline_code();
                let table = self.table.as_mut().unwrap();
                if !open && !table.current_row.is_empty() {
                    let row = std::mem::take(&mut table.current_row);
                    table.rows.push(row);
                }
                return;
            }
            "td" | "th" if self.table.is_some() => {
                self.flush_inline_code();
                let table = self.table.as_mut().unwrap();
                if open {
                    if table.in_cell {
                        let cell = normalize_cell(&table.current_cell);
                        table.current_row.push((cell, table.cell_is_header));
                        table.current_cell.clear();
                    }
                    table.in_cell = true;
                    table.cell_is_header = name == "th";
                    table.current_cell.clear();
                } else if table.in_cell {
                    let cell = normalize_cell(&table.current_cell);
                    table.current_row.push((cell, table.cell_is_header));
                    table.current_cell.clear();
                    table.in_cell = false;
                }
                return;
            }
            _ => {}
        }

        // Preformatted code blocks
        if name == "pre" {
            if open {
                self.flush_inline_code();
                self.newline();
                self.in_pre = true;
                self.pre_lang = None;
                self.pre_buffer.clear();
            } else if self.in_pre {
                self.flush_pre();
            }
            return;
        }
        if self.in_pre {
            if name == "code" && open && self.pre_lang.is_none() {
                if let Some(class) = attr("class") {
                    for part in class.split_whitespace() {
                        if let Some(lang) = part
                            .strip_prefix("language-")
                            .or_else(|| part.strip_prefix("lang-"))
                        {
                            let clean: String = lang
                                .chars()
                                .filter(|c| {
                                    c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '+' | '#')
                                })
                                .take(24)
                                .collect();
                            if !clean.is_empty() {
                                self.pre_lang = Some(clean);
                                break;
                            }
                        }
                    }
                }
            } else if name == "br" {
                self.pre_buffer.push('\n');
            } else if !open && matches!(name, "div" | "p") && !self.pre_buffer.ends_with('\n') {
                self.pre_buffer.push('\n');
            }
            return;
        }

        match name {
            "code" | "kbd" => {
                if open {
                    self.inline_code_depth += 1;
                    if self.inline_code_depth == 1 {
                        self.inline_code = Some(String::new());
                    }
                } else if self.inline_code_depth > 0 {
                    self.inline_code_depth -= 1;
                    if self.inline_code_depth == 0 {
                        self.flush_inline_code();
                    }
                }
            }
            "img" if open => {
                if let Some(src) = attr("src").map(str::trim).filter(|s| {
                    !s.is_empty()
                        && !s.contains(['\r', '\n'])
                        && (is_safe_url(s) || s.starts_with("data:image/"))
                }) {
                    let alt = attr("alt").unwrap_or("Image").trim();
                    let label = if alt.is_empty() { "Image" } else { alt };
                    self.push_str(&format!("![{label}]({src})"));
                }
            }
            "a" if open => {
                let target_len = if let Some(table) = &self.table {
                    table.current_cell.len()
                } else {
                    self.text.len()
                };
                self.anchors.push((
                    target_len,
                    attr("href").filter(|s| is_safe_url(s)).map(str::to_owned),
                ));
            }
            "a" => {
                self.flush_inline_code();
                if let Some((start, Some(url))) = self.anchors.pop() {
                    let buf = if let Some(table) = self.table.as_mut() {
                        &mut table.current_cell
                    } else {
                        &mut self.text
                    };
                    if buf.len() > start && !buf[start..].contains([']', '\n']) {
                        buf.insert(start, '[');
                        buf.push_str("](");
                        buf.push_str(&url);
                        buf.push(')');
                    }
                }
            }
            "ul" | "ol" => {
                self.newline();
                if open {
                    self.lists.push(
                        (name == "ol")
                            .then(|| attr("start").and_then(|s| s.parse().ok()).unwrap_or(1)),
                    );
                } else {
                    self.lists.pop();
                }
            }
            "li" => {
                self.pending_checkbox = None;
                self.newline();
                if open {
                    self.text
                        .push_str(&"  ".repeat(self.lists.len().saturating_sub(1)));
                    let data_checked = attr("data-checked").or_else(|| attr("aria-checked"));
                    if let Some(state) = data_checked {
                        let checked = state.eq_ignore_ascii_case("true");
                        self.text
                            .push_str(if checked { "- [x] " } else { "- [ ] " });
                    } else if let Some(Some(n)) = self.lists.last_mut() {
                        self.text.push_str(&format!("{n}. "));
                        *n = n.saturating_add(1);
                    } else {
                        self.text.push_str("• ");
                    }
                }
            }
            "input" if open => {
                if attr("type").is_some_and(|t| t.eq_ignore_ascii_case("checkbox")) {
                    let checked = attr("checked").is_some()
                        || attr("aria-checked").is_some_and(|v| v.eq_ignore_ascii_case("true"));
                    if self.text.ends_with("• ") {
                        let new_len = self.text.len() - "• ".len();
                        self.text.truncate(new_len);
                        self.text
                            .push_str(if checked { "- [x] " } else { "- [ ] " });
                    } else {
                        self.pending_checkbox = Some(checked);
                    }
                }
            }
            "blockquote" => {
                if open {
                    if self.blockquote_depth < 8 {
                        self.blockquote_depth += 1;
                    }
                    self.newline();
                } else {
                    self.blockquote_depth = self.blockquote_depth.saturating_sub(1);
                    self.newline();
                    if self.blockquote_depth == 0 && !self.text.ends_with("\n\n") {
                        self.text.push('\n');
                    }
                }
            }
            "hr" if open => {
                self.newline();
                self.push_str("---");
                self.newline();
            }
            "div" | "p" | "section" | "article" => self.newline(),
            "br" => {
                if self.table.is_some() {
                    self.push_str(" ");
                } else if !self.text.is_empty() && !self.text.ends_with('\n') {
                    self.push_str("\u{2028}");
                }
            }
            "strong" | "b" => self.push_str("**"),
            "i" | "em" => self.push_str("*"),
            "s" | "del" | "strike" => self.push_str("~~"),
            "mark" => self.push_str("=="),
            "u" | "ins" => self.push_str("++"),
            "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                self.newline();
                if open {
                    self.push_str(&"#".repeat((name.as_bytes()[1] - b'0') as usize));
                    self.push_str(" ");
                }
            }
            _ => (),
        }
        self.invalid =
            self.lists.len() > 32 || self.anchors.len() > 32 || self.text.len() > 4 * 1024 * 1024;
    }
}

fn normalize_cell(raw: &str) -> String {
    raw.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .replace('|', "\\|")
}

#[derive(Default)]
struct Sink(RefCell<Fragment>);
impl TokenSink for Sink {
    type Handle = ();
    fn process_token(&self, token: Token, _: u64) -> TokenSinkResult<()> {
        self.0.borrow_mut().consume(token);
        TokenSinkResult::Continue
    }
}

pub fn markdown(html: &str) -> Result<String> {
    if html.len() > MAX_HTML_BYTES {
        return Err("Clipboard HTML too large".into());
    }
    let input = BufferQueue::default();
    input.push_back(html.into());
    let tokenizer = Tokenizer::new(Sink::default(), Default::default());
    let _ = tokenizer.feed(&input);
    tokenizer.end();
    let mut result = tokenizer.sink.0.into_inner();
    if result.inline_code.is_some() {
        result.flush_inline_code();
    }
    if result.in_pre {
        result.flush_pre();
    }
    if result.table.is_some() {
        result.flush_table();
    }
    if result.invalid {
        return Err("Clipboard HTML too complex".into());
    }
    Ok(result.text.trim_matches(['\n', '\u{2028}']).to_owned())
}

// MARK: - URL validation & smart link handling

pub fn is_safe_url(raw: &str) -> bool {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 2048 || trimmed.chars().any(char::is_whitespace) {
        return false;
    }
    if link(trimmed) {
        return true;
    }
    trimmed.starts_with("haru-notes://")
        || trimmed.starts_with("haru-tasks://")
        || trimmed.starts_with("haru-journal://")
}

pub fn smart_link_paste(url: &str, selected: &str) -> Option<String> {
    let url = url.trim();
    if !is_safe_url(url) {
        return None;
    }
    let label = selected.trim();
    if label.is_empty()
        || label.contains('\n')
        || label.contains('\r')
        || label.contains('[')
        || label.contains(']')
        || is_safe_url(label)
    {
        return None;
    }
    Some(format!("[{label}]({url})"))
}

// MARK: - Spreadsheet / Tabular interoperability (TSV <-> Markdown Table)

pub fn tabular_to_markdown(raw: &str) -> Option<String> {
    if raw.len() > MAX_TEXT_BYTES || !raw.contains('\t') {
        return None;
    }
    let lines: Vec<&str> = raw
        .lines()
        .map(|l| l.trim_end_matches('\r'))
        .filter(|l| !l.trim().is_empty())
        .collect();
    if lines.len() < 2 {
        return None;
    }
    let rows: Vec<Vec<String>> = lines
        .iter()
        .map(|line| {
            line.split('\t')
                .map(|cell| normalize_cell(cell))
                .collect::<Vec<_>>()
        })
        .collect();
    let cols = rows.iter().map(Vec::len).max().unwrap_or(0);
    if cols < 2 || cols > 64 {
        return None;
    }
    // Require at least half the rows to actually contain tabs to avoid false positives
    let tabbed_rows = rows.iter().filter(|r| r.len() >= 2).count();
    if tabbed_rows * 2 < rows.len() {
        return None;
    }
    let mut out = String::new();
    for (idx, row) in rows.iter().enumerate() {
        out.push('|');
        for col in 0..cols {
            let cell = row.get(col).map(String::as_str).unwrap_or("");
            out.push(' ');
            out.push_str(cell);
            out.push_str(" |");
        }
        if idx + 1 < rows.len() || idx == 0 {
            out.push('\n');
        }
        if idx == 0 {
            out.push('|');
            for _ in 0..cols {
                out.push_str(" --- |");
            }
            out.push('\n');
        }
    }
    Some(out.trim_end_matches('\n').to_owned())
}

pub fn markdown_table_to_tsv(markdown_text: &str) -> Option<String> {
    let lines: Vec<&str> = markdown_text
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    if lines.len() < 2 || !lines.iter().all(|l| l.starts_with('|') && l.ends_with('|')) {
        return None;
    }
    let mut tsv_rows = Vec::new();
    for (idx, line) in lines.iter().enumerate() {
        let inner = &line[1..line.len() - 1];
        let cells: Vec<String> = inner
            .split('|')
            .map(|c| c.trim().replace("\\|", "|").replace('\t', " "))
            .collect();
        if idx == 1
            && cells
                .iter()
                .all(|c| !c.is_empty() && c.chars().all(|ch| matches!(ch, '-' | ':' | ' ')))
        {
            continue;
        }
        tsv_rows.push(cells.join("\t"));
    }
    if tsv_rows.len() < 2 {
        return None;
    }
    Some(tsv_rows.join("\n"))
}

// MARK: - Filename sanitization

pub fn sanitize_filename(raw: &str) -> String {
    let base = raw
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or("Attachment")
        .trim();
    let cleaned: String = base
        .chars()
        .filter(|c| !c.is_control() && !matches!(c, '/' | '\\' | ':' | '\0'))
        .take(120)
        .collect();
    let trimmed = cleaned.trim_matches(['.', ' ']);
    if trimmed.is_empty() {
        "Attachment".to_owned()
    } else {
        trimmed.to_owned()
    }
}

// MARK: - Versioned Haru Structured Transfer Format

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum FragmentKind {
    TaskSelection,
    TaskProject,
    NoteSelection,
    JournalSelection,
    DocumentFragment,
    Checklist,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TransferTask {
    #[serde(default)]
    pub local_id: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub priority: Option<i64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub labels: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task_date: Option<crate::task_date::TaskDate>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub due_date: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub scheduled_date: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub estimate: Option<i64>,
    #[serde(default)]
    pub completed: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recurrence_rule: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub checklist: Vec<TransferChecklistItem>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub children: Vec<TransferTask>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TransferChecklistItem {
    pub title: String,
    #[serde(default)]
    pub completed: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TransferNote {
    #[serde(default)]
    pub local_id: String,
    pub title: String,
    #[serde(default)]
    pub body: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tags: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TransferJournalEntry {
    #[serde(default)]
    pub local_id: String,
    pub title: String,
    #[serde(default)]
    pub body: String,
    // Explicitly excludes location, mood, weather, linked private objects, internal IDs, sync metadata.
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ClipboardFragment {
    pub version: u32,
    pub kind: FragmentKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source_app: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project_name: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tasks: Vec<TransferTask>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub notes: Vec<TransferNote>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub journal_entries: Vec<TransferJournalEntry>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub checklist: Vec<TransferChecklistItem>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub markdown: Option<String>,
}

impl ClipboardFragment {
    pub fn parse_and_validate(raw: &str) -> Result<Self> {
        if raw.len() > MAX_FRAGMENT_BYTES {
            return Err("Clipboard fragment exceeds size limit".into());
        }
        let fragment: Self =
            serde_json::from_str(raw).map_err(|_| "Invalid Haru clipboard fragment".to_owned())?;
        if fragment.version != FRAGMENT_VERSION {
            return Err(format!(
                "Unsupported clipboard fragment version {}",
                fragment.version
            )
            .into());
        }
        let mut count = 0usize;
        for task in &fragment.tasks {
            validate_task_tree(task, 0, &mut count)?;
        }
        count += fragment.notes.len() + fragment.journal_entries.len() + fragment.checklist.len();
        if count > MAX_ITEMS_PER_FRAGMENT {
            return Err("Clipboard fragment exceeds item limit".into());
        }
        Ok(fragment)
    }

    pub fn to_markdown(&self) -> String {
        match self.kind {
            FragmentKind::TaskSelection | FragmentKind::TaskProject => {
                let mut out = String::new();
                if let Some(project) = &self.project_name {
                    if !project.trim().is_empty() {
                        out.push_str("# ");
                        out.push_str(project.trim());
                        out.push_str("\n\n");
                    }
                }
                for task in &self.tasks {
                    render_task_markdown(task, 0, &mut out);
                }
                out.trim_end().to_owned()
            }
            FragmentKind::NoteSelection => self
                .notes
                .iter()
                .map(|n| {
                    if n.title.trim().is_empty() {
                        n.body.clone()
                    } else if n.body.trim().is_empty() {
                        format!("# {}", n.title.trim())
                    } else {
                        format!("# {}\n\n{}", n.title.trim(), n.body.trim())
                    }
                })
                .collect::<Vec<_>>()
                .join("\n\n---\n\n"),
            FragmentKind::JournalSelection => self
                .journal_entries
                .iter()
                .map(|e| {
                    if e.title.trim().is_empty() {
                        e.body.clone()
                    } else if e.body.trim().is_empty() {
                        format!("# {}", e.title.trim())
                    } else {
                        format!("# {}\n\n{}", e.title.trim(), e.body.trim())
                    }
                })
                .collect::<Vec<_>>()
                .join("\n\n---\n\n"),
            FragmentKind::Checklist => self
                .checklist
                .iter()
                .map(|item| {
                    format!(
                        "- [{}] {}",
                        if item.completed { "x" } else { " " },
                        item.title.trim()
                    )
                })
                .collect::<Vec<_>>()
                .join("\n"),
            FragmentKind::DocumentFragment => self.markdown.clone().unwrap_or_default(),
        }
    }
}

fn validate_task_tree(task: &TransferTask, depth: usize, count: &mut usize) -> Result<()> {
    if let Some(date) = task.task_date {
        date.check()?;
    }
    if depth > MAX_NESTING_DEPTH {
        return Err("Clipboard task hierarchy too deeply nested".into());
    }
    *count += 1;
    if *count > MAX_ITEMS_PER_FRAGMENT {
        return Err("Clipboard fragment exceeds item limit".into());
    }
    for child in &task.children {
        validate_task_tree(child, depth + 1, count)?;
    }
    Ok(())
}

fn render_task_markdown(task: &TransferTask, depth: usize, out: &mut String) {
    let indent = "  ".repeat(depth);
    let mark = if task.completed { "x" } else { " " };
    out.push_str(&format!("{indent}- [{mark}] {}\n", task.title.trim()));
    if let Some(desc) = &task.description {
        let trimmed = desc.trim();
        if !trimmed.is_empty() {
            for line in trimmed.lines() {
                out.push_str(&format!("{indent}  {line}\n"));
            }
        }
    }
    for item in &task.checklist {
        let cmark = if item.completed { "x" } else { " " };
        out.push_str(&format!("{indent}  - [{cmark}] {}\n", item.title.trim()));
    }
    for child in &task.children {
        render_task_markdown(child, depth + 1, out);
    }
}

// MARK: - Structured line parsing for bulk task / checklist paste

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PlannedTask {
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub priority: Option<i64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub labels: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task_date: Option<crate::task_date::TaskDate>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub due_date: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub scheduled_date: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub estimate: Option<i64>,
    #[serde(default)]
    pub completed: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recurrence_rule: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub checklist: Vec<TransferChecklistItem>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub children: Vec<PlannedTask>,
}

impl From<&TransferTask> for PlannedTask {
    fn from(t: &TransferTask) -> Self {
        Self {
            title: t.title.trim().to_owned(),
            description: t.description.clone().filter(|s| !s.trim().is_empty()),
            priority: t.priority,
            labels: t.labels.clone(),
            task_date: t.task_date,
            due_date: t.due_date,
            scheduled_date: t.scheduled_date,
            estimate: t.estimate,
            completed: t.completed,
            recurrence_rule: t.recurrence_rule.clone(),
            checklist: t.checklist.clone(),
            children: t.children.iter().map(PlannedTask::from).collect(),
        }
    }
}

fn count_planned_tasks(tasks: &[PlannedTask]) -> usize {
    tasks
        .iter()
        .map(|t| 1 + count_planned_tasks(&t.children))
        .sum()
}

/// Parses plain/markdown lines into a nested hierarchy of tasks, stripping bullet,
/// numbered, and checkbox markers while preserving indentation hierarchy and checked state.
pub fn parse_bulk_tasks(input: &str) -> Vec<PlannedTask> {
    let mut flat: Vec<(usize, PlannedTask)> = Vec::new();
    for raw_line in input.lines() {
        let trimmed_end = raw_line.trim_end();
        if trimmed_end.trim().is_empty() {
            continue;
        }
        let indent = leading_indent(trimmed_end);
        let (completed, title) = strip_list_marker(trimmed_end.trim_start());
        if title.is_empty() {
            continue;
        }
        flat.push((
            indent,
            PlannedTask {
                title,
                description: None,
                priority: None,
                labels: Vec::new(),
                task_date: None,
                due_date: None,
                scheduled_date: None,
                estimate: None,
                completed,
                recurrence_rule: None,
                checklist: Vec::new(),
                children: Vec::new(),
            },
        ));
    }

    // Build nested tree from indentation levels
    let mut roots: Vec<PlannedTask> = Vec::new();
    let mut stack: Vec<(usize, Vec<usize>)> = Vec::new();

    for (indent, task) in flat {
        while let Some((top_indent, _)) = stack.last() {
            if indent <= *top_indent {
                stack.pop();
            } else {
                break;
            }
        }
        if let Some((_, parent_path)) = stack.last().cloned() {
            if parent_path.len() < MAX_NESTING_DEPTH {
                if let Some(parent) = get_task_mut(&mut roots, &parent_path) {
                    let child_idx = parent.children.len();
                    parent.children.push(task);
                    let mut child_path = parent_path;
                    child_path.push(child_idx);
                    stack.push((indent, child_path));
                    continue;
                }
            }
        }
        let root_idx = roots.len();
        roots.push(task);
        stack.push((indent, vec![root_idx]));
    }

    roots
}

fn get_task_mut<'a>(roots: &'a mut [PlannedTask], path: &[usize]) -> Option<&'a mut PlannedTask> {
    let (&first, rest) = path.split_first()?;
    let mut current = roots.get_mut(first)?;
    for &idx in rest {
        current = current.children.get_mut(idx)?;
    }
    Some(current)
}

fn leading_indent(line: &str) -> usize {
    let mut width = 0usize;
    for ch in line.chars() {
        match ch {
            ' ' => width += 1,
            '\t' => width += 2,
            _ => break,
        }
    }
    width
}

fn strip_list_marker(s: &str) -> (bool, String) {
    let mut rest = s.trim();
    let mut completed = false;

    // Strip leading bullet or numbered list prefix
    for prefix in ["- ", "* ", "+ ", "• ", "◦ ", "▪ ", "▸ ", "– ", "— "] {
        if let Some(after) = rest.strip_prefix(prefix) {
            rest = after.trim_start();
            break;
        }
    }
    // Check numbered prefix like "1. " or "2) "
    if let Some(pos) = rest.find(|c: char| !c.is_ascii_digit()) {
        if pos > 0 {
            let after_digits = &rest[pos..];
            if let Some(after) = after_digits
                .strip_prefix(". ")
                .or_else(|| after_digits.strip_prefix(") "))
            {
                rest = after.trim_start();
            }
        }
    }
    // Strip markdown checkbox prefix
    if let Some(after) = rest
        .strip_prefix("[x] ")
        .or_else(|| rest.strip_prefix("[X] "))
        .or_else(|| rest.strip_prefix("☑ "))
        .or_else(|| rest.strip_prefix("✅ "))
    {
        completed = true;
        rest = after.trim_start();
    } else if let Some(after) = rest
        .strip_prefix("[ ] ")
        .or_else(|| rest.strip_prefix("☐ "))
    {
        rest = after.trim_start();
    }

    (completed, rest.trim().to_owned())
}

// MARK: - Destination-Aware Paste Planner

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum PasteDestination {
    RichText,
    PlainText,
    CodeBlock,
    TableCell,
    TaskTitle,
    TaskList,
    Checklist,
    NoteCollection,
    JournalTimeline,
    AttachmentCollection,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "kebab-case")]
pub enum PasteMode {
    #[default]
    Automatic,
    MatchStyle,
    Markdown,
    PlainText,
    Link,
    Attachment,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct PastePlanRequest {
    pub destination: Option<PasteDestination>,
    #[serde(default)]
    pub mode: PasteMode,
    #[serde(default)]
    pub haru_fragment: Option<String>,
    #[serde(default)]
    pub html: Option<String>,
    #[serde(default)]
    pub markdown: Option<String>,
    #[serde(default)]
    pub plain_text: Option<String>,
    #[serde(default)]
    pub tabular_text: Option<String>,
    #[serde(default)]
    pub uri: Option<String>,
    #[serde(default)]
    pub selected_text: Option<String>,
    #[serde(default)]
    pub attachment_count: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "action", rename_all = "kebab-case")]
pub enum PastePlan {
    InsertText {
        text: String,
        source_format: String,
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        alternatives: Vec<String>,
    },
    SplitTitleAndNotes {
        title: String,
        notes: String,
    },
    CreateTasks {
        tasks: Vec<PlannedTask>,
        total_count: usize,
        needs_confirmation: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        project_name: Option<String>,
    },
    CreateChecklistItems {
        items: Vec<TransferChecklistItem>,
    },
    CreateNotes {
        notes: Vec<TransferNote>,
    },
    CreateJournalEntry {
        title: String,
        body: String,
    },
    ImportAttachments {
        count: usize,
    },
}

pub fn plan_paste(req: &PastePlanRequest) -> Result<PastePlan> {
    if let Some(plain) = &req.plain_text {
        if plain.len() > MAX_TEXT_BYTES {
            return Err("Clipboard text exceeds 10 MiB limit".into());
        }
    }
    let destination = req
        .destination
        .clone()
        .unwrap_or(PasteDestination::RichText);

    // Explicit attachment destination or attachment-only clipboard
    if matches!(req.mode, PasteMode::Attachment)
        || (matches!(destination, PasteDestination::AttachmentCollection)
            && req.attachment_count > 0)
    {
        return Ok(PastePlan::ImportAttachments {
            count: req.attachment_count.max(1),
        });
    }

    // Parse Haru fragment if present and valid (fall back cleanly if invalid)
    let fragment = req
        .haru_fragment
        .as_deref()
        .and_then(|raw| ClipboardFragment::parse_and_validate(raw).ok());

    // Plain-text / Code-block / Search / MatchStyle destinations always prefer literal plain text
    if matches!(req.mode, PasteMode::PlainText | PasteMode::MatchStyle)
        || matches!(
            destination,
            PasteDestination::PlainText | PasteDestination::CodeBlock
        )
    {
        let text = req
            .plain_text
            .clone()
            .or_else(|| req.markdown.clone())
            .or_else(|| fragment.as_ref().map(ClipboardFragment::to_markdown))
            .or_else(|| req.uri.clone())
            .unwrap_or_default();
        return Ok(PastePlan::InsertText {
            text,
            source_format: "plain-text".into(),
            alternatives: Vec::new(),
        });
    }

    match destination {
        PasteDestination::TaskList => plan_task_list_paste(req, fragment.as_ref()),
        PasteDestination::Checklist => plan_checklist_paste(req, fragment.as_ref()),
        PasteDestination::TaskTitle => plan_task_title_paste(req, fragment.as_ref()),
        PasteDestination::NoteCollection => plan_note_collection_paste(req, fragment.as_ref()),
        PasteDestination::JournalTimeline => plan_journal_timeline_paste(req, fragment.as_ref()),
        PasteDestination::TableCell => {
            let text = req
                .plain_text
                .clone()
                .map(|s| normalize_cell(&s))
                .unwrap_or_default();
            Ok(PastePlan::InsertText {
                text,
                source_format: "table-cell".into(),
                alternatives: Vec::new(),
            })
        }
        PasteDestination::RichText | PasteDestination::AttachmentCollection => {
            plan_rich_text_paste(req, fragment.as_ref())
        }
        PasteDestination::PlainText | PasteDestination::CodeBlock => unreachable!(),
    }
}

fn plan_task_list_paste(
    req: &PastePlanRequest,
    fragment: Option<&ClipboardFragment>,
) -> Result<PastePlan> {
    if let Some(frag) = fragment {
        let tasks: Vec<PlannedTask> = match frag.kind {
            FragmentKind::TaskSelection | FragmentKind::TaskProject => {
                frag.tasks.iter().map(PlannedTask::from).collect()
            }
            FragmentKind::Checklist => frag
                .checklist
                .iter()
                .map(|item| PlannedTask {
                    title: item.title.trim().to_owned(),
                    description: None,
                    priority: None,
                    labels: Vec::new(),
                    task_date: None,
                    due_date: None,
                    scheduled_date: None,
                    estimate: None,
                    completed: item.completed,
                    recurrence_rule: None,
                    checklist: Vec::new(),
                    children: Vec::new(),
                })
                .collect(),
            FragmentKind::NoteSelection => frag
                .notes
                .iter()
                .map(|note| PlannedTask {
                    title: if note.title.trim().is_empty() {
                        first_line_title(&note.body)
                    } else {
                        note.title.trim().to_owned()
                    },
                    description: Some(note.body.clone()).filter(|s| !s.trim().is_empty()),
                    priority: None,
                    labels: note.tags.clone(),
                    task_date: None,
                    due_date: None,
                    scheduled_date: None,
                    estimate: None,
                    completed: false,
                    recurrence_rule: None,
                    checklist: Vec::new(),
                    children: Vec::new(),
                })
                .collect(),
            FragmentKind::JournalSelection => frag
                .journal_entries
                .iter()
                .map(|entry| PlannedTask {
                    title: if entry.title.trim().is_empty() {
                        first_line_title(&entry.body)
                    } else {
                        entry.title.trim().to_owned()
                    },
                    description: Some(entry.body.clone()).filter(|s| !s.trim().is_empty()),
                    priority: None,
                    labels: Vec::new(),
                    task_date: None,
                    due_date: None,
                    scheduled_date: None,
                    estimate: None,
                    completed: false,
                    recurrence_rule: None,
                    checklist: Vec::new(),
                    children: Vec::new(),
                })
                .collect(),
            FragmentKind::DocumentFragment => {
                parse_bulk_tasks(frag.markdown.as_deref().unwrap_or_default())
            }
        };
        let total = count_planned_tasks(&tasks);
        if total > 0 {
            return Ok(PastePlan::CreateTasks {
                tasks,
                total_count: total,
                needs_confirmation: total > MAX_TASK_BULK_CONFIRM_THRESHOLD,
                project_name: frag.project_name.clone(),
            });
        }
    }

    let source = req
        .markdown
        .clone()
        .or_else(|| req.html.as_deref().and_then(|h| markdown(h).ok()))
        .or_else(|| req.plain_text.clone())
        .or_else(|| req.uri.clone())
        .unwrap_or_default();
    let tasks = parse_bulk_tasks(&source);
    let total = count_planned_tasks(&tasks);
    Ok(PastePlan::CreateTasks {
        tasks,
        total_count: total,
        needs_confirmation: total > MAX_TASK_BULK_CONFIRM_THRESHOLD,
        project_name: None,
    })
}

fn plan_checklist_paste(
    req: &PastePlanRequest,
    fragment: Option<&ClipboardFragment>,
) -> Result<PastePlan> {
    if let Some(frag) = fragment {
        if !frag.checklist.is_empty() {
            return Ok(PastePlan::CreateChecklistItems {
                items: frag.checklist.clone(),
            });
        }
        if !frag.tasks.is_empty() {
            let items = frag
                .tasks
                .iter()
                .map(|t| TransferChecklistItem {
                    title: t.title.trim().to_owned(),
                    completed: t.completed,
                })
                .collect();
            return Ok(PastePlan::CreateChecklistItems { items });
        }
    }
    let source = req
        .markdown
        .clone()
        .or_else(|| req.html.as_deref().and_then(|h| markdown(h).ok()))
        .or_else(|| req.plain_text.clone())
        .unwrap_or_default();
    let items: Vec<TransferChecklistItem> = source
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .map(|line| {
            let (completed, title) = strip_list_marker(line);
            TransferChecklistItem { title, completed }
        })
        .filter(|i| !i.title.is_empty())
        .collect();
    Ok(PastePlan::CreateChecklistItems { items })
}

fn plan_task_title_paste(
    req: &PastePlanRequest,
    fragment: Option<&ClipboardFragment>,
) -> Result<PastePlan> {
    let raw = req
        .plain_text
        .clone()
        .or_else(|| req.markdown.clone())
        .or_else(|| fragment.map(ClipboardFragment::to_markdown))
        .unwrap_or_default();
    let lines: Vec<&str> = raw
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    if lines.len() >= 2 {
        let (_, title) = strip_list_marker(lines[0]);
        let notes = lines[1..].join("\n");
        return Ok(PastePlan::SplitTitleAndNotes { title, notes });
    }
    let title = lines
        .first()
        .map(|l| strip_list_marker(l).1)
        .unwrap_or_default();
    Ok(PastePlan::InsertText {
        text: title,
        source_format: "task-title".into(),
        alternatives: Vec::new(),
    })
}

fn plan_note_collection_paste(
    req: &PastePlanRequest,
    fragment: Option<&ClipboardFragment>,
) -> Result<PastePlan> {
    if let Some(frag) = fragment {
        match frag.kind {
            FragmentKind::NoteSelection if !frag.notes.is_empty() => {
                return Ok(PastePlan::CreateNotes {
                    notes: frag.notes.clone(),
                });
            }
            FragmentKind::JournalSelection if !frag.journal_entries.is_empty() => {
                let notes = frag
                    .journal_entries
                    .iter()
                    .map(|e| TransferNote {
                        local_id: e.local_id.clone(),
                        title: e.title.clone(),
                        body: e.body.clone(),
                        tags: Vec::new(),
                    })
                    .collect();
                return Ok(PastePlan::CreateNotes { notes });
            }
            FragmentKind::TaskSelection | FragmentKind::TaskProject if !frag.tasks.is_empty() => {
                let body = frag.to_markdown();
                let title = frag
                    .project_name
                    .clone()
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or_else(|| frag.tasks[0].title.clone());
                return Ok(PastePlan::CreateNotes {
                    notes: vec![TransferNote {
                        local_id: String::new(),
                        title,
                        body,
                        tags: Vec::new(),
                    }],
                });
            }
            _ => {}
        }
    }
    let body = best_rich_text(req, fragment)?;
    let title = first_line_title(&body);
    Ok(PastePlan::CreateNotes {
        notes: vec![TransferNote {
            local_id: String::new(),
            title,
            body,
            tags: Vec::new(),
        }],
    })
}

fn plan_journal_timeline_paste(
    req: &PastePlanRequest,
    fragment: Option<&ClipboardFragment>,
) -> Result<PastePlan> {
    if let Some(frag) = fragment {
        if let Some(entry) = frag.journal_entries.first() {
            return Ok(PastePlan::CreateJournalEntry {
                title: entry.title.clone(),
                body: entry.body.clone(),
            });
        }
        let body = frag.to_markdown();
        let title = first_line_title(&body);
        return Ok(PastePlan::CreateJournalEntry { title, body });
    }
    let body = best_rich_text(req, fragment)?;
    let title = first_line_title(&body);
    Ok(PastePlan::CreateJournalEntry { title, body })
}

fn plan_rich_text_paste(
    req: &PastePlanRequest,
    fragment: Option<&ClipboardFragment>,
) -> Result<PastePlan> {
    // Smart URL paste over selected ordinary text
    if let Some(selected) = req.selected_text.as_deref() {
        let candidate_url = req
            .uri
            .as_deref()
            .or_else(|| req.plain_text.as_deref().map(str::trim));
        if let Some(url) = candidate_url {
            if let Some(linked) = smart_link_paste(url, selected) {
                return Ok(PastePlan::InsertText {
                    text: linked,
                    source_format: "smart-link".into(),
                    alternatives: vec!["plain-text".into()],
                });
            }
        }
    }

    if let Some(frag) = fragment {
        return Ok(PastePlan::InsertText {
            text: frag.to_markdown(),
            source_format: "haru-fragment".into(),
            alternatives: vec!["plain-text".into()],
        });
    }

    if let Some(md) = &req.markdown {
        if !md.is_empty() {
            return Ok(PastePlan::InsertText {
                text: md.clone(),
                source_format: "markdown".into(),
                alternatives: vec!["plain-text".into()],
            });
        }
    }

    if let Some(html) = &req.html {
        if let Ok(converted) = markdown(html) {
            if !converted.is_empty() {
                return Ok(PastePlan::InsertText {
                    text: converted,
                    source_format: "html".into(),
                    alternatives: vec!["plain-text".into()],
                });
            }
        }
    }

    // Fall back to a spreadsheet only after richer representations fail.
    if let Some(tsv) = req.tabular_text.as_deref().or(req.plain_text.as_deref()) {
        if let Some(table) = tabular_to_markdown(tsv) {
            return Ok(PastePlan::InsertText {
                text: table,
                source_format: "tabular-tsv".into(),
                alternatives: vec!["plain-text".into()],
            });
        }
    }

    if let Some(plain) = &req.plain_text {
        let mut alternatives = Vec::new();
        if is_safe_url(plain.trim()) {
            alternatives.push("link".into());
            alternatives.push("plain-text".into());
        }
        return Ok(PastePlan::InsertText {
            text: plain.clone(),
            source_format: "plain-text".into(),
            alternatives,
        });
    }

    if let Some(uri) = &req.uri {
        if is_safe_url(uri) {
            return Ok(PastePlan::InsertText {
                text: uri.trim().to_owned(),
                source_format: "uri".into(),
                alternatives: vec!["plain-text".into()],
            });
        }
    }

    if req.attachment_count > 0 {
        return Ok(PastePlan::ImportAttachments {
            count: req.attachment_count,
        });
    }

    Ok(PastePlan::InsertText {
        text: String::new(),
        source_format: "empty".into(),
        alternatives: Vec::new(),
    })
}

fn best_rich_text(req: &PastePlanRequest, fragment: Option<&ClipboardFragment>) -> Result<String> {
    if let Some(frag) = fragment {
        return Ok(frag.to_markdown());
    }
    if let Some(md) = &req.markdown {
        if !md.is_empty() {
            return Ok(md.clone());
        }
    }
    if let Some(html) = &req.html {
        if let Ok(converted) = markdown(html) {
            if !converted.is_empty() {
                return Ok(converted);
            }
        }
    }
    Ok(req
        .plain_text
        .clone()
        .or_else(|| req.uri.clone())
        .unwrap_or_default())
}

fn first_line_title(body: &str) -> String {
    body.lines()
        .map(str::trim)
        .find(|l| !l.is_empty())
        .map(|l| l.trim_start_matches('#').trim())
        .map(|l| strip_list_marker(l).1)
        .unwrap_or_default()
        .chars()
        .take(120)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clipboard_preserves_structure_and_rejects_unsafe_targets() {
        let html = r#"<head>ignore</head><h2>한글 &amp; 🌱</h2><ol start="4"><li><strong>one</strong><ul><li>nested</li></ul></li><li><a href="https://example.org">둘</a></li></ol><script>ignore</script><a href="javascript:x">text</a>"#;
        assert_eq!(
            markdown(html).unwrap(),
            "## 한글 & 🌱\n4. **one**\n  • nested\n5. [둘](https://example.org)\ntext"
        );
        assert!(markdown(&"<ol>".repeat(33)).is_err());
    }

    #[test]
    fn html_tables_code_blocks_checklists_and_blockquotes() {
        let html = r#"<table><thead><tr><th>Milestone</th><th>Status</th></tr></thead><tbody><tr><td>Prototype</td><td>Done</td></tr></tbody></table><pre><code class="language-swift">let x = 1
let y = 2</code></pre><ul><li><input type="checkbox" checked>Ship</li><li><input type="checkbox">Verify</li></ul><blockquote><p>Quoted line</p></blockquote>"#;
        let out = markdown(html).unwrap();
        assert!(
            out.contains("| Milestone | Status |\n| --- | --- |\n| Prototype | Done |"),
            "{out}"
        );
        assert!(out.contains("```swift\nlet x = 1\nlet y = 2\n```"), "{out}");
        assert!(out.contains("- [x] Ship\n- [ ] Verify"), "{out}");
        assert!(out.contains("> Quoted line"), "{out}");
    }

    #[test]
    fn tsv_and_markdown_table_round_trip() {
        let tsv = "Milestone\tOwner\tStatus\nPrototype\tIan\tDone\nTesting\tIan\tPending";
        let md = tabular_to_markdown(tsv).unwrap();
        assert_eq!(
            md,
            "| Milestone | Owner | Status |\n| --- | --- | --- |\n| Prototype | Ian | Done |\n| Testing | Ian | Pending |"
        );
        assert_eq!(markdown_table_to_tsv(&md).unwrap(), tsv);
    }

    #[test]
    fn smart_link_paste_wraps_selected_text_and_rejects_unsafe_urls() {
        assert_eq!(
            smart_link_paste("https://example.com/docs", "Documentation").as_deref(),
            Some("[Documentation](https://example.com/docs)")
        );
        assert_eq!(
            smart_link_paste("haru-notes://note/abc", "Research").as_deref(),
            Some("[Research](haru-notes://note/abc)")
        );
        assert!(smart_link_paste("javascript:alert(1)", "Click").is_none());
        assert!(smart_link_paste("https://example.com", "https://other.com").is_none());
    }

    #[test]
    fn things_style_context_sensitive_task_paste_and_100_task_threshold() {
        let list_text = "- Buy groceries\n  - Milk\n- [x] Pay bill\n3. Organize docs";
        let plan = plan_paste(&PastePlanRequest {
            destination: Some(PasteDestination::TaskList),
            plain_text: Some(list_text.into()),
            ..Default::default()
        })
        .unwrap();
        match plan {
            PastePlan::CreateTasks {
                tasks,
                total_count,
                needs_confirmation,
                ..
            } => {
                assert_eq!(total_count, 4);
                assert!(!needs_confirmation);
                assert_eq!(tasks.len(), 3);
                assert_eq!(tasks[0].title, "Buy groceries");
                assert_eq!(tasks[0].children[0].title, "Milk");
                assert!(tasks[1].completed);
                assert_eq!(tasks[2].title, "Organize docs");
            }
            other => panic!("Unexpected plan: {other:?}"),
        }

        // Same text pasted into task title splits first line into title and rest into notes
        let title_plan = plan_paste(&PastePlanRequest {
            destination: Some(PasteDestination::TaskTitle),
            plain_text: Some("Buy groceries\nClean kitchen\nOrganize docs".into()),
            ..Default::default()
        })
        .unwrap();
        assert_eq!(
            title_plan,
            PastePlan::SplitTitleAndNotes {
                title: "Buy groceries".into(),
                notes: "Clean kitchen\nOrganize docs".into(),
            }
        );

        // 101 tasks triggers confirmation threshold
        let big = (1..=101)
            .map(|i| format!("- Task {i}"))
            .collect::<Vec<_>>()
            .join("\n");
        let big_plan = plan_paste(&PastePlanRequest {
            destination: Some(PasteDestination::TaskList),
            plain_text: Some(big),
            ..Default::default()
        })
        .unwrap();
        match big_plan {
            PastePlan::CreateTasks {
                total_count,
                needs_confirmation,
                ..
            } => {
                assert_eq!(total_count, 101);
                assert!(needs_confirmation);
            }
            other => panic!("Unexpected plan: {other:?}"),
        }
    }

    #[test]
    fn cross_app_haru_fragment_conversions_and_validation() {
        let frag = ClipboardFragment {
            version: FRAGMENT_VERSION,
            kind: FragmentKind::TaskSelection,
            source_app: Some("tasks".into()),
            project_name: Some("Release".into()),
            tasks: vec![TransferTask {
                local_id: "t1".into(),
                title: "Verify builds".into(),
                description: Some("macOS and iOS".into()),
                priority: Some(1),
                labels: vec!["release".into()],
                task_date: None,
                due_date: None,
                scheduled_date: None,
                estimate: Some(30),
                completed: false,
                recurrence_rule: None,
                checklist: vec![TransferChecklistItem {
                    title: "Run tests".into(),
                    completed: true,
                }],
                children: vec![],
            }],
            notes: vec![],
            journal_entries: vec![],
            checklist: vec![],
            markdown: None,
        };
        let encoded = serde_json::to_string(&frag).unwrap();
        // Pasting tasks into Notes editor produces structured checklist Markdown
        let note_plan = plan_paste(&PastePlanRequest {
            destination: Some(PasteDestination::RichText),
            haru_fragment: Some(encoded.clone()),
            ..Default::default()
        })
        .unwrap();
        match note_plan {
            PastePlan::InsertText {
                text,
                source_format,
                ..
            } => {
                assert_eq!(source_format, "haru-fragment");
                assert!(text.contains("# Release"));
                assert!(text.contains("- [ ] Verify builds"));
                assert!(text.contains("- [x] Run tests"));
            }
            other => panic!("Unexpected plan: {other:?}"),
        }

        // Forged unsupported version is rejected
        assert!(
            ClipboardFragment::parse_and_validate(r#"{"version":99,"kind":"task-selection"}"#)
                .is_err()
        );
        // Filename sanitization
        assert_eq!(sanitize_filename("../../etc/passwd"), "passwd");
        assert_eq!(sanitize_filename("   ...  "), "Attachment");
    }

    #[test]
    fn chatgpt_and_web_html_prevent_monospace_leakage_and_preserve_structure() {
        // ChatGPT-style HTML with headings, table, Copy code button, embedded triple backticks,
        // inline code containing backticks, unclosed inline code, <br> soft break, and Korean prose.
        let html = r#"
            <h1>Consolidated planning</h1>
            <p>First paragraph with <code>Actionable = unfinished</code> and <code>a `b` c</code>.</p>
            <p>Line one<br>Line two</p>
            <table>
              <thead><tr><th>Concept</th><th>Haru implementation</th></tr></thead>
              <tbody>
                <tr><td>Anytime</td><td>Filter for active tasks</td></tr>
                <tr><td>Tomorrow</td><td>Date shortcut</td></tr>
              </tbody>
            </table>
            <pre><button>Copy code</button><code class="language-markdown">```swift
let a = 1
```</code></pre>
            <p>Ordinary prose after code block must stay proportional. 한글 테스트 🎉</p>
        "#;
        let md = markdown(html).unwrap();
        assert!(!md.contains("Copy code"), "UI button chrome leaked: {md}");
        assert!(md.contains("# Consolidated planning"), "{md}");
        assert!(
            md.contains("Line one\u{2028}Line two"),
            "Soft line break lost: {md}"
        );
        assert!(
            md.contains("````markdown\n```swift\nlet a = 1\n```\n````"),
            "Fence did not escape nested backticks: {md}"
        );
        assert!(md.contains("| Concept | Haru implementation |\n| --- | --- |\n| Anytime | Filter for active tasks |\n| Tomorrow | Date shortcut |"), "{md}");
        assert!(
            md.contains("``a `b` c``"),
            "Inline code backticks not escaped: {md}"
        );

        // Feed the normalized markdown into Haru's rich document importer and verify NO monospace leaks
        // into the paragraph after the code block.
        let imported = crate::rich::input(&md, &[]);
        let body = imported["body"].as_str().unwrap();
        let runs: Vec<crate::rich::Run> =
            serde_json::from_value(imported["richRuns"].clone()).unwrap();
        let prose = "Ordinary prose after code block must stay proportional.";
        let prose_byte = body.find(prose).expect("trailing prose missing");
        let prose_utf16 = body[..prose_byte].encode_utf16().count();
        let prose_end = prose_utf16 + prose.encode_utf16().count();
        for run in &runs {
            if run.kind == "fence" || run.kind == "code" {
                let run_end = run.start + run.length;
                assert!(
                    run_end <= prose_utf16 || run.start >= prose_end,
                    "Monospace run {:?} contaminated trailing prose [{prose_utf16}..{prose_end}]",
                    run
                );
            }
        }
        assert!(
            runs.iter().any(|r| r.kind == "tableHeader"),
            "Missing tableHeader run"
        );
        assert!(
            runs.iter().any(|r| r.kind == "tableRow"),
            "Missing tableRow run"
        );
        assert!(
            runs.iter().any(|r| r.kind == "heading" && r.value == "1"),
            "Missing H1 run"
        );
    }

    #[test]
    fn unclosed_code_and_pre_tags_never_contaminate_rest_of_document() {
        let html = r#"<p>Before <code>unclosed inline</p><p>After paragraph</p>"#;
        let md = markdown(html).unwrap();
        let imported = crate::rich::input(&md, &[]);
        let body = imported["body"].as_str().unwrap();
        let runs: Vec<crate::rich::Run> =
            serde_json::from_value(imported["richRuns"].clone()).unwrap();
        let after_byte = body.find("After paragraph").unwrap();
        let after_utf16 = body[..after_byte].encode_utf16().count();
        assert!(
            runs.iter()
                .filter(|r| r.kind == "code" || r.kind == "fence")
                .all(|r| r.start + r.length <= after_utf16),
            "Unclosed <code> leaked into next paragraph: {runs:?}"
        );
    }

    #[test]
    fn html_table_followed_by_paragraphs_preserves_blank_line_and_does_not_swallow() {
        let html = r#"
            <table>
              <thead><tr><th>Concept</th><th>Implementation</th></tr></thead>
              <tbody>
                <tr><td>Upcoming</td><td>Future planning</td></tr>
              </tbody>
            </table>
            <p>Note that Anytime and Unscheduled are not technically identical.</p>
            <p>Nevertheless, both can be expressed through filters.</p>
        "#;
        let md = markdown(html).unwrap();
        assert!(
            md.contains("| Upcoming | Future planning |\n\nNote that Anytime"),
            "Expected blank line after GFM table, got:\n{md}"
        );
        let imported = crate::rich::input(&md, &[]);
        let body = imported["body"].as_str().unwrap();
        let runs: Vec<crate::rich::Run> =
            serde_json::from_value(imported["richRuns"].clone()).unwrap();
        let note_byte = body
            .find("Note that Anytime")
            .expect("following paragraph missing");
        let note_utf16 = body[..note_byte].encode_utf16().count();
        for run in &runs {
            if matches!(run.kind.as_str(), "tableHeader" | "tableRow") {
                assert!(
                    run.start + run.length <= note_utf16,
                    "Table run {:?} swallowed following paragraph starting at {note_utf16}",
                    run
                );
            }
        }
    }
}
