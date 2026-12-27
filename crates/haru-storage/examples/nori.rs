use haru_model::{Domain, Result};
use haru_storage::Store;
use serde_json::json;
use std::{collections::HashMap, time::Instant};

fn main() -> Result<()> {
    let mut store = Store::open(":memory:", Domain::Notes)?;
    let docs: HashMap<_, _> = include_str!("../../../tests/search/nori/corpus.tsv")
        .lines()
        .map(|l| {
            let (id, body) = l.split_once('\t').unwrap();
            (body, id)
        })
        .collect();
    let input: Vec<_> = include_str!("../../../tests/search/nori/corpus.tsv")
        .lines()
        .map(|line| json!({"id":uuid::Uuid::new_v4().to_string(),"title":"","body":line.split_once('\t').unwrap().1}))
        .collect();
    let rows = store.capture(&json!({"now":1,"data":json!(input).to_string()}))?;
    let labels: HashMap<_, _> = rows
        .iter()
        .map(|row| {
            (
                row["id"].as_str().unwrap(),
                docs[row["body"].as_str().unwrap()],
            )
        })
        .collect();
    assert_eq!(labels.len(), docs.len());
    for pass in 0..25 {
        for line in include_str!("../../../tests/search/nori/queries.tsv").lines() {
            let q = line.split_once('\t').unwrap().0;
            let start = Instant::now();
            let ids: Vec<_> = store
                .search(q)?
                .iter()
                .map(|id| labels[id.as_str()])
                .collect();
            let ns = start.elapsed().as_nanos();
            if pass >= 5 {
                println!("{q}\t{ns}\t{}", ids.join(","));
            }
        }
    }
    Ok(())
}
