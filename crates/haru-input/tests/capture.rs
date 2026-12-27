use haru_api::{Domain, Domain::*, Input};
use haru_input::analyze;
use serde_json::{json, Value};
fn plan(domain: Domain, args: Value) -> Value {
    let mut v = json!({"surface":"capture","zone":"Asia/Seoul","candidates":[
 {"name":"개발","id":"tag","kind":"tag","domain":"Tasks"},
 {"name":"Deep Work","id":"work","kind":"destination","domain":"Tasks"},
 {"name":"Private","id":"private","kind":"reference","domain":"Journal"},
 {"name":"Review Haru","id":"note","kind":"reference","domain":"Tasks","tags":["tag"],"destination":"work"}]});
    v.as_object_mut()
        .unwrap()
        .extend(args.as_object().unwrap().clone());
    let q: Input = serde_json::from_value(v).unwrap();
    analyze(domain, &q, "2026-12-27T01:00:00Z".parse().unwrap()).unwrap()
}
#[test]
fn multilingual() {
    let p = plan(
        Tasks,
        json!({"body":"배포 ~\"Deep Work\" #개발 !1 내일 오후 3시 by Friday for 45min remind me 10min before"}),
    );
    assert_eq!(p["title"], "배포", "{p}");
    let f = &p["fields"];
    assert_eq!(f["priority"], 3);
    assert_eq!(f["collectionID"], "work");
    assert_eq!(f["tagIDs"], json!(["tag"]));
    assert_eq!(f["duration"], 45);
    let at = chrono::DateTime::parse_from_rfc3339("2026-12-28T15:00:00+09:00")
        .unwrap()
        .timestamp()
        - 978307200;
    assert_eq!(f["planned"], at);
    assert_eq!(f["reminder"], at - 600);
    assert!(f["date"].as_i64().unwrap() > at);
}
#[test]
fn safe_prose() {
    for body in [
        "Learn C# #123 #FFFFFF user@example.com https://example.com/#개발 Wow! ~/.config",
        "literal \\#개발 \\!1",
        "Read `#개발 !high tomorrow`",
        "Review\n```\n!1 tomorrow\n```",
        "Draft #unknown at 3pm",
    ] {
        let p = plan(Tasks, json!({"body":body}));
        assert_eq!(p["title"], body);
        assert_eq!(p["fields"], json!({}));
    }
    for d in [Notes, Journal, Tasks] {
        let p = plan(d, json!({"surface":"body","body":"Meet tomorrow !1 #개발"}));
        assert_eq!(p["fields"], json!({}));
    }
}
#[test]
fn composing_and_offsets() {
    let p = plan(Tasks, json!({"body":"😃 #ㄱㅂ"}));
    assert_eq!(p["start"], 3);
    assert_eq!(p["length"], 3);
    assert_eq!(p["matches"][0]["id"], "tag");
    let p = plan(Tasks, json!({"body":"😃 #ㄱㅂ","marked":true}));
    assert_eq!(p["matches"], json!([]));
    let p = plan(Tasks, json!({"body":"😃 !1 내일","dismissed":[3]}));
    assert_eq!(p["title"], "😃 !1");
    let p = plan(Tasks, json!({"body":"#개 later","caret":2}));
    assert_eq!(p["matches"][0]["id"], "tag");
}
#[test]
fn private_suggestions() {
    for d in [Notes, Tasks] {
        let p = plan(d, json!({"body":"[[Pri"}));
        assert_eq!(p["matches"], json!([]));
    }
    let p = plan(Journal, json!({"body":"[[Rev"}));
    assert_eq!(p["matches"], json!([]));
    let p = plan(Tasks, json!({"body":"Review Haru"}));
    assert_eq!(p["suggestions"][0]["kind"], "duplicate");
    assert_eq!(p["suggestions"].as_array().unwrap().len(), 3);
}
#[test]
fn recurrence() {
    for (en, ko, unit) in [
        ("every Monday", "매주 월요일", "week"),
        ("every other week", "격주", "week"),
        (
            "last Friday of every month",
            "매월 마지막 금요일",
            "lastWeekday",
        ),
    ] {
        let check = |text| plan(Tasks, json!({"body":format!("Review {text}")}));
        let p = check(en);
        assert_eq!(p["fields"]["recurrence"]["unit"], unit);
        assert_eq!(p["fields"], check(ko)["fields"]);
        assert_eq!(p["title"], "Review");
    }
}
#[test]
fn search() {
    let p = plan(
        Notes,
        json!({"body":"notes with files tomorrow","surface":"search"}),
    );
    assert_eq!(p["title"], "notes");
    assert_eq!(p["fields"]["filesOnly"], true);
    assert_eq!(
        p["fields"]["end"].as_i64().unwrap() - p["fields"]["start"].as_i64().unwrap(),
        86400
    );
}
#[test]
fn compound_dismissal_and_dependency() {
    let p = plan(
        Tasks,
        json!({"body":"Ship by Friday /blocked:\"Review Haru\"","dismissed":[5]}),
    );
    assert_eq!(p["title"], "Ship by Friday");
    assert_eq!(p["fields"], json!({"dependencies":["note"]}));
}
#[test]
fn malformed_caret_and_dst_gap() {
    for args in [
        json!({"body":"😃","caret":1}),
        json!({"body":"Plan today at 2:30am","zone":"America/New_York"}),
    ] {
        let mut v = args;
        v["surface"] = json!("capture");
        let q = serde_json::from_value(v).unwrap();
        assert!(analyze(Tasks, &q, "2026-03-08T12:00:00Z".parse().unwrap()).is_err());
    }
}
#[test]
fn interval_and_workday_capture() {
    for (text, unit, n) in [
        ("매일 읽기", "day", 1),
        ("read every 3 months", "month", 3),
        ("평일마다 읽기", "weekdays", 1),
        ("read every weekday at 14:30", "weekdays", 1),
    ] {
        let p = plan(Tasks, json!({"body":text}));
        let r = &p["fields"]["recurrence"];
        assert_eq!(r["unit"], unit, "{p}");
        assert_eq!(r["interval"], n);
        if unit == "weekdays" {
            assert_eq!(r["days"], 31);
        }
    }
}
