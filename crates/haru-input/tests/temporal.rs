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
                json!({"start":at,"reminder":at-600}),
            ),
            (
                weekly.to_owned(),
                json!({"start":next,"recurrence":{"unit":"week","interval":1,"days":1}}),
            ),
            (relative.to_owned(), json!({"start":next+2*86400})),
            (
                absolute.to_owned(),
                json!({"start":stamp("2027-01-05T00:00:00+09:00")}),
            ),
            (
                interval.to_owned(),
                json!({"recurrence":{"unit":"week","interval":2}}),
            ),
            (
                deadline.to_owned(),
                json!({"start":stamp("2027-01-01T00:00:00+09:00")}),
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
                    valid &= f[k]["anchor"] == f["taskDate"]["start"]
                        && f[k]["cursor"] == f["taskDate"]["start"]
                        && f[k]["zone"] == "Asia/Seoul";
                } else {
                    valid &= if k == "start" {
                        &f["taskDate"][k]
                    } else {
                        &f[k]
                    } == v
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
            run(phrase, "ko")["fields"]["taskDate"]["start"],
            stamp("2026-12-27T10:45:00+09:00")
        );
    }
    assert_eq!(
        run("3시 45분", "ko")["fields"]["taskDate"]["start"],
        stamp("2026-12-28T03:45:00+09:00")
    );
    assert_eq!(
        run("at 3pm", "en")["fields"]["taskDate"]["start"],
        stamp("2026-12-27T15:00:00+09:00")
    );
}

#[test]
fn calendar_order_and_leap_years() {
    for (locale, stamp_text) in [
        ("en_US", "2027-03-04T00:00:00+09:00"),
        ("en-GB", "2027-04-03T00:00:00+09:00"),
        ("de-DE", "2027-04-03T00:00:00+09:00"),
    ] {
        assert_eq!(
            run("03/04/2027", locale)["fields"]["taskDate"]["start"],
            stamp(stamp_text)
        );
    }
    for invalid in [
        "03/04/2027",
        "2027-02-29",
        "at 25:00",
        "next steps",
        "at 7:99",
        "every 0 weeks",
        "https://example.com/2027-03-04",
        "tomorrowish",
        "100%",
        "before noonish",
    ] {
        let p = run(invalid, "");
        assert_eq!(p["fields"], json!({}), "{p}");
    }
    assert_eq!(
        run("February 29", "en")["fields"]["taskDate"]["start"],
        stamp("2028-02-29T00:00:00+09:00")
    );
}

#[test]
fn clocks_and_reminder_boundaries() {
    for text in [
        "tomorrow at 12:10 am remind me 30 minutes before",
        "내일 오전 12시 10분 30분 전 알림",
    ] {
        let p = run(text, "ko");
        assert_eq!(
            p["fields"]["taskDate"]["start"],
            stamp("2026-12-28T00:10:00+09:00"),
            "{p}"
        );
        assert_eq!(
            p["fields"]["reminder"],
            stamp("2026-12-27T23:40:00+09:00"),
            "{p}"
        );
    }
    for text in [
        "remind me tomorrow at noon",
        "내일 정오 알림",
        "提醒我明天中午",
        "明日正午に通知",
    ] {
        let p = run(text, "");
        assert_eq!(
            p["fields"],
            json!({"reminder":stamp("2026-12-28T12:00:00+09:00")}),
            "{text} {p}"
        );
        assert_eq!(p["title"], "📌 X");
    }
    let p = run("tomorrow at 3pm remind me at 2pm", "en");
    assert_eq!(
        p["fields"]["reminder"],
        stamp("2026-12-28T14:00:00+09:00"),
        "{p}"
    );
    assert_eq!(
        p["fields"]["taskDate"]["start"],
        stamp("2026-12-28T15:00:00+09:00")
    );
    let p = run("remind me in two hours", "en");
    assert_eq!(p["fields"]["reminder"], stamp("2026-12-27T12:00:00+09:00"));
}

#[test]
fn recurrence_modifiers() {
    for text in [
        "every Monday and Wednesday at 09:00",
        "매주 월요일과 수요일 오전 9시",
        "毎週月曜日と水曜日 午前9時",
        "每周一和周三 上午9点",
    ] {
        let p = run(text, "");
        assert_eq!(p["fields"]["recurrence"]["days"], 5, "{text} {p}");
        assert_eq!(
            p["fields"]["taskDate"]["start"],
            stamp("2026-12-28T09:00:00+09:00")
        );
        assert_eq!(p["title"], "📌 X");
    }
    let p = run(
        "every weekday at 9am for 5 times until January 15 2027",
        "en",
    );
    let rule = &p["fields"]["recurrence"];
    assert_eq!(rule["days"], 31, "{p}");
    assert_eq!(rule["limit"], 5, "{p}");
    assert_eq!(rule["until"], stamp("2027-01-16T00:00:00+09:00"));
    assert_eq!(p["title"], "📌 X");
    for text in ["monthly on the 31st", "매월 31일", "毎月31日", "每月31号"] {
        let p = run(text, "");
        assert_eq!(
            p["fields"]["taskDate"]["start"],
            stamp("2026-12-31T00:00:00+09:00"),
            "{text} {p}"
        );
        assert_eq!(p["title"], "📌 X");
    }
    for text in [
        "every three days",
        "cada tres días",
        "tous les trois jours",
        "alle drei Tage",
        "3일마다",
        "每三天",
        "हर तीन दिन",
    ] {
        let p = run(text, "");
        assert_eq!(p["fields"]["recurrence"]["interval"], 3, "{text} {p}");
        assert_eq!(p["fields"]["recurrence"]["unit"], "day");
        assert_eq!(p["title"], "📌 X");
    }
}

#[test]
fn compact_titles_and_utf16() {
    for (phrase, title) in [
        ("明天下午三点开会", "开会"),
        ("明日午後三時会議", "会議"),
        ("พรุ่งนี้เวลา15:00ประชุม", "ประชุม"),
    ] {
        let p = run(phrase, "");
        assert_eq!(p["title"], format!("📌 X {title}"), "{p}");
        assert_eq!(
            p["fields"]["taskDate"]["start"],
            stamp("2026-12-28T15:00:00+09:00")
        );
        assert_eq!(p["spans"][0]["start"], 5);
        assert_eq!(
            p["spans"][0]["length"],
            phrase.trim_end_matches(title).encode_utf16().count()
        );
    }
}

#[test]
fn time_zone_boundaries() {
    let query = |text: &str, now: &str| {
        let input = serde_json::from_value(
            json!({"body":text,"zone":"America/New_York","surface":"capture"}),
        )
        .unwrap();
        haru_input::analyze(Domain::Tasks, &input, now.parse().unwrap()).unwrap()
    };
    let p = query("Call in 45 minutes", "2026-03-08T06:45:00Z");
    assert_eq!(
        p["fields"]["taskDate"]["start"],
        stamp("2026-03-08T03:30:00-04:00")
    );
    let p = query("Call tomorrow at 1:30am", "2026-10-31T10:00:00Z");
    assert_eq!(
        p["fields"]["taskDate"]["start"],
        stamp("2026-11-01T01:30:00-04:00")
    );
}

#[test]
fn language_repeats_and_relative_times() {
    let mut errors = Vec::new();
    let mut count = 0;
    for row in include_str!("repeats.tsv")
        .lines()
        .filter(|l| !l.starts_with('#'))
    {
        let items: Vec<_> = row.split('|').collect();
        let [locale, day, month, year, work, in_two, noon, reminder] = items[..] else {
            panic!("{row}")
        };
        count += 1;
        for (phrase, unit) in [
            (day, "day"),
            (month, "month"),
            (year, "year"),
            (work, "weekdays"),
        ] {
            let p = run(phrase, locale);
            if p["title"] != "📌 X"
                || p["fields"]["recurrence"]["unit"] != unit
                || unit == "weekdays" && p["fields"]["recurrence"]["days"] != 31
            {
                errors.push(format!(
                    "{locale} {phrase} -> {} {}",
                    p["title"], p["fields"]
                ))
            }
        }
        for (phrase, k, t) in [
            (in_two, "start", "2026-12-27T12:00:00+09:00"),
            (noon, "start", "2026-12-27T12:00:00+09:00"),
            (reminder, "reminder", "2026-12-28T00:00:00+09:00"),
        ] {
            let p = run(phrase, locale);
            let actual = if k == "start" {
                &p["fields"]["taskDate"][k]
            } else {
                &p["fields"][k]
            };
            if p["title"] != "📌 X" || actual != &json!(stamp(t)) {
                errors.push(format!(
                    "{locale} {phrase} -> {} {}",
                    p["title"], p["fields"]
                ))
            }
        }
    }
    assert_eq!(count, 17);
    assert!(errors.is_empty(), "{}", errors.join("\n"));
}

#[test]
fn context_sensitive_units_and_dates() {
    for phrase in ["다음 주", "来週", "下周", "next week"] {
        let p = run(phrase, "ko");
        assert_eq!(
            p["fields"]["taskDate"]["start"],
            stamp("2026-12-28T00:00:00+09:00"),
            "{p}"
        );
        assert_eq!(p["title"], "📌 X");
    }
    let p = run("every other Sunday", "en");
    assert_eq!(p["fields"]["recurrence"]["days"], 64, "{p}");
    assert_eq!(p["fields"]["recurrence"]["interval"], 2);
    let p = run("매일 1월 5일까지", "ko");
    assert_eq!(
        p["fields"]["recurrence"]["until"],
        stamp("2027-01-06T00:00:00+09:00"),
        "{p}"
    );
    assert_eq!(run("buy a 3 pack", "en")["fields"], json!({}));
    assert_eq!(run("3pm at home", "en")["title"], "📌 X at home");
}

#[test]
fn explicit_dayparts() {
    for text in [
        "tonight",
        "오늘 밤",
        "今夜",
        "今晚",
        "esta noche",
        "ce soir",
        "tối nay",
    ] {
        let p = run(text, "");
        assert_eq!(
            p["fields"]["taskDate"]["start"],
            stamp("2026-12-27T18:00:00+09:00"),
            "{text} {p}"
        );
        assert_eq!(p["title"], "📌 X");
    }
    for text in ["tonight at 8", "오늘 밤 8시", "今晚八点"] {
        let p = run(text, "");
        assert_eq!(
            p["fields"]["taskDate"]["start"],
            stamp("2026-12-27T20:00:00+09:00"),
            "{text} {p}"
        );
    }
    assert_eq!(
        run("3 days from now", "en")["fields"]["taskDate"]["start"],
        stamp("2026-12-30T00:00:00+09:00")
    );
}

#[test]
fn only_the_applied_recurrence_is_removed() {
    let p = run(
        "Weekly cada lunes a las 15:30 recuérdame 10 minutos antes",
        "es",
    );
    assert_eq!(p["title"], "📌 X Weekly", "{p}");
    assert_eq!(p["fields"]["recurrence"]["days"], 1);
    assert_eq!(p["fields"]["reminder"], stamp("2026-12-28T15:20:00+09:00"));
}

#[test]
fn unified_capture() {
    for (phrase, kind, minutes, estimate) in [
        ("tomorrow", "day", None, None),
        ("Friday at 5pm", "instant", None, None),
        ("for 45m", "", None, Some(45)),
        ("tomorrow 9-10am", "timeRange", Some(60), None),
        ("Jan 4-8 for 6h", "dayRange", Some(5760), Some(360)),
        ("tomorrow at 9am for 45m", "timeRange", Some(45), None),
        ("tomorrow 11pm-1am", "timeRange", Some(120), None),
    ] {
        let plan = run(phrase, "en");
        let date = &plan["fields"]["taskDate"];
        assert_eq!(date["kind"].as_str().unwrap_or(""), kind, "{plan}");
        assert_eq!(plan["fields"]["estimate"], json!(estimate), "{plan}");
        if let Some(n) = minutes {
            assert_eq!(
                date["end"].as_i64().unwrap() - date["start"].as_i64().unwrap(),
                n * 60,
                "{plan}"
            );
        }
        assert_eq!(plan["title"], "📌 X", "{plan}");
    }
}
