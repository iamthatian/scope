use chrono::DateTime;
use haru_api::Domain;
use serde_json::{json, Value};
fn parse(text: &str, locale: &str) -> Value {
    let q=serde_json::from_value(json!({"surface":"capture","locale":locale,"zone":"Asia/Seoul","body":format!("📌 Review {text}")})).unwrap();
    haru_input::analyze(Domain::Tasks, &q, "2026-12-27T01:00:00Z".parse().unwrap()).unwrap()
}
fn stamp(day: &str) -> i64 {
    DateTime::parse_from_rfc3339(&format!("{day}:00+09:00"))
        .unwrap()
        .timestamp()
        - 978307200
}
fn check(locale: &str, text: &str, day: &str) {
    let p = parse(text, locale);
    assert_eq!(
        p["fields"]["taskDate"]["start"],
        stamp(day),
        "{text} -> {p}"
    );
    assert_eq!(p["title"], "📌 Review", "{text} -> {p}");
}
#[test]
fn calendar_systems() {
    for (text, day) in [
        ("음력 2027년 1월 1일", "2027-02-07"),
        ("农历2027年1月1日", "2027-02-06"),
        ("令和9年1月1日", "2027-01-01"),
        ("民國116年1月1日", "2027-01-01"),
        ("1 رمضان 1448", "2027-02-08"),
        ("hijri 1448-10-01", "2027-03-09"),
        ("islamic civil 1448-10-01", "2027-03-10"),
        ("hebrew 5788-01-01", "2027-10-02"),
        ("solar hijri 1406-01-01", "2027-03-21"),
        ("शक 1949-01-01", "2027-03-22"),
        ("พ.ศ. ๒๕๗๐-๐๑-๐๑", "2027-01-01"),
        ("설날", "2027-02-07"),
        ("春节", "2027-02-06"),
        ("US: thanksgiving day", "2027-11-25"),
        ("3 days before christmas", "2027-12-22"),
        ("tomorrow at half past three pm", "2026-12-28T15:30"),
        ("tomorrow quarter to four pm", "2026-12-28T15:45"),
        ("내일 점심 먹고", "2026-12-28T13:00"),
    ] {
        check(
            "ko-KR",
            text,
            &if day.contains('T') {
                day.to_owned()
            } else {
                format!("{day}T00:00")
            },
        )
    }
}
#[test]
fn invalid_calendars_stay_literal() {
    for t in [
        "令和元年4月30日",
        "음력 2027년 2월 31일",
        "hijri 1448-13-31",
        "hebrew 5788-14-01",
        "lunar 2102-01-01",
        "next holiday",
    ] {
        let p = parse(t, "en");
        assert_eq!(p["fields"], json!({}), "{t} -> {p}");
        assert_eq!(p["title"], format!("📌 Review {t}"));
    }
}
#[test]
fn conversational_alarm() {
    let p = parse("remind me to call Dad tomorrow at 3pm", "en-US");
    assert_eq!(p["title"], "📌 Review call Dad", "{p}");
    assert_eq!(p["fields"]["reminder"], stamp("2026-12-28T15:00"));
}
#[test]
fn localized_calendars() {
    let rows = include_str!("calendars.tsv");
    assert_eq!(rows.lines().count(), 17);
    let mut errors = vec![];
    for line in rows.lines() {
        let cols: Vec<_> = line.split('|').collect();
        let [locale, work, holiday, last, half, era, lunch] = cols[..] else {
            panic!()
        };
        let closed = matches!(locale, "ru-RU" | "th-TH");
        for (text, date) in [
            (work, "2026-12-28T00:00"),
            (
                holiday,
                if closed {
                    "2026-12-31T00:00"
                } else if locale == "hi-IN" {
                    "2027-01-26T00:00"
                } else {
                    "2027-01-01T00:00"
                },
            ),
            (
                last,
                if closed {
                    "2026-12-30T00:00"
                } else {
                    "2026-12-31T00:00"
                },
            ),
            (half, "2026-12-27T10:30"),
            (&format!("{era} 1448-10-01"), "2027-03-09T00:00"),
            (lunch, "2026-12-27T13:00"),
        ] {
            let p = parse(text, locale);
            if p["fields"]["taskDate"]["start"] != stamp(date) || p["title"] != "📌 Review" {
                errors.push(format!("{locale} {text} -> {} {}", p["title"], p["fields"]));
            }
        }
    }
    assert!(errors.is_empty(), "{}", errors.join("\n"));
}

#[test]
fn yearless_and_regional() {
    check("ko-KR", "음력 1월 1일", "2027-02-07T00:00");
    check("zh-CN", "农历八月十五日", "2027-09-15T00:00");
    check("ar-SA", "١ رمضان", "2027-02-08T00:00");
    check("en-US", "in 5 business days", "2027-01-04T00:00");
    check("ko-KR", "US: thanksgiving day 2028", "2028-11-23T00:00");
    check("ko-KR", "5영업일 후", "2027-01-04T00:00");
    check("en-US", "KR: 다음 공휴일", "2027-01-01T00:00");
}
