//! Isolate the commit cost from input delivery and rendering.
use haru_model::{Domain, Result};
use haru_storage::Store;
use serde_json::{json, Value};
use std::time::Instant;

fn main() -> Result<()> {
    for count in [20, 200, 2000] {
        let mut db = Store::open(":memory:", Domain::Notes)?;
        let mut note = db
            .capture(&json!({
                "now": 10, "data": json!([{"id":"n","title":"Sketch","body":"body"}]).to_string()
            }))?
            .remove(0);
        let mut board = json!({});
        for i in 0..count {
            let x = (i % 50) * 260 + 12;
            let y = (i / 50) * 214 + 12;
            let key = format!("c{i}");
            board[&key] = json!({"x":x,"y":y,"text":"Idea"});
            if i % 50 != 49 && i + 1 < count {
                board[&key]["target"] = json!(format!("c{}", i + 1));
            }
            if i % 2 == 0 {
                board[format!("s{i}")] = json!({"x":x,"y":y+156,"text":"","weight":6,
                    "pigment":"blue","ink": (0..64).map(|j| [j*3,10+j%20]).collect::<Vec<_>>(),
                    "pressure":(0..64).map(|j| j as f64/63.).collect::<Vec<_>>()});
            }
        }
        note["board"] = board;
        let mut times = vec![];
        for step in 0..22 {
            note["revision"] = Value::from(step + 2);
            note["modified"] = Value::from(step + 11);
            for key in ["c0", "c1", "s0"] {
                note["board"][key]["y"] = json!(step + 25);
            }
            let start = Instant::now();
            db.save_properties(&note, &json!({}))?;
            if step >= 2 {
                times.push(start.elapsed().as_secs_f64() * 1000.);
            }
        }
        assert_eq!(db.get("n")?["board"]["c0"]["y"], 46);
        times.sort_by(f64::total_cmp);
        println!(
            "{} objects, 20 saves, p50 {:.2} ms p95 {:.2} ms",
            count * 3 / 2,
            times[9],
            times[18]
        );
    }
    Ok(())
}
