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
    assert_eq!(reopened.rows()?.len(), count);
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
            let req = json!({"data":json!([{"format":"journalJSON","body":data.to_string()}]).to_string(),"names":paths});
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
