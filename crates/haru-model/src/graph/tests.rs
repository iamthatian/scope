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
    assert_eq!(g.edges[0].context.as_deref(), Some("See design"));
    assert_eq!(g.nodes[0].title, "See design");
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
    let rows: Vec<_> = (0..1000)
        .map(|i| {
            let prerequisites = if i == 0 {
                vec![]
            } else {
                vec![format!("{:04}", i - 1)]
            };
            // A chain of dependencies and a separate, cyclic reference network.
            let body = if i == 0 {
                "haru-tasks://task/0001"
            } else {
                "[Source](haru-tasks://task/0000)"
            };
            json!({"id":format!("{i:04}"),"dependencies":prerequisites,"body":body})
        })
        .collect();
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
        assert!(g.edges.len() >= LIMIT - 1);
        assert!(g.critical_minutes.is_none());
        for edge in &g.edges {
            assert!(edge.points.len() >= 2);
            assert!(edge
                .points
                .iter()
                .all(|[x, y]| *x >= 0. && *y >= 0. && *x <= g.width && *y <= g.height));
        }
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

#[test]
fn blockers_and_all_projection_are_distinct() {
    let rows = vec![
        json!({"id":"p","kind":"project","name":"Ship","planning":{"stages":[{"id":"proof","category":"started"}]}}),
        json!({"id":"a","collectionID":"p","body":"haru-tasks://task/c","status":"proof"}),
        json!({"id":"b","collectionID":"p","dependencies":["a"]}),
        json!({"id":"c","collectionID":"p","dependencies":["b","d"],"parentID":"a"}),
        json!({"id":"d","completed":2}),
    ];
    let graph = run(
        Domain::Tasks,
        &rows,
        json!({"focus":"c","projection":"dependencies"}),
    );
    assert_eq!(graph.edges.iter().filter(|e| e.blocking).count(), 2);
    assert_eq!(graph.nodes[0].state, NodeState::InProgress);
    let links = run(
        Domain::Tasks,
        &rows,
        json!({"projectID":"p","projection":"all"}),
    );
    assert!(links.edges.iter().any(|e| e.kind == Relation::References));
    assert!(links
        .edges
        .iter()
        .any(|e| e.kind == Relation::ParentOf && e.source == "Tasks/p"));
    assert!(links.order.is_empty());
    assert!(links.conflicts.is_empty());
}
