use serde_json::json;

#[test]
fn native_schedule_preserves_upcoming_dates_and_respects_closed_items() {
    let mut query = json!({
        "action": "schedule", "scope": "Upcoming", "dayEnd": 10.0,
        "sequential": [], "dates": {"1": 10.0}, "workflows": {},
        "rows": [
            {"id": "later", "planned": 14.0, "trashed": false},
            {"id": "closed", "planned": 15.0, "completed": 9.0, "trashed": false},
            {"id": "today", "planned": 8.0, "trashed": false}
        ]
    });
    for include in [None, Some(false), Some(true)] {
        if let Some(value) = include {
            query["includeClosed"] = json!(value);
        }
        let result = haru_core::request(&query.to_string()).unwrap();
        let expected = if include == Some(true) {
            json!({"later": 14.0, "closed": 15.0})
        } else {
            json!({"later": 14.0})
        };
        assert_eq!(result["upcoming"], expected);
    }
}
