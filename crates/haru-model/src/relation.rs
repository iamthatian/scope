use serde_json::Value;
pub fn permitted(row: &Value, v: &Value) -> bool {
    let source = &v["source"];
    if !matches!(source["domain"].as_str(), Some("Notes" | "Journal")) || !source["id"].is_string()
    {
        return false;
    }
    if row["links"]
        .as_array()
        .is_some_and(|links| links.iter().any(|l| l["target"] == *source))
    {
        return true;
    }
    if source["domain"] == "Journal" && row["trashed"] == false {
        if let (Some(at), Some(start), Some(end)) = (
            row["completed"].as_f64(),
            v["dayStart"].as_f64(),
            v["dayEnd"].as_f64(),
        ) {
            return end - start <= 90000. && at >= start && at < end;
        }
    }
    false
}

// A completed occurrence can be displayed in Journal without authorizing
// mutation of the next occurrence of the same task.
pub fn historical_completion(row: &Value, v: &Value) -> Option<f64> {
    if v["source"]["domain"] != "Journal"
        || !v["source"]["id"].is_string()
        || row["trashed"] != false
    {
        return None;
    }
    let start = v["dayStart"].as_f64()?;
    let end = v["dayEnd"].as_f64()?;
    if end <= start || end - start > 90000. {
        return None;
    }
    row["history"]
        .as_array()?
        .iter()
        .rev()
        .filter(|e| e["skipped"] == false)
        .filter_map(|e| e["at"].as_f64())
        .find(|at| *at >= start && *at < end && Some(*at) != row["completed"].as_f64())
}
