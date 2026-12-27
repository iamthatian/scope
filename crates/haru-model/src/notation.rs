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

// Produce only fixed MathML tags. No input is interpreted as HTML, CSS or URLs.
struct Formula<'a>(std::iter::Peekable<std::str::Chars<'a>>);
impl Formula<'_> {
    fn spaces(&mut self) {
        while self.0.peek().is_some_and(|c| c.is_whitespace()) {
            self.0.next();
        }
    }
    fn atom(&mut self, depth: u8) -> Result<String> {
        if depth > 48 {
            return Err("Formula too deep".into());
        }
        self.spaces();
        let mut ch = self.0.next().ok_or("Missing operand")?;
        match ch {
            '{' => return self.row(depth + 1),
            '}' | '_' | '^' => return Err("Missing operand".into()),
            '\\' => {
                let mut name = String::new();
                while self.0.peek().is_some_and(|c| c.is_ascii_alphabetic()) {
                    name.push(self.0.next().unwrap());
                }
                match name.as_str() {
                    "frac" => {
                        return Ok(format!(
                            "<mfrac>{}{}</mfrac>",
                            self.atom(depth + 1)?,
                            self.atom(depth + 1)?
                        ))
                    }
                    "sqrt" => return Ok(format!("<msqrt>{}</msqrt>", self.atom(depth + 1)?)),
                    "sin" | "cos" | "tan" | "lim" | "log" | "ln" | "exp" => {
                        return Ok(format!("<mi>{name}</mi>"))
                    }
                    _ => {
                        ch = convert(&format!("\\{name}"))?
                            .chars()
                            .next()
                            .ok_or("Missing symbol")?
                    }
                }
            }
            _ => {}
        }
        let tag = if ch.is_numeric() {
            "mn"
        } else if ch.is_alphabetic() {
            "mi"
        } else {
            "mo"
        };
        let escaped = match ch {
            '<' => "&lt;".into(),
            '>' => "&gt;".into(),
            '&' => "&amp;".into(),
            c => c.to_string(),
        };
        Ok(format!("<{tag}>{escaped}</{tag}>"))
    }
    fn row(&mut self, depth: u8) -> Result<String> {
        let mut result = String::from("<mrow>");
        loop {
            self.spaces();
            match self.0.peek() {
                None if depth == 0 => break,
                Some('}') if depth > 0 => {
                    self.0.next();
                    break;
                }
                _ => {}
            }
            let base = self.atom(depth)?;
            let (mut sub, mut sup) = (None, None);
            loop {
                self.spaces();
                let slot = match self.0.peek() {
                    Some('^') => &mut sup,
                    Some('_') => &mut sub,
                    _ => break,
                };
                self.0.next();
                if slot.is_some() {
                    return Err("Duplicate script".into());
                }
                *slot = Some(self.atom(depth)?);
            }
            result.push_str(&match (sub, sup) {
                (Some(a), Some(b)) => format!("<msubsup>{base}{a}{b}</msubsup>"),
                (Some(a), None) => format!("<msub>{base}{a}</msub>"),
                (None, Some(b)) => format!("<msup>{base}{b}</msup>"),
                _ => base,
            });
        }
        result.push_str("</mrow>");
        Ok(result)
    }
}

pub fn render(source: &str) -> Result<String> {
    if source.len() > 8192 || source.trim().is_empty() {
        return Err("Invalid formula length".into());
    }
    let math = Formula(source.chars().peekable()).row(0)?;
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
