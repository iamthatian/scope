//! Explicit selection conversion to portable Unicode notation. Fail atomically
//! when a script has no Unicode equivalent rather than dropping its contents.
use crate::Result;
pub fn convert(text: &str) -> Result<String> {
    let mut out = String::new();
    let mut input = text.chars().peekable();
    while let Some(c) = input.next() {
        match c {
            '\\' => {
                let mut name = String::new();
                while input.peek().is_some_and(|c| c.is_ascii_alphabetic()) {
                    name.push(input.next().unwrap());
                }
                out.push_str(match name.as_str() {
                    "sqrt" => "√",
                    "int" => "∫",
                    "sum" => "∑",
                    "prod" => "∏",
                    "partial" => "∂",
                    "infty" => "∞",
                    "nabla" => "∇",
                    "alpha" => "α",
                    "beta" => "β",
                    "gamma" => "γ",
                    "delta" => "δ",
                    "Delta" => "Δ",
                    "epsilon" => "ε",
                    "theta" => "θ",
                    "lambda" => "λ",
                    "mu" => "μ",
                    "pi" => "π",
                    "sigma" => "σ",
                    "phi" => "φ",
                    "omega" => "ω",
                    "Omega" => "Ω",
                    "pm" => "±",
                    "times" => "×",
                    "div" => "÷",
                    "cdot" => "⋅",
                    "ne" => "≠",
                    "approx" => "≈",
                    "le" => "≤",
                    "ge" => "≥",
                    "to" => "→",
                    "in" => "∈",
                    "forall" => "∀",
                    "exists" => "∃",
                    _ => return Err("Unsupported math symbol".into()),
                });
            }
            '^' | '_' => {
                let group = input.next_if_eq(&'{').is_some();
                let mut count = 0;
                loop {
                    let ch = input.next().ok_or("Missing script")?;
                    if group && ch == '}' && count > 0 {
                        break;
                    }
                    let (keys, values) = if c == '^' {
                        ("0123456789+-=()in", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁱⁿ")
                    } else {
                        (
                            "0123456789+-=()aeihjklmnoprstuvx",
                            "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑᵢₕⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ",
                        )
                    };
                    let index = keys.find(ch).ok_or("Unsupported script")?;
                    out.push(values.chars().nth(index).ok_or("Unsupported script")?);
                    count += 1;
                    if !group {
                        break;
                    }
                }
            }
            _ => out.push(c),
        }
    }
    Ok(out)
}
#[test]
fn unicode_math() {
    assert_eq!(
        convert(r"\alpha_1 + x^{12} \le \infty").unwrap(),
        "α₁ + x¹² ≤ ∞"
    );
    assert!(convert("x^{12").is_err());
    assert!(convert("x^q").is_err());
}

// Only use the external command dictionary. Emit our own small set of fixed
// MathML elements with escaped text, bounded nesting and no macro expansion.
use latex2mathml::token::Token;

fn escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn symbol(name: &str) -> Option<char> {
    match name {
        "le" | "leq" => Some('≤'),
        "ge" | "geq" => Some('≥'),
        "ne" | "neq" => Some('≠'),
        "to" => Some('→'),
        "gets" => Some('←'),
        "implies" => Some('⇒'),
        "iff" => Some('⇔'),
        "langle" => Some('⟨'),
        "rangle" => Some('⟩'),
        "lvert" | "rvert" | "vert" => Some('|'),
        "lVert" | "rVert" | "Vert" | "|" => Some('‖'),
        "lbrace" => Some('{'),
        "rbrace" => Some('}'),
        "dots" | "ldots" => Some('…'),
        "varnothing" => Some('∅'),
        "colon" => Some(':'),
        "land" => Some('∧'),
        "lor" => Some('∨'),
        "lnot" => Some('¬'),
        "degree" => Some('°'),
        "epsilon" => Some('ϵ'),
        "varepsilon" => Some('ε'),
        "phi" => Some('ϕ'),
        "varphi" => Some('φ'),
        "Re" => Some('ℜ'),
        "Im" => Some('ℑ'),
        "ell" => Some('ℓ'),
        "hbar" => Some('ℏ'),
        _ => match Token::from_command(name) {
            Token::Operator(c) | Token::Letter(c, _) | Token::Integral(c) | Token::BigOp(c) => {
                Some(c)
            }
            Token::Paren(s) => s.chars().next(),
            _ => None,
        },
    }
}

struct Formula<'a>(&'a str);
impl<'a> Formula<'a> {
    fn spaces(&mut self) {
        self.0 = self.0.trim_start()
    }
    fn take(&mut self, s: &str) -> bool {
        if let Some(rest) = self.0.strip_prefix(s) {
            self.0 = rest;
            true
        } else {
            false
        }
    }
    fn next(&mut self) -> Result<char> {
        let c = self.0.chars().next().ok_or("Missing operand")?;
        self.0 = &self.0[c.len_utf8()..];
        Ok(c)
    }
    fn name(&mut self) -> Result<&'a str> {
        let original = self.0;
        let n = original.bytes().take_while(u8::is_ascii_alphabetic).count();
        if n == 0 {
            self.next()?;
        } else {
            self.0 = &original[n..];
        }
        Ok(&original[..original.len() - self.0.len()])
    }
    fn text(&mut self) -> Result<String> {
        self.spaces();
        if !self.take("{") {
            return Ok(escape(&self.next()?.to_string()));
        }
        let mut depth = 1;
        let mut text = String::new();
        loop {
            match self.next()? {
                '{' => depth += 1,
                '}' => {
                    depth -= 1;
                    if depth == 0 {
                        return Ok(escape(&text));
                    }
                }
                '\\' => {
                    let name = self.name()?;
                    if let Some(c) = symbol(name) {
                        text.push(c)
                    } else {
                        text.push_str(name)
                    }
                }
                c => text.push(c),
            }
        }
    }
    fn table(&mut self, depth: u8) -> Result<String> {
        let env = self.text()?;
        let (left, right) = match env.trim_end_matches('*') {
            "pmatrix" => ("(", ")"),
            "bmatrix" => ("[", "]"),
            "Bmatrix" => ("{", "}"),
            "vmatrix" => ("|", "|"),
            "Vmatrix" => ("‖", "‖"),
            "cases" | "dcases" => ("{", ""),
            "array" | "alignedat" | "alignat" => {
                self.text()?;
                ("", "")
            }
            "matrix" | "smallmatrix" | "aligned" | "align" | "gather" | "gathered" | "equation"
            | "split" | "multline" => ("", ""),
            _ => return Err("Unsupported environment".into()),
        };
        let mut result = format!("<mrow><mo>{left}</mo><mtable><mtr>");
        let mut cells = 0;
        loop {
            cells += 1;
            if cells > 512 {
                return Err("Too many cells".into());
            }
            result += &format!("<mtd>{}</mtd>", self.row(depth + 1, "cell")?);
            if self.take("&") {
                continue;
            }
            if self.take(r"\\") {
                self.spaces();
                if self.take("[") {
                    self.row(depth + 1, "]")?;
                }
                self.spaces();
                if !self.0.starts_with(r"\end") {
                    result += "</mtr><mtr>";
                    continue;
                }
            }
            if !self.take(r"\end") || self.text()? != env {
                return Err("Mismatched environment".into());
            }
            break;
        }
        Ok(format!("{result}</mtr></mtable><mo>{right}</mo></mrow>"))
    }
    fn command(&mut self, depth: u8) -> Result<String> {
        let name = self.name()?;
        let token = Token::from_command(name);
        let arg = |p: &mut Self| p.atom(depth + 1);
        match name {
            "begin" => return self.table(depth),
            "frac" | "dfrac" | "tfrac" | "cfrac" => {
                return Ok(format!("<mfrac>{}{}</mfrac>", arg(self)?, arg(self)?))
            }
            "binom" | "dbinom" | "tbinom" => {
                return Ok(format!(
                    "<mrow><mo>(</mo><mfrac linethickness=\"0\">{}{}</mfrac><mo>)</mo></mrow>",
                    arg(self)?,
                    arg(self)?
                ))
            }
            "sqrt" => {
                self.spaces();
                if self.take("[") {
                    let index = self.row(depth + 1, "]")?;
                    return Ok(format!("<mroot>{}{index}</mroot>", arg(self)?));
                }
                return Ok(format!("<msqrt>{}</msqrt>", arg(self)?));
            }
            "overset" | "stackrel" | "underset" => {
                let label = arg(self)?;
                let tag = if name == "underset" {
                    "munder"
                } else {
                    "mover"
                };
                return Ok(format!("<{tag}>{}{label}</{tag}>", arg(self)?));
            }
            "boxed" | "fbox" => {
                return Ok(format!(
                    "<menclose notation=\"box\">{}</menclose>",
                    arg(self)?
                ))
            }
            "text" | "textrm" | "mbox" | "operatorname" => {
                if name == "operatorname" {
                    self.take("*");
                }
                return Ok(format!("<mtext>{}</mtext>", self.text()?));
            }
            "left" | "right" | "middle" | "big" | "Big" | "bigg" | "Bigg" => {
                self.spaces();
                if self.take(".") {
                    return Ok(String::new());
                }
                return arg(self);
            }
            "displaystyle" | "textstyle" | "scriptstyle" | "scriptscriptstyle" | "limits"
            | "nolimits" | "nonumber" | "notag" => return Ok(String::new()),
            "mathcal" => {
                return Ok(format!(
                    "<mstyle mathvariant=\"script\">{}</mstyle>",
                    arg(self)?
                ))
            }
            "mod" | "bmod" => return Ok("<mo>mod</mo>".into()),
            "pmod" => {
                return Ok(format!(
                    "<mrow><mo>(</mo><mo>mod</mo>{}<mo>)</mo></mrow>",
                    arg(self)?
                ))
            }
            " " | "enspace" => return Ok("<mspace width=\"0.5em\"/>".into()),
            "thinspace" => return Ok("<mspace width=\"0.167em\"/>".into()),
            _ => {}
        }
        if let Some(c) = symbol(name) {
            return Ok(glyph(c));
        }
        match token {
            Token::Big(_) => arg(self),
            Token::Style(v) => Ok(format!(
                "<mstyle mathvariant=\"{v}\">{}</mstyle>",
                arg(self)?
            )),
            Token::Space(w) => Ok(format!("<mspace width=\"{w}em\"/>")),
            Token::Function(s) | Token::Lim(s) => Ok(format!("<mi>{}</mi>", escape(s))),
            Token::Over(c, _) | Token::Overbrace(c) | Token::Under(c, _) | Token::Underbrace(c) => {
                let tag = if matches!(token, Token::Under(..) | Token::Underbrace(_)) {
                    "munder"
                } else {
                    "mover"
                };
                Ok(format!("<{tag}>{}<mo>{c}</mo></{tag}>", arg(self)?))
            }
            _ if name.len() == 1 && !name.starts_with(char::is_alphabetic) => {
                Ok(glyph(name.chars().next().unwrap()))
            }
            // Unknown macros remain readable as named operators. Their arguments
            // are parsed normally and the original input stays in the payload.
            _ => Ok(format!("<mtext>{}</mtext>", escape(name))),
        }
    }
    fn atom(&mut self, depth: u8) -> Result<String> {
        if depth > 48 {
            return Err("Formula too deep".into());
        }
        self.spaces();
        match self.next()? {
            '{' => self.row(depth + 1, "}"),
            '}' | '_' | '^' => Err("Missing operand".into()),
            '\\' => self.command(depth),
            '~' => Ok("<mspace width=\"0.333em\"/>".into()),
            c => Ok(glyph(c)),
        }
    }
    fn row(&mut self, depth: u8, end: &str) -> Result<String> {
        if depth > 48 {
            return Err("Formula too deep".into());
        }
        let mut result = String::from("<mrow>");
        loop {
            self.spaces();
            if end.is_empty() && self.0.is_empty() {
                break;
            }
            if end == "cell"
                && self.0.starts_with(['&', '\\'])
                && (self.0.starts_with('&')
                    || self.0.starts_with(r"\\")
                    || self.0.starts_with(r"\end"))
            {
                break;
            }
            if matches!(end, "]" | "}") && self.take(end) {
                break;
            }
            let base = self.atom(depth)?;
            let (mut sub, mut sup) = (None, None);
            self.spaces();
            let limits = self.take(r"\limits");
            self.take(r"\nolimits");
            loop {
                self.spaces();
                let slot = if self.take("_") {
                    &mut sub
                } else if self.take("^") {
                    &mut sup
                } else {
                    break;
                };
                if slot.is_some() {
                    return Err("Duplicate script".into());
                }
                *slot = Some(self.atom(depth + 1)?)
            }
            let tag = match (sub.is_some(), sup.is_some(), limits) {
                (true, true, true) => "munderover",
                (true, false, true) => "munder",
                (false, true, true) => "mover",
                (true, true, false) => "msubsup",
                (true, false, false) => "msub",
                (false, true, false) => "msup",
                _ => {
                    result += &base;
                    continue;
                }
            };
            result += &format!(
                "<{tag}>{base}{}{}</{tag}>",
                sub.unwrap_or_default(),
                sup.unwrap_or_default()
            );
        }
        result += "</mrow>";
        Ok(result)
    }
}
fn glyph(c: char) -> String {
    let tag = if c.is_numeric() {
        "mn"
    } else if c.is_alphabetic() {
        "mi"
    } else {
        "mo"
    };
    format!("<{tag}>{}</{tag}>", escape(&c.to_string()))
}
pub fn render(source: &str) -> Result<String> {
    if source.len() > 8192 || source.trim().is_empty() {
        return Err("Invalid formula length".into());
    }
    let expanded = crate::tex::expand(source)?;
    if expanded.len() > 8192 || expanded.trim().is_empty() {
        return Err("Invalid expanded formula length".into());
    }
    let math = Formula(&expanded).row(0, "")?;
    Ok(format!(
        r#"<math xmlns="http://www.w3.org/1998/Math/MathML" display="block">{math}</math>"#
    ))
}
#[test]
fn structured_math() {
    let math = render(r"\frac{\sqrt{x_1^2}}{\alpha} < y").unwrap();
    assert!(math.contains("<mfrac><mrow><msqrt><mrow><msubsup>"));
    assert!(math.contains("&lt;"));
    assert!(!render("<script>").unwrap().contains("<script>"));
    assert!(render(r"\frac{a}").is_err());
    assert!(render(&"{".repeat(100)).is_err());
}

#[test]
fn formula_resource_limits() {
    assert!(render(&format!("{}x{}", "{".repeat(100), "}".repeat(100))).is_err());
    assert!(render(&"x".repeat(8193)).is_err());
}

#[test]
fn extended_commands() {
    for (source, expected) in [
        (r"\dfrac{\sqrt[3]{x}}{\tfrac12}", "<mroot>"),
        (r"\binom{n}{k}", "linethickness=\"0\""),
        (r"\left\langle \vec{x},\hat{n} \right\rangle", "⟨"),
        (r"\mathbb{R}\subseteq\mathcal{F}", "double-struck"),
        (r"\lim\limits_{x\to0}\frac{\sin x}{x}", "<munder>"),
        (r"\sum\limits_{k=1}^n k", "<munderover>"),
        (
            r"\begin{pmatrix} a & b \\ c & d \end{pmatrix}",
            "</mtr><mtr>",
        ),
        (
            r"\begin{cases}x^2&x\geq 0\\-x&\text{otherwise}\end{cases}",
            "<mtext>otherwise</mtext>",
        ),
        (r"\begin{aligned}a&=b\\c&=d\end{aligned}", "<mtable>"),
        (r"\unknown{a} + \text{A < B & C}", "A &lt; B &amp; C"),
        (r"\myMacro{\alpha^2}", "<mtext>myMacro</mtext>"),
        (r"\iint_\Omega f\,dx\,dy", "∬"),
        (r"\overset{!}{=}\underbrace{a+b}_x", "<mover>"),
    ] {
        let math = render(source).unwrap();
        assert!(math.contains(expected), "{source}: {math}");
        assert!(!math.contains('\\'));
    }
    assert!(render(r"\begin{matrix}1&2\end{cases}").is_err());
    for (source, plain, mode) in [
        (r"See \(x^2\) now", "See x^2 now", "1"),
        (r"\[\frac{1}{2}\]", r"\frac{1}{2}", "2"),
    ] {
        let doc = crate::rich::input(source, &[]);
        assert_eq!(doc["body"], plain);
        assert_eq!(doc["richRuns"][0]["value"], mode);
    }
    assert_eq!(crate::rich::input("\x60\\(x\\)\x60", &[])["body"], r"\(x\)");
}
