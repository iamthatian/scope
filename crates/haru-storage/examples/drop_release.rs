use haru_model::Domain;
use haru_storage::Store;
use serde_json::{json, Value};
use std::time::Instant;
fn main() {
    for n in [50, 250, 1000] {
        let ids: Vec<_> = (0..n).map(|i| format!("t{i}")).collect();
        let mut db = Store::open(":memory:", Domain::Tasks).unwrap();
        for (i, id) in ids.iter().enumerate() {
            db.save(&json!({"id":id,"title":"Example task","body":"","project":"","links":[],"created":100.0,"modified":100.0,"revision":1,"pinned":false,"trashed":false,"position":i,"boardRank":i})).unwrap();
        }
        for dist in [1, n - 1] {
            let mut times = vec![];
            for j in 0..12 {
                let mut order = ids.clone();
                if j % 2 == 1 {
                    order.remove(0);
                    order.insert(dist, ids[0].clone());
                }
                let req = json!({"command":"move","now":200.0+j as f64,"targets":[{"id":"t0","revision":db.get("t0").unwrap()["revision"]}],"value":{"orderField":"position","siblingIDs":order,"anchorID":ids[if j%2==0{dist}else{1}],"after":j%2==0}});
                let start = Instant::now();
                let token = db.change_selection(&req, true).unwrap();
                let ms = start.elapsed().as_secs_f64() * 1000.;
                let changed = serde_json::from_str::<Vec<Value>>(&token).unwrap().len();
                if j == 0 {
                    println!("first {n} distance {dist}: {changed} rows {ms:.2}ms");
                }
                let moved = db.get("t0").unwrap()["position"].as_u64().unwrap();
                let anchor = db.get(&ids[if j % 2 == 0 { dist } else { 1 }]).unwrap()["position"]
                    .as_u64()
                    .unwrap();
                assert_eq!(moved > anchor, j % 2 == 0);
                if j >= 2 {
                    times.push(ms);
                }
            }
            times.sort_by(f64::total_cmp);
            println!(
                "n {n} dist {dist} median {:.2}ms max {:.2}ms",
                (times[4] + times[5]) / 2.,
                times[9]
            );
        }

        for mode in ["rank", "boardRank", "schedule"] {
            let mut times = vec![];
            for j in 0..if mode == "rank" { 1 } else { 7 } {
                let mut order = ids.clone();
                if j % 2 == 1 {
                    order.swap(0, 1);
                }
                let req = if mode == "boardRank" {
                    let after = j % 2 == 0;
                    json!({"command":"move","now":300.0+j as f64,
                        "targets":[{"id":"t0","revision":db.get("t0").unwrap()["revision"]}],
                        "value":{"orderField":"boardRank","siblingIDs":order,"anchorID":"t1","after":after}})
                } else {
                    let spec = if mode == "rank" {
                        json!({"orderField":"rank","siblingIDs":ids,"anchorID":"t1","after":true})
                    } else {
                        json!({"schedule":100000.0+j as f64*86400.})
                    };
                    json!({"command":"move","now":400.0+j as f64,"targets":[{"id":"t0","revision":db.get("t0").unwrap()["revision"]}],"value":spec})
                };
                let start = Instant::now();
                let token = db.change_selection(&req, true).unwrap();
                let ms = start.elapsed().as_secs_f64() * 1000.;
                let changed = serde_json::from_str::<Vec<Value>>(&token).unwrap().len();
                if j == 0 {
                    println!("{n} {mode} undo {changed}");
                }
                times.push(ms);
            }
            times.sort_by(f64::total_cmp);
            println!("{mode} {:.2}ms", times[times.len() / 2]);
        }
    }
}
