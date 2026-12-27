use haru_model::Result;
use serde_json::{json, Value};

/// Ranking only. Never send the original text to another domain or mutate it.
pub fn plan(body: &str, zone: &str, locale: Option<&str>) -> Result<Value> {
    let line = body.lines().next().unwrap_or("").trim();
    let parsed = haru_input::task(line, zone, locale, &[], &[], None, chrono::Utc::now())?;
    let action = parsed["spans"]
        .as_array()
        .is_some_and(|spans| !spans.is_empty())
        || line.starts_with("- [ ] ")
        || line
            .split_whitespace()
            .any(|token| token.starts_with('~') && token.len() > 1);
    let suggestion = if line.starts_with("I felt ") || line.starts_with("오늘은 ") {
        "Journal"
    } else if action {
        "Tasks"
    } else {
        "Notes"
    };
    Ok(json!({"rows":[{"suggestion":suggestion}]}))
}
