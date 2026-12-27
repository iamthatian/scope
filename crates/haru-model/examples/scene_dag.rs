use haru_model::{graph::snapshot, Domain};
use serde_json::json;

fn main() {
    let rows: Vec<_> = (0..500)
        .map(|i| {
            let mut deps = Vec::new();
            if i >= 20 { deps.push(format!("n{:03}", i - 20)); }
            if i >= 21 && i % 4 == 1 { deps.push(format!("n{:03}", i - 21)); }
            json!({"id":format!("n{i:03}"),"title":format!("Task {i}"),"duration":10,"dependencies":deps})
        })
        .collect();
    let query = serde_json::from_value(json!({})).unwrap();
    let graph = snapshot(Domain::Tasks, &rows, &query, vec![]).unwrap();
    assert_eq!(graph.nodes.len(), 500);
    println!("{}", serde_json::to_string(&graph).unwrap());
}
