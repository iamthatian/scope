//! Run with cargo run --release -p haru-model --example graph_bench -- [iterations]
use haru_api::{Domain, Graph};
use haru_model::graph::snapshot;
use serde_json::json;
use std::{hint::black_box, time::Instant};

fn main() {
    let runs: usize = std::env::args()
        .nth(1)
        .map(|x| x.parse().unwrap())
        .unwrap_or(21);
    assert!(runs > 0);
    println!("case,nodes,edges,cold_ms,p50_ms,p95_ms,points,overlaps");
    for (name, count) in [
        ("small", 12),
        ("branch", 100),
        ("vertical", 100),
        ("chain", 500),
        ("wide", 500),
        ("sparse", 500),
        ("backlinks", 1000),
        ("focused", 1000),
    ] {
        let rows: Vec<_> = (0..count)
            .map(|i: usize| {
                let deps = match name {
                    "wide" if i > 0 => vec![0],
                    "chain" | "focused" if i > 0 => vec![i - 1],
                    "small" | "vertical" | "branch" if i >= 4 => {
                        vec![i - 4, if i % 4 == 3 { i - 7 } else { i - 3 }]
                    }
                    _ => vec![],
                };
                let deps: Vec<_> = deps.iter().map(|d| format!("{d:04}")).collect();
                let body = if name == "backlinks" {
                    format!("See [task](haru-tasks://task/{:04})", usize::from(i == 0))
                } else {
                    String::new()
                };
                json!({
                    "id": format!("{i:04}"), "title": format!("Task {i}"),
                    "dependencies": deps, "body": body, "duration": 15
                })
            })
            .collect();
        let query: Graph = serde_json::from_value(match name {
            "vertical" => json!({"flow":"vertical"}),
            "backlinks" => json!({"projection":"backlinks"}),
            "focused" => json!({"focus":"0500","depth":3}),
            _ => json!({}),
        })
        .unwrap();
        let measure = || {
            let start = Instant::now();
            let g = black_box(snapshot(Domain::Tasks, black_box(&rows), &query, vec![]).unwrap());
            (start.elapsed().as_secs_f64() * 1000., g)
        };
        let (cold, g) = measure();
        let mut samples = Vec::new();
        for _ in 0..runs {
            let (ms, again) = measure();
            samples.push(ms);
            assert_eq!(g.nodes.len(), again.nodes.len());
            assert_eq!(g.edges.len(), again.edges.len());
            assert!(g
                .nodes
                .iter()
                .zip(&again.nodes)
                .all(|(a, b)| (a.x, a.y) == (b.x, b.y)));
            assert!(g
                .edges
                .iter()
                .zip(&again.edges)
                .all(|(a, b)| a.points == b.points));
        }
        samples.sort_by(f64::total_cmp);
        let overlaps = g
            .nodes
            .iter()
            .enumerate()
            .map(|(i, a)| {
                g.nodes[..i]
                    .iter()
                    .filter(|b| {
                        (a.x - b.x).abs() < g.card_width && (a.y - b.y).abs() < g.card_height
                    })
                    .count()
            })
            .sum::<usize>();
        println!(
            "{name},{},{},{cold:.3},{:.3},{:.3},{},{}",
            g.nodes.len(),
            g.edges.len(),
            samples[runs / 2],
            samples[(runs * 95).div_ceil(100) - 1],
            g.edges.iter().map(|e| e.points.len()).sum::<usize>(),
            overlaps
        );
    }
}
