use chrono::DateTime;
use haru_api::Domain;
use serde_json::{json, Value};

fn run(text: &str, locale: &str) -> Value {
    let input=serde_json::from_value(json!({"body":format!("📌 X {text}"),"zone":"Asia/Seoul","locale":locale,"surface":"capture"})).unwrap();
    haru_input::analyze(
        Domain::Tasks,
        &input,
        "2026-12-27T01:00:00Z".parse().unwrap(),
    )
    .unwrap()
}
fn stamp(s: &str) -> i64 {
    DateTime::parse_from_rfc3339(s).unwrap().timestamp() - 978307200
}
#[test]
fn all_languages() {
    let mut errors = Vec::new();
    let mut count = 0;
    for line in include_str!("languages.tsv")
        .lines()
        .filter(|l| !l.starts_with('#'))
    {
        let cols: Vec<_> = line.split('|').collect();
        let [code, tomorrow, alarm, weekly, relative, absolute, interval, deadline] = cols[..]
        else {
            panic!("{line}")
        };
        count += 1;
        let at = stamp("2026-12-28T15:30:00+09:00");
        let next = stamp("2026-12-28T00:00:00+09:00");
        for (text, expected) in [
            (
                format!("{tomorrow} {alarm}"),
                json!({"planned":at,"reminder":at-600}),
            ),
            (
                weekly.to_owned(),
                json!({"planned":next,"recurrence":{"unit":"week","interval":1,"days":1}}),
            ),
            (relative.to_owned(), json!({"planned":next+2*86400})),
            (
                absolute.to_owned(),
                json!({"planned":stamp("2027-01-05T00:00:00+09:00")}),
            ),
            (
                interval.to_owned(),
                json!({"recurrence":{"unit":"week","interval":2}}),
            ),
            (
                deadline.to_owned(),
                json!({"date":stamp("2027-01-01T00:00:00+09:00")}),
            ),
        ] {
            let p = run(&text, code);
            let f = &p["fields"];
            let mut valid = p["title"] == "📌 X";
            for (k, v) in expected.as_object().unwrap() {
                if k == "recurrence" {
                    for (field, value) in v.as_object().unwrap() {
                        valid &= &f[k][field] == value
                    }
                    valid &= f[k]["anchor"] == f["planned"]
                        && f[k]["cursor"] == f["planned"]
                        && f[k]["zone"] == "Asia/Seoul";
                } else {
                    valid &= &f[k] == v
                }
            }
            if !valid {
                errors.push(format!("{code} {text} -> {} {f}", p["title"]))
            }
        }
    }
    assert_eq!(count, 17);
    assert!(errors.is_empty(), "{}", errors.join("\n"));
}

#[test]
fn standalone_times_and_elapsed_offsets() {
    for phrase in ["45분 후", "in 45 minutes"] {
        assert_eq!(
            run(phrase, "ko")["fields"],
            json!({"planned":stamp("2026-12-27T10:45:00+09:00")})
        );
    }
    assert_eq!(
        run("3시 45분", "ko")["fields"]["planned"],
        stamp("2026-12-28T03:45:00+09:00")
    );
    assert_eq!(
        run("at 3pm", "en")["fields"]["planned"],
        stamp("2026-12-27T15:00:00+09:00")
    );
}
