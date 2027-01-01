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
    assert_eq!(f["estimate"], 45);
    let due = chrono::DateTime::parse_from_rfc3339("2027-01-01T00:00:00+09:00")
        .unwrap()
        .timestamp()
        - 978307200;
    assert_eq!(f["taskDate"]["start"], due);
    assert_eq!(f["reminder"], due - 600);
    assert!(f.get("planned").is_none() && f.get("date").is_none());
}
#[test]
fn safe_prose() {
    for body in [
        "Learn C# #123 #FFFFFF user@example.com https://example.com/#개발 Wow! ~/.config",
        "literal \\#개발 \\!1",
        "Read `#개발 !high tomorrow`",
        "Review\n```\n!1 tomorrow\n```",
        "Draft #unknown at 25pm",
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
fn late_exact_name_outranks_first_eight_prefixes() {
    let mut candidates: Vec<_> = (0..20)
        .map(
            |n| json!({"domain":"Tasks","kind":"tag","id":n.to_string(),"name":format!("dev {n}")}),
        )
        .collect();
    candidates.push(json!({"domain":"Tasks","kind":"tag","id":"exact","name":"DEV"}));
    let p = plan(Tasks, json!({"body":"#dev","candidates":candidates}));
    assert_eq!(p["matches"].as_array().unwrap().len(), 8);
    assert_eq!(p["matches"][0]["id"], "exact");
    assert_eq!(p["matches"][1]["id"], "0");
}

#[test]
fn localized_durations() {
    for phrase in [
        "45분",
        "45 분",
        "45분 동안",
        "45분동안",
        "45min",
        "45 mins",
        "for 45 minutes",
        "４５分",
        "45分間",
        "45分钟",
        "45分鐘",
        "durante 45 minutos",
        "pendant 45 minutes",
        "für 45 Minuten",
        "per 45 minuti",
        "45 minuten",
        "45 минут",
        "٤٥ دقيقة",
        "४५ मिनट",
        "45 phút",
        "๔๕ นาที",
        "45 dakika",
        "45 menit",
    ] {
        let p = plan(Tasks, json!({"body":format!("📚 공부 {phrase}")}));
        assert_eq!(p["fields"]["estimate"], 45, "{p} {phrase}");
        assert_eq!(p["title"], "📚 공부");
        assert_eq!(p["spans"][0]["start"], 6);
        assert_eq!(p["spans"][0]["text"], phrase);
    }
    for phrase in [
        "1시간30분",
        "1시간 30분",
        "1 시간 30 분",
        "1h30m",
        "1h 30min",
        "1 hour and 30 minutes",
        "1時間30分",
        "１時間 ３０分",
        "1小时30分钟",
        "1小時30分鐘",
        "1 Stunde und 30 Minuten",
        "1 heure et 30 minutes",
        "1 hora y 30 minutos",
    ] {
        let p = plan(Tasks, json!({"body":format!("Run {phrase}")}));
        assert_eq!(p["fields"]["estimate"], 90, "{phrase} {p}");
        assert_eq!(p["title"], "Run");
        assert_eq!(p["spans"][0]["text"], phrase);
        assert_eq!(
            plan(
                Tasks,
                json!({"body":format!("Run {phrase}"),"dismissed":[4]})
            )["fields"],
            json!({})
        );
    }
}

#[test]
fn local_clock_duration_and_reminder_are_distinct() {
    let expected = chrono::DateTime::parse_from_rfc3339("2026-12-28T15:45:00+09:00")
        .unwrap()
        .timestamp()
        - 978307200;
    for clock in ["오후 3시 45분", "오후 3시45분", "at 3:45pm"] {
        for reminder in [
            "10분 전 알림",
            "10분전알림",
            "10분전 알림",
            "10분 전에 알림",
            "10分前に通知",
            "10分钟前提醒",
            "remind me 10 minutes before",
        ] {
            let p = plan(
                Tasks,
                json!({"body":format!("회의 내일 {clock} 1시간 {reminder}")}),
            );
            assert_eq!(p["title"], "회의", "{p}");
            assert_eq!(p["fields"]["taskDate"]["start"], expected);
            assert_eq!(p["fields"]["estimate"], 60);
            assert_eq!(p["fields"]["reminder"], expected - 600);
        }
    }
    let p = plan(
        Tasks,
        json!({"body":"운동 내일 오후 3시 45분 동안 10분 전 알림"}),
    );
    assert_eq!(p["fields"]["estimate"], 45);
    assert_eq!(p["fields"]["taskDate"]["start"], expected - 2700);
}

#[test]
fn duration_false_positives() {
    for body in [
        "Read 45 minutes ago",
        "회의 10분 전 알림",
        "Run 45 m",
        "Read 0분",
        "Read 1441분",
        "Read 999999999999999999999h",
        "Read 1h75m",
        "Read 45분짜리",
        "Read `45분`",
        "Read \\45분",
    ] {
        let p = plan(Tasks, json!({"body":body}));
        assert_eq!(p["title"], body, "{p}");
        assert_eq!(p["fields"], json!({}));
    }
    for domain in [Notes, Journal, Tasks] {
        let p = plan(domain, json!({"body":"운동 45분","surface":"body"}));
        assert_eq!(p["fields"], json!({}));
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

#[test]
fn spans_carry_independent_parsed_fields() {
    let p = plan(Tasks, json!({"body":"Review tomorrow 3pm Friday"}));
    let spans = p["spans"].as_array().unwrap();
    let by_text = |text: &str| {
        spans
            .iter()
            .find(|span| span["text"] == text)
            .unwrap_or_else(|| panic!("missing span {text}: {p}"))
    };
    assert_eq!(
        by_text("tomorrow")["fields"]["taskDate"]["kind"],
        "day",
        "{p}"
    );
    assert_eq!(
        by_text("3pm")["fields"]["taskDate"]["kind"],
        "instant",
        "{p}"
    );
    assert_eq!(
        by_text("Friday")["fields"]["taskDate"]["kind"],
        "day",
        "{p}"
    );
    // The aggregate title-level date still honors ordering semantics.
    assert_eq!(p["fields"]["taskDate"]["kind"], "instant", "{p}");
}

#[test]
fn multiword_wiki_references_stay_one_token() {
    let p = plan(Tasks, json!({"body":"Read [[Review Haru"}));
    assert_eq!(p["matches"][0]["id"], "note", "{p}");
    assert_eq!(p["start"], 5, "{p}");
    assert_eq!(p["length"], 13, "{p}");
    let closed = plan(Tasks, json!({"body":"Read [[Review Haru]] and"}));
    assert_eq!(closed["matches"], json!([]), "{closed}");
    let quoted = plan(Tasks, json!({"body":"Read [[\"Review Haru\"","caret":20}));
    assert_eq!(quoted["matches"][0]["id"], "note", "{quoted}");
    let body = plan(Tasks, json!({"body":"[[Review Haru"}));
    assert_eq!(
        body["matches"][0]["insert"], "[Review Haru](note)",
        "{body}"
    );
}

#[test]
fn contextual_block_commands() {
    for domain in [Tasks, Notes, Journal] {
        let commands =
            |text: &str| plan(domain, json!({"surface":"body","body":text}))["matches"].clone();
        assert_eq!(commands("한글 🌱\n/h2")[0]["insert"], "## ");
        assert_eq!(commands("/hea")[2]["insert"], "### ");
        assert_eq!(commands("/제목")[0]["id"], "h1");
        assert_eq!(commands("/제목").as_array().unwrap().len(), 6);
        assert!(commands("/").as_array().unwrap().len() > 8);
        assert!(commands("/usr/local/bin").as_array().unwrap().is_empty());
        assert!(commands("https://example.org/h1")
            .as_array()
            .unwrap()
            .is_empty());
        assert_eq!(
            !commands("/gratitude").as_array().unwrap().is_empty(),
            domain == Journal
        );
        assert_eq!(
            !commands("/table").as_array().unwrap().is_empty(),
            domain == Notes
        );
        assert_eq!(commands("/todo")[0]["insert"], "- [ ] ");
        assert_eq!(commands("/task")[0]["id"], "task");
        assert_eq!(commands("/note")[0]["id"], "note");
        assert_eq!(commands("/journal")[0]["id"], "journal");
        assert!(commands("path /home").as_array().unwrap().is_empty());
        assert!(commands("```\n/h2").as_array().unwrap().is_empty());
    }
}
