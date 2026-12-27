use super::*;
use serde_json::json;
fn run(domain: Domain, rows: &[Value], q: Value) -> Snapshot {
    snapshot(domain, rows, &serde_json::from_value(q).unwrap(), vec![]).unwrap()
}

#[test]
fn directional_focus_and_critical_path() {
    let mut rows = vec![
        json!({"id":"a","duration":10,"completed":1}),
        json!({"id":"b","duration":5,"dependencies":["a"]}),
        json!({"id":"c","duration":20,"dependencies":["a"]}),
        json!({"id":"d","duration":15,"dependencies":["c","b","a"]}),
    ];
    let full = run(Domain::Tasks, &rows, json!({}));
    assert_eq!(full.critical_minutes, Some(45));
    assert_eq!(full.critical_path, ["Tasks/a", "Tasks/c", "Tasks/d"]);
    assert_eq!(full.ready, ["Tasks/b", "Tasks/c"]);
    rows.reverse();
    assert_eq!(
        serde_json::to_value(&full).unwrap(),
        serde_json::to_value(run(Domain::Tasks, &rows, json!({}))).unwrap()
    );
    let view = run(
        Domain::Tasks,
        &rows,
        json!({"focus":"b","flow":"vertical","depth":4}),
    );
    assert_eq!(view.order, ["Tasks/a", "Tasks/b", "Tasks/d"]);
    assert!(view.nodes[0].y < view.nodes[1].y);
    let incoming = run(
        Domain::Tasks,
        &rows,
        json!({"focus":"d","direction":"incoming","hideCompleted":true,"depth":1}),
    );
    assert_eq!(incoming.order, ["Tasks/b", "Tasks/c", "Tasks/d"]);
    assert_eq!(incoming.edges.len(), 2);
    rows[0]["duration"] = Value::Null;
    assert!(run(Domain::Tasks, &rows, json!({}))
        .critical_minutes
        .is_none());
}

#[test]
fn cyclic_references_and_private_targets() {
    let rows = vec![
        json!({"id":"a","body":"See [design](haru-notes://note/b#top)\n~~~\nharu-notes://note/c\n~~~","links":[{"target":{"domain":"Journal","id":"secret"}}]}),
        json!({"id":"b","properties":[{"kind":"reference","value":"A","name":"Original"}]}),
        json!({"id":"c"}),
    ];
    let g = run(Domain::Notes, &rows, json!({"focus":"a"}));
    assert_eq!(g.nodes.len(), 2);
    assert_eq!(g.edges.len(), 2);
    assert!(g.conflicts.is_empty());
    assert!(g.edges[0].context.as_ref().unwrap().contains("design"));
    assert!(!serde_json::to_string(&g).unwrap().contains("secret"));
    let g = run(
        Domain::Notes,
        &rows,
        json!({"focus":"a","relations":["related"]}),
    );
    assert!(g.edges.is_empty());
}

#[test]
fn large_graph_is_bounded_and_non_overlapping() {
    let rows:Vec<_>=(0..1000).map(|i|json!({"id":format!("{i:04}"),"dependencies":if i==0 {vec![]} else {vec![format!("{:04}",i-1)]}})).collect();
    for projection in ["dependencies", "backlinks"] {
        let now = std::time::Instant::now();
        let g = run(Domain::Tasks, &rows, json!({"projection":projection}));
        eprintln!(
            "{projection} 1k rows, {} visible in {:?}",
            g.nodes.len(),
            now.elapsed()
        );
        assert_eq!(g.nodes.len(), LIMIT);
        assert!(g.truncated);
        for (i, n) in g.nodes.iter().enumerate() {
            assert!(
                n.x >= 0.
                    && n.y >= 0.
                    && n.x + g.card_width <= g.width
                    && n.y + g.card_height <= g.height
            );
            for other in &g.nodes[..i] {
                assert!(
                    (n.x - other.x).abs() >= g.card_width || (n.y - other.y).abs() >= g.card_height
                );
            }
        }
    }
}
