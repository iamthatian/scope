//! Run with HARU_MEDIA_FIXTURES pointing at the folder populated from tests/platform/public-imports.tsv.
use haru_model::{Domain, Result};
use haru_storage::{Store, plan_import};
use serde_json::{Value, json};
use std::{fs, path::Path};
use uuid::Uuid;

fn roundtrip(domain: Domain, sources: Value, media: Value, count: usize) -> Result<Vec<Value>> {
    let names: Vec<_> = media.as_object().unwrap().keys().collect();
    let mut req = json!({"data":sources.to_string(),"now":100.0,"names":names});
    let plan = plan_import(domain, &req)?;
    assert_eq!(plan["names"].as_array().unwrap().len(), names.len());
    req["media"] = media.clone();
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir)?;
    let db = dir.join("library.sqlite");
    let open = || Store::open_encrypted(db.to_str().unwrap(), domain, &[42; 32]);
    let rows = open()?.capture(&req)?;
    assert_eq!(rows.len(), count);
    let reopened = open()?;
    assert_eq!(
        reopened
            .rows()?
            .iter()
            .filter(|r| r.get("kind").is_none())
            .count(),
        count
    );
    let export = reopened.markdown(&json!({"targets":rows}))?;
    for data in media.as_object().unwrap().values() {
        assert!(
            export["media"]
                .as_object()
                .unwrap()
                .values()
                .any(|v| v == data)
        );
    }
    for row in &rows {
        assert!(!row["body"].as_str().unwrap().contains("dayone-moment:"));
        assert_eq!(
            reopened.get(row["id"].as_str().unwrap())?["body"],
            row["body"]
        );
    }
    drop(reopened);
    fs::remove_dir_all(dir)?;
    Ok(rows)
}
fn page(root: &Path, path: &str, html: bool) -> Result<Value> {
    Ok(
        json!({"id":Uuid::new_v4().to_string(),"relative":path,"title":"Page","html":html,"body":fs::read_to_string(root.join(path))?}),
    )
}
fn files(root: &Path, paths: &[&str]) -> Result<Value> {
    let mut media = json!({});
    for path in paths {
        media[*path] = json!(haru_replica::encode(&fs::read(root.join(path))?));
    }
    Ok(media)
}
#[test]
#[ignore = "requires public export fixtures"]
fn original_exports() -> Result<()> {
    let root = std::env::var("HARU_MEDIA_FIXTURES")?;
    let root = Path::new(&root);
    let obs = root.join("help");
    roundtrip(
        Domain::Notes,
        json!([page(&obs, "de/Mobil/Android.md", false)?]),
        files(
            &obs,
            &[
                "en/Attachments/android-tiles.png",
                "en/Attachments/android-app-shortcuts.png",
            ],
        )?,
        1,
    )?;
    let j = root.join("journal");
    roundtrip(
        Domain::Journal,
        json!([page(&j, "Entries/2026-01-15.html", true)?]),
        files(
            &j,
            &[
                "Resources/8AC2F12A-866E-4289-A728-9301956F0E26.heic",
                "Resources/2879B47C-D64F-4B9C-A13F-5FAED11DB575.heic",
            ],
        )?,
        1,
    )?;
    let d = root.join("diarium");
    let source =
        json!([{"date":"2025-06-09T19:03:39","heading":"Fixture","html":"<p>Example</p>"}]);
    roundtrip(
        Domain::Journal,
        json!([{"format":"journalJSON","relative":"Diary.json","body":source.to_string()}]),
        files(&d, &["media/2025-06-09_190339000/20250806_47371758961.jpg"])?,
        1,
    )?;
    let samples = root;
    for path in [
        "images_with_and_without_size.enex",
        "resource_filename_with_colons.enex",
        "linked_notes.enex",
        "tasks.enex",
    ] {
        let body = fs::read_to_string(samples.join("evernote").join(path))?;
        let count = body.matches("<note>").count();
        let rows = roundtrip(
            Domain::Notes,
            json!([{"format":"enex","body":body}]),
            json!({}),
            count,
        )?;
        assert_eq!(
            rows.iter()
                .map(|r| r["body"].as_str().unwrap().matches("](haru-file:").count())
                .sum::<usize>(),
            body.matches("<resource>").count()
        );
    }
    for (folder, file, paths) in [
        (
            "dayone",
            "demo.json",
            vec!["photos/cf80411fda6ba991b6110b2365fb8286.jpeg"],
        ),
        (
            "dayone-dev",
            "Dev Journal.json",
            vec![
                "photos/31c871f18f68d2fde4196ccba1f8ece1.jpeg",
                "videos/d500d6789ff2c211af3f507b17be8e66.mp4",
                "audios/f35f41739499e70c6b2714e3a7d82d8c.m4a",
            ],
        ),
    ] {
        let base = samples.join(folder);
        let mut data: Value = serde_json::from_slice(&fs::read(base.join(file))?)?;
        if folder == "dayone-dev" {
            let mut all_files = paths.clone();
            all_files.push("photos/6b73e9bd86a91d3a7ead09268b0fb266.jpeg");
            let req = json!({"data":json!([{"format":"journalJSON","body":data.to_string()}]).to_string(),"names":all_files});
            assert!(
                plan_import(Domain::Journal, &req)
                    .unwrap_err()
                    .to_string()
                    .contains("842e6f3b")
            );
            // This published sample omits one video. Test the remaining intact entries.
            data["entries"]
                .as_array_mut()
                .unwrap()
                .retain(|e| !e.to_string().contains("842e6f3b"));
        }
        roundtrip(
            Domain::Journal,
            json!([{"format":"journalJSON","body":data.to_string()}]),
            files(&base, &paths)?,
            data["entries"].as_array().unwrap().len(),
        )?;
    }
    Ok(())
}

#[test]
fn media_positions_and_partial_archives() -> Result<()> {
    let html = "<p>start</p><img src='../Resources/x.heic'><p>middle</p><audio><source src='../Resources/y.m4a'></audio><p>end</p>";
    let entry = json!({"id":"one","title":"","relative":"Entries/2001-01-01.html","date":0,"body":html,"html":true});
    let media = json!({"Resources/x.heic":"AQID","Resources/y.m4a":"BAUG"});
    let rows = roundtrip(Domain::Journal, json!([entry]), media, 1)?;
    let body = rows[0]["body"].as_str().unwrap();
    let positions = ["start", "x.heic", "middle", "y.m4a", "end"].map(|s| body.find(s).unwrap());
    assert!(positions.windows(2).all(|p| p[0] < p[1]));
    let data = json!([{"format":"journalJSON","body":json!([{"date":"2025-06-09T19:03:39","heading":"Test","html":"<p>Example</p>"}]).to_string()}]);
    let diary = roundtrip(
        Domain::Journal,
        data,
        json!({"media/2025-06-09_190339000/a.mp4":"CAkK"}),
        1,
    )?;
    assert!(diary[0]["body"].as_str().unwrap().contains("a.mp4"));
    let enex = r#"<en-export><note><title>entry</title><content><![CDATA[<en-note>first<en-media hash="5289df737df57326fcdd22597afb1fac" type="image/png"/>after</en-note>]]></content><resource><data encoding="base64">AQID</data><mime>image/png</mime></resource></note></en-export>"#;
    let rows = roundtrip(
        Domain::Notes,
        json!([{"format":"enex","body":enex}]),
        json!({}),
        1,
    )?;
    let text = rows[0]["body"].as_str().unwrap();
    assert!(text.find("Attachment.png").unwrap() < text.find("after").unwrap());
    let mut store = Store::open(":memory:", Domain::Notes)?;
    let invalid = json!([{"format":"enex","body":enex.replace("AQID","AgID")}]);
    assert!(
        store
            .capture(&json!({"data":invalid.to_string(),"now":100}))
            .is_err()
    );
    assert!(store.rows()?.is_empty());
    Ok(())
}

#[test]
fn damaged_or_ambiguous_media_never_commits() -> Result<()> {
    let mut db = Store::open(":memory:", Domain::Journal)?;
    let entry = json!({"date":"2025-06-09T19:03:39","heading":"Sample","html":"<p>Example</p>"});
    let sidecar = "media/2025-06-09_190339000/p.jpg";
    let request = |entries: Value, path: &str| {
        json!({"data":json!([{"format":"journalJSON","body":entries.to_string()}]).to_string(),
            "names":[path],"media":{(path):"AgID"},"now":123})
    };
    let duplicated = request(json!([entry, entry]), sidecar);
    assert!(plan_import(Domain::Journal, &duplicated).is_err());
    assert!(db.capture(&duplicated).is_err());
    let corrupt = request(
        json!([{"creationDate":"2001-01-01T00:00:00Z","text":"![](dayone-moment://a)",
        "photos":[{"md5":"5289df737df57326fcdd22597afb1fac","identifier":"a"}]}]),
        "photos/5289df737df57326fcdd22597afb1fac.jpg",
    );
    assert!(
        db.capture(&corrupt)
            .unwrap_err()
            .to_string()
            .contains("checksum mismatch")
    );
    assert!(db.rows()?.is_empty());
    Ok(())
}
