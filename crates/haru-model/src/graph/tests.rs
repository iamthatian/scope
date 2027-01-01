use super::*;
use serde_json::json;
fn run(domain: Domain, rows: &[Value], q: Value) -> Snapshot {
    snapshot(domain, rows, &serde_json::from_value(q).unwrap(), vec![]).unwrap()
}

#[test]
fn directional_focus_and_critical_path() {
    let mut rows = vec![
        json!({"id":"a","estimate":10,"completed":1}),
        json!({"id":"b","estimate":5,"dependencies":["a"]}),
        json!({"id":"c","estimate":20,"dependencies":["a"]}),
        json!({"id":"d","estimate":15,"dependencies":["c","b","a"]}),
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
    rows[0]["estimate"] = Value::Null;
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

#[test]
fn lexical_back_edges_are_stable_across_overlapping_cycles() {
    let mut rows = vec![
        json!({"id":"a","dependencies":["d","a","c"]}),
        json!({"id":"b","dependencies":["c","a","a"]}),
        json!({"id":"c","dependencies":["b","a"]}),
        json!({"id":"d","dependencies":["b","c"]}),
    ];
    for _ in 0..2 {
        let graph = Dependencies::new(&rows);
        assert_eq!(
            graph.conflicts,
            BTreeMap::from([
                ("a", BTreeSet::from(["a", "c", "d"])),
                ("b", BTreeSet::from(["c"])),
            ])
        );
        rows.reverse();
        for row in &mut rows {
            row["dependencies"].as_array_mut().unwrap().reverse();
        }
    }
}

#[test]
fn cycle_resolution_precedes_the_render_limit() {
    let rows: Vec<_> = (0..10_000)
        .map(|i| {
            json!({
                "id":format!("{i:05}"), "dependencies":[format!("{:05}", (i+9999)%10000)]
            })
        })
        .collect();
    assert_eq!(
        Dependencies::new(&rows).conflicts,
        BTreeMap::from([("00000", BTreeSet::from(["09999"]))])
    );
}

#[test]
fn dagre_routes_follow_card_boundaries_in_both_orientations() {
    let mut rows = vec![
        json!({"id":"_root"}),
        json!({"id":"b","dependencies":["_root"]}),
        json!({"id":"c","dependencies":["_root"]}),
        json!({"id":"d","dependencies":["_root","b","c"]}),
        json!({"id":"isolated"}),
    ];
    for vertical in [false, true] {
        let q = json!({"flow":if vertical {"vertical"} else {"horizontal"}});
        let g = run(Domain::Tasks, &rows, q.clone());
        assert!(g.edges.iter().any(|edge| edge.points.len() > 3));
        let nodes: BTreeMap<_, _> = g.nodes.iter().map(|n| (&n.key, n)).collect();
        for edge in &g.edges {
            let a = nodes[&edge.source];
            let b = nodes[&edge.target];
            assert!(if vertical {
                a.y + g.card_height < b.y
            } else {
                a.x + g.card_width < b.x
            });
            let start = edge.points[0];
            let end = *edge.points.last().unwrap();
            if vertical {
                assert_eq!((start[1], end[1]), (a.y + g.card_height, b.y));
            } else {
                assert_eq!((start[0], end[0]), (a.x + g.card_width, b.x));
            }
            for (n, [x, y]) in [(a, start), (b, end)] {
                let dx = ((x - n.x) / g.card_width - 0.5).abs();
                let dy = ((y - n.y) / g.card_height - 0.5).abs();
                assert!((dx.max(dy) - 0.5).abs() < 1e-6, "{edge:?}");
            }
        }
        rows[0]["title"] = json!("New title");
        rows[0]["completed"] = json!(1);
        let changed = run(Domain::Tasks, &rows, q);
        assert_eq!(changed.nodes[0].title, "New title");
        assert_eq!(changed.nodes[0].state, NodeState::Completed);
        for (a, b) in g.nodes.iter().zip(&changed.nodes) {
            assert_eq!((a.x, a.y), (b.x, b.y));
        }
    }
    rows[1]["dependencies"] = json!(["c"]);
    let changed = run(Domain::Tasks, &rows, json!({"flow":"vertical"}));
    assert!(changed.nodes[2].y < changed.nodes[1].y);
}

#[test]
fn dense_route_expansion_can_be_narrowed_without_losing_dependencies() {
    let rows: Vec<_> = (0..40)
        .map(|i| {
            let dependencies: Vec<_> = (0..i).map(|j| j.to_string()).collect();
            json!({"id":i.to_string(),"dependencies":dependencies})
        })
        .collect();
    let all = serde_json::from_value(json!({})).unwrap();
    let err = snapshot(Domain::Tasks, &rows, &all, vec![]).unwrap_err();
    assert!(err.to_string().contains("Focus on a task"));
    let focused = run(
        Domain::Tasks,
        &rows,
        json!({"focus":"3","direction":"incoming"}),
    );
    assert_eq!(focused.edges.len(), 6);
    assert!(focused.conflicts.is_empty());
}

#[test]
fn cold_layout_is_stable_when_alignment_widths_tie() {
    let incoming: &[&[usize]] = &[
        &[],
        &[],
        &[],
        &[],
        &[],
        &[3],
        &[4],
        &[2, 4, 6],
        &[7],
        &[],
        &[4, 6],
        &[4, 6, 10],
        &[7],
        &[7],
        &[2, 4, 8, 10, 12],
        &[8],
        &[3, 15],
        &[5, 11],
    ];
    let mut rows: Vec<_> = incoming
        .iter()
        .enumerate()
        .map(|(i, dependencies)| {
            let ids: Vec<_> = dependencies.iter().map(usize::to_string).collect();
            json!({"id":i.to_string(), "dependencies":ids})
        })
        .collect();
    let expected = serde_json::to_value(run(Domain::Tasks, &rows, json!({}))).unwrap();
    for _ in 0..4 {
        rows.reverse();
        run(Domain::Tasks, &rows, json!({"flow":"vertical"}));
        assert_eq!(
            expected,
            serde_json::to_value(run(Domain::Tasks, &rows, json!({}))).unwrap()
        );
    }
}

#[test]
fn pinned_notes_join_the_backlink_graph_and_unpin_removes_edge() {
    let mut rows = vec![
        json!({"id":"a","board":{"pin":{"note":"B"},"again":{"note":"b"},"photo":{"image":"hash"}}}),
        json!({"id":"b","title":"Target"}),
    ];
    let query = json!({"projection":"backlinks","focus":"b","direction":"incoming"});
    let g = run(Domain::Notes, &rows, query.clone());
    assert_eq!(g.edges.len(), 1);
    assert_eq!(g.edges[0].source, "Notes/a");
    assert_eq!(g.edges[0].target, "Notes/b");
    assert_eq!(g.edges[0].context.as_deref(), Some("Pinned on whiteboard"));
    rows[0]["board"] = json!({});
    assert!(run(Domain::Notes, &rows, query).edges.is_empty());
}

#[test]
fn optimized_geometry_matches_full_dagre() {
    use dagre_rust::{
        Align, EdgeLabel, GraphLabel, LayoutGraph, LayoutOpts, NodeLabel, RankDir, Ranker,
    };
    // Keep the public full pipeline as an independent reference for our
    // abbreviated passes. Include non-lexical dependency order and long edges.
    for deps in [
        ["", "", "", "", ""],
        ["c", "d", "b", "e", ""],
        ["d", "d", "d", "", "d"],
        ["", "a", "a", "abc", "bd"],
        ["", "a", "a", "c", ""],
    ] {
        let rows: Vec<_> = deps
            .iter()
            .zip('a'..='e')
            .map(
                |(parents, id)| json!({"id":id,"dependencies":parents.chars().collect::<Vec<_>>()}),
            )
            .collect();
        for vertical in [false, true] {
            let g = run(
                Domain::Tasks,
                &rows,
                json!({"flow":if vertical {"vertical"} else {"horizontal"}}),
            );
            let mut dag = LayoutGraph::new();
            dag.set_graph(GraphLabel {
                rankdir: if vertical { RankDir::TB } else { RankDir::LR },
                rankdir_explicit: true,
                align: Some(Align::UL),
                ranker: Ranker::LongestPath,
                ranksep: if vertical { 60. } else { 74. },
                nodesep: if vertical { 24. } else { 30. },
                marginx: 44.,
                marginy: 44.,
                ..Default::default()
            });
            let ids: BTreeMap<_, _> = g
                .nodes
                .iter()
                .enumerate()
                .map(|(i, n)| (&n.key, format!("n{i}")))
                .collect();
            for n in &g.nodes {
                dag.set_node(
                    &ids[&n.key],
                    Some(NodeLabel {
                        width: g.card_width,
                        height: g.card_height,
                        ..Default::default()
                    }),
                );
            }
            for e in &g.edges {
                dag.set_edge(
                    &ids[&e.source],
                    &ids[&e.target],
                    Some(EdgeLabel::default()),
                    None,
                );
            }
            dagre_rust::layout_with_opts(
                &mut dag,
                &LayoutOpts {
                    disable_optimal_order_heuristic: deps.iter().all(|d| d.len() <= 1),
                },
            );
            assert_eq!((g.width, g.height), (dag.graph().width, dag.graph().height));
            for n in &g.nodes {
                let p = dag.node(&ids[&n.key]).unwrap();
                assert_eq!(
                    (n.x, n.y),
                    (
                        p.x.unwrap() - g.card_width / 2.,
                        p.y.unwrap() - g.card_height / 2.
                    )
                );
            }
            for e in &g.edges {
                let route = &dag
                    .edge(&ids[&e.source], &ids[&e.target], None)
                    .unwrap()
                    .points;
                assert_eq!(route.len(), e.points.len());
                for (i, p) in route.iter().enumerate() {
                    let mut expected = [p.x, p.y];
                    if i == 0 || i + 1 == route.len() {
                        let key = if i == 0 { &e.source } else { &e.target };
                        let n = g.nodes.iter().find(|n| &n.key == key).unwrap();
                        expected = if vertical {
                            [
                                p.x.clamp(n.x + 12., n.x + g.card_width - 12.),
                                if i == 0 { n.y + g.card_height } else { n.y },
                            ]
                        } else {
                            [
                                if i == 0 { n.x + g.card_width } else { n.x },
                                p.y.clamp(n.y + 12., n.y + g.card_height - 12.),
                            ]
                        };
                    }
                    assert_eq!(expected, e.points[i]);
                }
            }
        }
    }
}

proptest::proptest! {
    #[test]
    fn dependency_cycle_order(size in 2usize..10, shift in 0usize..10) {
        let mut rows: Vec<_> = (0..size).map(|i| json!({
            "id": i.to_string(), "dependencies": [((i+1)%size).to_string()]
        })).collect();
        let project = |items: &[Value]| serde_json::to_value(run(Domain::Tasks, items, json!({}))).unwrap();
        let expected = project(&rows);
        rows.rotate_left(shift % size);
        rows.reverse();
        assert_eq!(project(&rows), expected);
    }
}

#[test]
fn dependency_projection_snapshot() {
    let view = run(
        Domain::Tasks,
        &[
            json!({"id":"a","duration":10,"completed":1}),
            json!({"id":"b","duration":5,"dependencies":["a"]}),
            json!({"id":"c","duration":20,"dependencies":["a"]}),
            json!({"id":"d","duration":15,"dependencies":["c","b","a"]}),
        ],
        json!({}),
    );
    insta::assert_snapshot!(format!("ready {}\npath {}\nminutes {}", view.ready.join(", "),
        view.critical_path.join(" -> "), view.critical_minutes.unwrap()), @r"
    ready Tasks/b, Tasks/c
    path Tasks/a -> Tasks/c -> Tasks/d
    minutes 45
    ");
}

#[test]
fn spatial_clients_get_semantics_without_project_stars_or_routes() {
    let rows = vec![
        json!({"id":"p","kind":"project","name":"Ship"}),
        json!({"id":"a","collectionID":"p","duration":5}),
        json!({"id":"b","collectionID":"p","duration":10,"dependencies":["a"],"parentID":"a"}),
        json!({"id":"c","collectionID":"p"}),
    ];
    let graph = run(
        Domain::Tasks,
        &rows,
        json!({"flow":"spatial","focus":"b","projection":"all"}),
    );
    assert_eq!(graph.nodes.len(), 2);
    assert_eq!(graph.edges.len(), 2);
    assert!(graph.edges.iter().all(|edge| edge.points.is_empty()));
    let dag = run(
        Domain::Tasks,
        &rows,
        json!({"flow":"spatial","focus":"b","projection":"dependencies"}),
    );
    assert_eq!(dag.order, ["Tasks/a", "Tasks/b"]);
    assert_eq!(dag.critical_minutes, Some(15));
}
