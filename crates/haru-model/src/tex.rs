//! Paste-local, bounded TeX substitution. No TeX interpreter or external I/O.
use crate::Result;
use std::collections::HashMap;
const LIMIT: usize = 65536;

fn unfence(s: &str) -> Option<&str> {
    let (info, body) = s.split_once('\n')?;
    let marker = if info.starts_with("```") {
        "```"
    } else {
        "~~~"
    };
    if !matches!(info.strip_prefix(marker)?.trim(), "tikz" | "latex" | "tex") {
        return None;
    }
    let content = body.strip_suffix(marker)?;
    (!content.contains(marker)).then(|| content.trim())
}

pub fn standalone(source: &str) -> Option<std::ops::Range<usize>> {
    if source.len() > LIMIT || source.contains('\u{fffc}') {
        return None;
    }
    let s = source.trim();
    if !s.starts_with(['\\', '`', '~', '%']) {
        return None;
    }
    let start = source.len() - source.trim_start().len();
    let trimmed = s
        .lines()
        .map(str::trim)
        .find(|line| !line.starts_with('%') && !line.is_empty())?;
    let first = trimmed
        .strip_prefix('\\')
        .unwrap_or("")
        .split(|c: char| !c.is_ascii_alphabetic())
        .next()?;
    let picture = [
        "tikzpicture",
        "tikzcd",
        "circuitikz",
        "axis",
        "semilogxaxis",
        "semilogyaxis",
        "loglogaxis",
    ]
    .iter()
    .any(|env| {
        let begin = format!(r"\begin{{{env}}}");
        let end = format!(r"\end{{{env}}}");
        s.contains(&begin)
            && s.rsplit_once(&end).is_some_and(|(_, rest)| {
                rest.lines().map(str::trim).all(|line| {
                    line.is_empty() || line.starts_with('%') || line == r"\end{document}"
                })
            })
    });
    if picture
        || (matches!(
            first,
            "draw" | "fill" | "filldraw" | "node" | "coordinate" | "path" | "foreach"
        ) && s.ends_with(';'))
        || matches!(
            first,
            "tikz"
                | "newcommand"
                | "renewcommand"
                | "providecommand"
                | "def"
                | "DeclareMathOperator"
        )
        || unfence(s).is_some()
    {
        Some(start..start + s.len())
    } else {
        None
    }
}

struct Cursor<'a>(&'a str);
impl<'a> Cursor<'a> {
    fn space(&mut self) {
        self.0 = self.0.trim_start()
    }
    fn bump(&mut self) -> Result<char> {
        let c = self.0.chars().next().ok_or("Incomplete TeX")?;
        self.0 = &self.0[c.len_utf8()..];
        Ok(c)
    }
    fn eat(&mut self, prefix: &str) -> bool {
        if let Some(s) = self.0.strip_prefix(prefix) {
            self.0 = s;
            true
        } else {
            false
        }
    }
    fn control(&mut self) -> Result<&'a str> {
        let text = self.0;
        if !self.eat("\\") {
            return Err("Expected control sequence".into());
        }
        let n = self.0.bytes().take_while(u8::is_ascii_alphabetic).count();
        if n == 0 {
            self.bump()?;
        } else {
            self.0 = &self.0[n..]
        }
        Ok(&text[..text.len() - self.0.len()])
    }
    fn group(&mut self, start: char, end: char) -> Result<&'a str> {
        self.space();
        if self.bump()? != start {
            return Err("Missing TeX argument".into());
        }
        let text = self.0;
        let mut depth = 1;
        while depth > 0 {
            let c = self.bump()?;
            if c == '\\' {
                self.bump()?;
            } else if c == start {
                depth += 1
            } else if c == end {
                depth -= 1
            } else if start == '[' && c == '{' {
                self.0 = &text[text.len() - self.0.len() - 1..];
                self.group('{', '}')?;
            }
        }
        Ok(&text[..text.len() - self.0.len() - 1])
    }
    fn optional(&mut self) -> Result<Option<&'a str>> {
        self.space();
        if self.0.starts_with('[') {
            Ok(Some(self.group('[', ']')?))
        } else {
            Ok(None)
        }
    }
    fn argument(&mut self) -> Result<&'a str> {
        self.space();
        if self.0.starts_with('{') {
            self.group('{', '}')
        } else if self.0.starts_with('\\') {
            self.control()
        } else {
            let s = self.0;
            let n = self.bump()?.len_utf8();
            Ok(&s[..n])
        }
    }
}

#[derive(Clone)]
struct Definition {
    args: usize,
    default: Option<String>,
    body: String,
}
#[derive(Default)]
struct Context {
    defs: HashMap<String, Definition>,
    calls: usize,
    work: usize,
}
impl Context {
    fn define(&mut self, kind: &str, c: &mut Cursor) -> Result<()> {
        if self.defs.len() >= 128 {
            return Err("Too many macros".into());
        }
        c.eat("*");
        let key = c.argument()?.trim();
        if !key.starts_with('\\') || key.len() < 2 || key.len() > 128 {
            return Err("Invalid TeX name".into());
        }
        let mut args = 0;
        let mut default = None;
        if kind == r"\def" {
            c.space();
            while c.eat("#") {
                args += 1;
                if c.bump()?.to_digit(10) != Some(args as u32) {
                    return Err("Invalid parameter".into());
                }
            }
        } else if let Some(n) = c.optional()? {
            args = n.parse().map_err(|_| "Invalid parameter count")?;
            if args > 0 {
                default = c.optional()?.map(str::to_string)
            }
        }
        if args > 9 {
            return Err("Too many arguments".into());
        }
        let mut body = c.group('{', '}')?.to_string();
        if kind == r"\DeclareMathOperator" {
            body = format!("\\operatorname{{{body}}}")
        }
        if kind != r"\providecommand" || !self.defs.contains_key(key) {
            self.defs.insert(
                key.into(),
                Definition {
                    args,
                    default,
                    body,
                },
            );
        }
        c.space();
        Ok(())
    }
    // TikZ's common single-variable list and integer-range loops. Charge each
    // iteration to the same work budget as macros, including empty bodies.
    fn foreach(&mut self, c: &mut Cursor, depth: u8, out: &mut String) -> Result<()> {
        c.space();
        let key = c.control()?;
        c.space();
        if !c.eat("in") || key.len() > 128 {
            return Err("Unsupported loop".into());
        }
        let list = c.group('{', '}')?;
        let items: Vec<_> = list.split(',').map(str::trim).collect();
        if items.len() > 256 {
            return Err("Loop too long".into());
        }
        let values: Vec<String> = if let [a, "...", b] = items.as_slice() {
            let a = a.parse::<i32>().map_err(|_| "Bad range")?;
            let b = b.parse::<i32>().map_err(|_| "Bad range")?;
            if a.abs_diff(b) >= 256 {
                return Err("Loop too long".into());
            }
            let mut values: Vec<_> = (a.min(b)..=a.max(b)).map(|n| n.to_string()).collect();
            if a > b {
                values.reverse();
            }
            values
        } else {
            items.into_iter().map(str::to_owned).collect()
        };
        c.space();
        let body = if c.0.starts_with('{') {
            c.group('{', '}')?
        } else {
            let n = c.0.find(';').ok_or("Incomplete loop")? + 1;
            let (body, tail) = c.0.split_at(n);
            c.0 = tail;
            body
        };
        let previous = self.defs.remove(key);
        for value in values {
            self.work += 64;
            self.defs.insert(
                key.into(),
                Definition {
                    args: 0,
                    default: None,
                    body: value,
                },
            );
            self.run(body, depth + 1, out)?;
        }
        self.defs.remove(key);
        if let Some(old) = previous {
            self.defs.insert(key.into(), old);
        }
        Ok(())
    }
    fn run(&mut self, input: &str, depth: u8, out: &mut String) -> Result<()> {
        self.work += input.len();
        if depth > 32 || self.work > LIMIT * 8 {
            return Err("TeX expansion limit".into());
        }
        let mut c = Cursor(input);
        while !c.0.is_empty() {
            if out.len() >= LIMIT {
                return Err("TeX output too long".into());
            }
            if c.eat("%") {
                c.0 = c.0.split_once('\n').map(|(_, s)| s).unwrap_or("");
                continue;
            }
            if !c.0.starts_with('\\') {
                out.push(c.bump()?);
                continue;
            }
            let cmd = c.control()?;
            match cmd {
                r"\foreach" => self.foreach(&mut c, depth, out)?,
                r"\newcommand"
                | r"\renewcommand"
                | r"\providecommand"
                | r"\def"
                | r"\DeclareMathOperator" => self.define(cmd, &mut c)?,
                r"\documentclass" | r"\usepackage" | r"\usetikzlibrary" => {
                    c.optional()?;
                    c.group('{', '}')?;
                    c.space();
                }
                r"\begin" | r"\end" if c.eat("{document}") => c.space(),
                _ => {
                    let Some(def) = self.defs.get(cmd) else {
                        out.push_str(cmd);
                        continue;
                    };
                    self.calls += 1;
                    if self.calls > 1024 {
                        return Err("Too many macro calls".into());
                    }
                    let mut args = Vec::new();
                    if let Some(default) = &def.default {
                        args.push(c.optional()?.unwrap_or(default));
                    }
                    while args.len() < def.args {
                        args.push(c.argument()?);
                    }
                    let mut replacement = String::new();
                    let mut body = def.body.chars();
                    while let Some(ch) = body.next() {
                        if ch != '#' {
                            replacement.push(ch);
                            continue;
                        }
                        match body.next() {
                            Some('#') => replacement.push('#'),
                            Some(n @ '1'..='9') => replacement.push_str(
                                args.get(n as usize - '1' as usize)
                                    .ok_or("Unknown macro argument")?,
                            ),
                            _ => return Err("Invalid macro argument".into()),
                        }
                        if replacement.len() > LIMIT {
                            return Err("Macro too large".into());
                        }
                    }
                    self.run(&replacement, depth + 1, out)?;
                }
            }
        }
        Ok(())
    }
}
pub fn expand(source: &str) -> Result<String> {
    if source.len() > LIMIT {
        return Err("TeX input too long".into());
    }
    let s = source.trim();
    let mut out = String::new();
    Context::default().run(unfence(s).unwrap_or(s), 0, &mut out)?;
    let s = out.trim();
    for (start, end) in [("$$", "$$"), ("$", "$"), (r"\[", r"\]"), (r"\(", r"\)")] {
        if let Some(inner) = s.strip_prefix(start).and_then(|x| x.strip_suffix(end)) {
            return Ok(inner.trim().into());
        }
    }
    Ok(s.into())
}

#[test]
fn macro_scope_and_limits() {
    assert_eq!(expand(r"\newcommand{\R}{\mathbb{R}}\newcommand{\norm}[2][2]{\left\|#2\right\|_{#1}} $\norm[p]{x+\R}+\norm y$").unwrap(),r"\left\|x+\mathbb{R}\right\|_{p}+\left\|y\right\|_{2}");
    assert_eq!(
        expand(r"\def\pair#1#2{(#1,#2)}\pair{a}{b}").unwrap(),
        "(a,b)"
    );
    assert_eq!(
        expand(r"\DeclareMathOperator{\rank}{rank}\rank A").unwrap(),
        r"\operatorname{rank} A"
    );
    assert_eq!(
        expand(r"\newcommand{\N}{0}\renewcommand{\N}{1}\providecommand{\N}{2}\N").unwrap(),
        "1"
    );
    assert_eq!(expand(r"\N").unwrap(), r"\N");
    assert!(expand(r"\def\a{\b}\def\b{\a}\a").is_err());
    assert!(expand(r"\def\f#1{#1#1}\def\x{\x\x}\f{\x}").is_err());
    assert!(expand(r"\newcommand{\f}[1]{#2}\f{x}").is_err());
    assert!(crate::notation::render(r"\def\R{\mathbb{R}}\R^2")
        .unwrap()
        .contains("double-struck"));
}
#[test]
fn diagram_roundtrip() {
    assert_eq!(
        expand(r"\foreach \x in {1,...,3} {\draw (\x,0);}").unwrap(),
        r"\draw (1,0);\draw (2,0);\draw (3,0);"
    );
    assert!(expand(r"\foreach \x in {0,...,99999} {}").is_err());

    let raw = r"\newcommand{\Pt}[1]{\node at (#1,0) {$#1$};}
\begin{tikzpicture}\Pt{1}\Pt{2}\end{tikzpicture}";
    assert!(expand(raw).unwrap().contains(r"\node at (2,0) {$2$};"));
    for s in [
        raw,
        r"\begin{tikzcd} A \arrow[r] & B \end{tikzcd}",
        r"\begin{circuitikz}\draw (0,0) to[R] (3,0);\end{circuitikz}",
        r"\pgfplotsset{compat=1.18}\begin{axis}\addplot {x};\end{axis}",
        r"\usetikzlibrary{calc}\begin{tikzpicture}\draw (0,0)--($(1,2)!0.5!(3,0)$);\end{tikzpicture} % end",
        r"\draw[->] (0,0) -- (1,1);",
        "```tikz\n\\draw (0,0)--(2,1);\n```",
        r"\def\R{\mathbb{R}} $$x\in\R$$",
    ] {
        let mut row = serde_json::json!({"body":s});
        crate::rich::Fragment::from_row(&row)
            .unwrap()
            .write(&mut row);
        assert_eq!(row["richBlocks"][0]["marks"][0]["value"], "tex");
        assert_eq!(crate::rich::export(&row)["body"], s);
    }
}
