//! Journal-only reflection metadata and local-calendar review. No suite index.
use crate::{
    field,
    writing::{normalize, statistics},
    Result,
};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

fn label(value: &str) -> Result<&str> {
    let s = value.trim();
    if s.is_empty() || s.chars().count() > 128 || s.chars().any(char::is_control) {
        return Err("Use a short, nonempty label".into());
    }
    Ok(s)
}
fn clean_place_label(place: &str) -> &str {
    place.split(" @ ").next().unwrap_or(place).trim()
}

pub fn validate(row: &Value) -> Result<()> {
    if !row["tracking"].is_null()
        && !matches!(
            row["tracking"].as_str(),
            Some("annual" | "countdown" | "habit")
        )
    {
        return Err("Invalid tracker".into());
    }
    if !row["title"].is_null() {
        let title = row["title"].as_str().ok_or("Invalid title")?;
        if title.chars().count() > 512 || title.chars().any(char::is_control) {
            return Err("Invalid title".into());
        }
    }
    for key in ["mood", "place"] {
        if !row[key].is_null() {
            label(field(row, key)?)?;
        }
    }
    if !row["moods"].is_null() {
        for item in row["moods"].as_array().ok_or("Invalid moods")? {
            label(field(item, "mood")?)?;
            if !item["recordedAt"].is_null() && item["recordedAt"].as_f64().is_none() {
                return Err("Invalid mood timestamp".into());
            }
        }
    }
    if !row["places"].is_null() {
        for item in row["places"].as_array().ok_or("Invalid places")? {
            label(field(item, "name")?)?;
            if let Some(lat) = item["latitude"].as_f64() {
                if !(-90.0..=90.0).contains(&lat) {
                    return Err("Invalid latitude".into());
                }
            } else if !item["latitude"].is_null() {
                return Err("Invalid latitude".into());
            }
            if let Some(lon) = item["longitude"].as_f64() {
                if !(-180.0..=180.0).contains(&lon) {
                    return Err("Invalid longitude".into());
                }
            } else if !item["longitude"].is_null() {
                return Err("Invalid longitude".into());
            }
        }
    }
    if !row["activities"].is_null() {
        let mut seen = BTreeSet::new();
        for item in row["activities"].as_array().ok_or("Invalid activities")? {
            if !seen.insert(normalize(label(item.as_str().ok_or("Invalid activity")?)?)) {
                return Err("Duplicate activity".into());
            }
        }
    }
    Ok(())
}
pub fn reflect(row: &mut Value, data: &str) -> Result<()> {
    let draft: Value = serde_json::from_str(data)?;
    for key in ["mood", "place"] {
        let s = field(&draft, key)?.trim();
        if s.is_empty() {
            row.as_object_mut().ok_or("Invalid entry")?.remove(key);
        } else {
            row[key] = json!(label(s)?);
        }
    }
    let mut names = BTreeSet::new();
    let mut activities = vec![];
    for a in field(&draft, "activities")?
        .split([',', '\n'])
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        if names.insert(normalize(label(a)?)) {
            activities.push(a);
        }
    }
    row["activities"] = json!(activities);
    Ok(())
}
// A pin uses a human-readable suffix in the existing place field, so an
// earlier client editing the label cannot leave behind a hidden coordinate.
fn pin(place: &str) -> Option<(f64, f64)> {
    let coords = place.rsplit_once(" @ ")?.1;
    let (lat, lon) = coords.split_once(',')?;
    let lat = lat.trim().parse::<f64>().ok()?;
    let lon = lon.trim().parse::<f64>().ok()?;
    ((-90.0..=90.0).contains(&lat) && (-180.0..=180.0).contains(&lon)).then_some((lat, lon))
}

pub fn review(rows: &[Value], v: &Value) -> Result<Value> {
    // Foundation supplies successive local midnights, including DST transitions.
    let edges = v["boundaries"]
        .as_array()
        .filter(|b| (2..=401).contains(&b.len()))
        .ok_or("Missing date range")?
        .iter()
        .map(|d| d.as_f64().ok_or("Invalid day"))
        .collect::<std::result::Result<Vec<_>, _>>()?;
    if edges.windows(2).any(|w| w[0] >= w[1]) {
        return Err("Unordered days".into());
    }
    let mut counts = vec![0usize; edges.len() - 1];
    let mut moods = BTreeMap::new();
    let mut activities = BTreeMap::new();
    let mut places = BTreeMap::new();
    let mut words = 0u64;
    let mut entries = vec![];
    let mut media = vec![];
    let mut pins = vec![];
    let matches = |key: &str, value: &str| {
        v[key]
            .as_str()
            .is_none_or(|s| s.is_empty() || normalize(s) == normalize(value))
    };
    for row in rows.iter().filter(|r| {
        r.get("kind").is_none()
            && r["trashed"] == false
            && (v["name"].is_null() || v["name"] == r["collectionID"])
    }) {
        let at = row["date"].as_f64().ok_or("Missing entry date")?;
        let i = edges.partition_point(|d| *d <= at);
        if i == 0 || i == edges.len() {
            continue;
        }
        let row_moods: Vec<&str> = match row["moods"].as_array() {
            Some(list) if !list.is_empty() => list
                .iter()
                .filter_map(|m| m["mood"].as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .collect(),
            _ => row["mood"]
                .as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .into_iter()
                .collect(),
        };
        let row_places: Vec<(&str, Option<(f64, f64)>)> = match row["places"].as_array() {
            Some(list) if !list.is_empty() => list
                .iter()
                .filter_map(|p| {
                    let name = p["name"].as_str()?.trim();
                    if name.is_empty() {
                        return None;
                    }
                    let coords = match (p["latitude"].as_f64(), p["longitude"].as_f64()) {
                        (Some(lat), Some(lon))
                            if (-90.0..=90.0).contains(&lat) && (-180.0..=180.0).contains(&lon) =>
                        {
                            Some((lat, lon))
                        }
                        _ => None,
                    };
                    Some((name, coords))
                })
                .collect(),
            _ => row["place"]
                .as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(|raw| (clean_place_label(raw), pin(raw)))
                .filter(|(label, _)| !label.is_empty())
                .into_iter()
                .collect(),
        };
        let tags = row["activities"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str);
        for mood in &row_moods {
            *moods.entry(*mood).or_insert(0usize) += 1;
        }
        for (place_name, _) in &row_places {
            *places.entry(*place_name).or_insert(0usize) += 1;
        }
        for tag in tags.clone() {
            *activities.entry(tag).or_insert(0usize) += 1;
        }
        if (!matches("mood", "") && !row_moods.iter().any(|m| matches("mood", m)))
            || (!matches("place", "") && !row_places.iter().any(|(p, _)| matches("place", p)))
            || (!matches("activity", "") && !tags.clone().any(|s| matches("activity", s)))
        {
            continue;
        }
        let body = field(row, "body")?;
        let id = field(row, "id")?;
        for (place_name, coords) in &row_places {
            if let Some((latitude, longitude)) = coords {
                pins.push(
                    json!({"id":id,"latitude":latitude,"longitude":longitude,"label":place_name}),
                );
            }
        }
        words += statistics(body)["words"].as_u64().unwrap_or_default();
        if crate::attachments::has_attachments(row) {
            media.push(id);
        }
        counts[i - 1] += 1;
        entries.push((at, id));
    }
    entries.sort_by(|a, b| b.0.total_cmp(&a.0).then(a.1.cmp(b.1)));
    let ids = entries.iter().map(|e| e.1).collect::<Vec<_>>();
    let active = counts.iter().filter(|&&n| n > 0).count();
    Ok(
        json!({"pins":pins,"ids":ids,"counts":counts,"days":active,"words":words,"moods":moods,"places":places,"activities":activities,"media":media}),
    )
}
#[test]
fn calendar_review() {
    let mut r = json!({"id":"a","date":5,"body":"one two","trashed":false});
    reflect(
        &mut r,
        r#"{"mood":" Calm ","activities":"walk, WALK, 요리","place":"Seoul"}"#,
    )
    .unwrap();
    assert_eq!(r["activities"], json!(["walk", "요리"]));
    let rows = json!([r,{"id":"b","date":28,"body":"three","trashed":false},{"id":"c","date":53,"body":"end","trashed":false},{"id":"d","date":20,"trashed":true}]);
    let mut q = json!({"boundaries":[5,28,53]});
    let calc = |v: &Value| review(rows.as_array().unwrap(), v).unwrap();
    let report = calc(&q);
    assert_eq!(report["ids"], json!(["b", "a"]));
    assert_eq!(report["counts"], json!([1, 1]));
    assert_eq!(report["words"], 3);
    q["activity"] = json!("WALK");
    q["mood"] = json!("calm");
    q["place"] = json!("SEOUL");
    assert_eq!(calc(&q)["ids"], json!(["a"]));
    q["name"] = json!("other");
    assert_eq!(calc(&q)["days"], 0);
    assert!(review(&[], &json!({"boundaries":[2,1]})).is_err());
}

#[test]
fn map_respects_filters_and_coordinate_bounds() {
    let rows = json!([{"id":"a","date":3,"body":"entry","place":"서울 @ 37.5665,126.978","trashed":false},{"id":"b","date":1,"body":"older","place":"Private @ 1,2","trashed":false}]);
    let report = review(rows.as_array().unwrap(), &json!({"boundaries":[2,4]})).unwrap();
    assert_eq!(
        report["pins"],
        json!([{"id":"a","label":"서울","latitude":37.5665,"longitude":126.978}])
    );
    for bad in ["City @ 91,2", "City @ NaN,0", "City @ 0,181", "Seoul"] {
        assert!(pin(bad).is_none())
    }
}

#[test]
fn multiple_moods_places_and_title_validation() {
    let row = json!({
        "id": "e1",
        "date": 10.0,
        "title": "Evening walk by the Han River",
        "body": "Great sunset",
        "trashed": false,
        "moods": [
            {"id": "m1", "mood": "Calm", "recordedAt": 10.0},
            {"id": "m2", "mood": "Grateful", "recordedAt": 12.0}
        ],
        "places": [
            {"id": "p1", "name": "Yeouido Park", "latitude": 37.526, "longitude": 126.922},
            {"id": "p2", "name": "Cafe Onion"}
        ],
        "activities": ["Walking", "Coffee"]
    });
    assert!(validate(&row).is_ok());
    let report = review(&[row], &json!({"boundaries": [0.0, 20.0]})).unwrap();
    assert_eq!(report["moods"]["Calm"], 1);
    assert_eq!(report["moods"]["Grateful"], 1);
    assert_eq!(report["places"]["Yeouido Park"], 1);
    assert_eq!(report["places"]["Cafe Onion"], 1);
    assert_eq!(
        report["pins"],
        json!([{"id": "e1", "label": "Yeouido Park", "latitude": 37.526, "longitude": 126.922}])
    );
    let filtered = review(&[json!({
        "id": "e1", "date": 10.0, "body": "x", "trashed": false,
        "moods": [{"id": "m1", "mood": "Calm", "recordedAt": 10.0}, {"id": "m2", "mood": "Grateful", "recordedAt": 12.0}]
    })], &json!({"boundaries": [0.0, 20.0], "mood": "grateful"})).unwrap();
    assert_eq!(filtered["ids"], json!(["e1"]));
}
