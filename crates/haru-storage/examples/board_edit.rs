//! Isolate the commit cost from input delivery and rendering.
use haru_model::{Domain, Result};
use haru_storage::Store;
use serde_json::{json, Value};
use std::time::Instant;

fn main() -> Result<()> {
    let reload = std::env::args().any(|arg| arg == "--reload");
    let transform = std::env::args().any(|arg| arg == "--transform");
    for count in [20, 200, 2000] {
        for targeted in [false, true] {
            measure(count, targeted, false, false)?;
        }
        if reload {
            measure(count, true, true, false)?;
        }
        if transform {
            measure(count, true, false, true)?;
        }
    }
    Ok(())
}

fn measure(count: i32, targeted: bool, reload: bool, transform: bool) -> Result<()> {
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
    // Holding the prior revision forces the store to read the next base from SQLite.
    let mut retained = None;
    let mut times = vec![];
    for step in 0..22 {
        note["revision"] = Value::from(step + 2);
        note["modified"] = Value::from(step + 11);
        for key in ["c0", "c1", "s0"] {
            note["board"][key]["y"] = json!(step + 25);
        }
        let mut positions = json!({"positions":{
            "c0":[12,step+25], "c1":[272,step+25], "s0":[12,step+25]
        }});
        if transform {
            let mut put = json!({});
            for key in ["c0", "c1", "s0"] {
                let mut card = note["board"][key].clone();
                card["groupID"] = json!("group");
                card["rotation"] = json!(step as f64 * 0.05);
                card["scale"] = json!(1. + step as f64 / 100.);
                put[key] = card;
            }
            positions = json!({"put":put});
        }
        let start = Instant::now();
        if targeted && step > 0 {
            let (row, _) =
                db.edit_board("n", step + 1, &positions, (step + 11) as f64, &json!({}))?;
            if reload {
                retained = Some(row);
            }
        } else {
            db.save_properties(&note, &json!({}))?;
        }
        if step >= 2 {
            times.push(start.elapsed().as_secs_f64() * 1000.);
        }
    }
    drop(retained);
    assert_eq!(db.get("n")?["board"]["c0"]["y"].as_f64(), Some(46.));
    times.sort_by(f64::total_cmp);
    println!(
        "{} {} objects, 20 saves, p50 {:.2} ms p95 {:.2} ms",
        if transform {
            "edit_board_transform"
        } else if reload {
            "edit_board_reload"
        } else if targeted {
            "edit_board"
        } else {
            "save_properties"
        },
        count * 3 / 2,
        times[9],
        times[18]
    );
    Ok(())
}
