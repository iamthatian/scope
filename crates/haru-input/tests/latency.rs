//! cargo test -p haru-input --release --test latency -- --ignored --nocapture
use haru_api::{Domain, Input};
use haru_input::analyze;
use serde_json::json;
use std::time::Instant;

#[test]
#[ignore = "manual release benchmark"]
fn capture_p95() {
    for (name, text, count) in [
        ("priority", "Review !hi", 0),
        ("mixed capture", "Review !high 내일 오후 3시 for 30min", 0),
        ("tags", "Read #ㄱㅂ", 100),
        ("references", "Read [[개발", 10000),
    ] {
        let rows: Vec<_> = (0..count)
            .map(|id| {
                json!({
                   "domain":"Tasks","id":id.to_string(),"name":format!("개발 {id}"),
                   "kind":if count==100{"tag"}else{"reference"}
                })
            })
            .collect();
        let request: Input =
            serde_json::from_value(json!({"surface":"capture","body":text,"candidates":rows}))
                .unwrap();
        let now = chrono::Utc::now();
        let mut samples = Vec::new();
        for _ in 0..100 {
            let start = Instant::now();
            let out = analyze(Domain::Tasks, &request, now).unwrap();
            samples.push(start.elapsed());
            assert!(out["matches"].as_array().unwrap().len() <= 8);
        }
        samples.sort_unstable();
        println!("{name} p95 {:?}", samples[94]);
    }
}
