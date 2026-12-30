use haru_model::{rich, Domain, Result};
use haru_storage::Store;
use serde_json::{json, Value};

#[test]
fn restart_and_recover_legacy_documents() -> Result<()> {
    for domain in [Domain::Tasks, Domain::Notes, Domain::Journal] {
        let scratch = tempfile::tempdir().unwrap();
        let file = scratch.path().join("test.sqlite");
        let open = || Store::open_encrypted(file.to_str().unwrap(), domain, &[37; 32]);
        let legacy = "- [ ] =={green}Ready 🌱==\n[Docs](https://example.com)\n**한글**";
        let mut db = open()?;
        db.capture(
            &json!({"now":1,"data":json!([{"id":"one","title":"A","body":legacy}]).to_string()}),
        )?;
        let mut row = db.get("one")?;
        assert_eq!(row["body"], legacy);
        rich::Fragment::from_row(&row)?.write(&mut row);
        row["revision"] = json!(2);
        row["modified"] = json!(2);
        db.save(&row)?;
        drop(db);
        let mut db = open()?;
        let before = db.get("one")?;
        assert_eq!(before["body"], "☐ Ready 🌱\nDocs\n한글");
        assert_eq!(rich::export(&before)["body"], legacy);
        let mut bad = before.clone();
        bad["revision"] = json!(3);
        bad["richBlocks"][0]["marks"][0]["length"] = json!(u64::MAX);
        assert!(db.save(&bad).is_err());
        assert_eq!(db.get("one")?, before);
        db.version_content(&json!({"id":"one","version":1,"revision":2,"now":3}), true)?;
        drop(db);
        let restored = open()?.get("one")?;
        assert_eq!(restored["body"], legacy);
        assert!(restored.get("richVersion").is_none());
    }
    Ok(())
}

#[test]
#[ignore = "requires HARU_EDITOR_FIXTURES/spec.json"]
fn commonmark_migration_invariants() -> Result<()> {
    let path = std::path::PathBuf::from(std::env::var_os("HARU_EDITOR_FIXTURES").unwrap());
    let examples: Vec<Value> =
        serde_json::from_slice(&std::fs::read(path.join("spec.json")).unwrap())?;
    assert_eq!(examples.len(), 652);
    for example in examples {
        let source = example["markdown"].as_str().unwrap();
        let mut row = json!({"id":"one","body":source});
        rich::Fragment::from_row(&row)?.write(&mut row);
        let mut doc = haru_replica::Document::restore(None)?;
        let change = doc.edit(Domain::Notes, &row, 1)?;
        doc = haru_replica::Document::restore(Some(&change.snapshot))?;
        let projected = doc.project(Domain::Notes, "one", 2)?;
        assert_eq!(
            projected["body"], row["body"],
            "fixture {}",
            example["example"]
        );
        rich::runs(&projected)?;
        let exported = rich::export(&projected);
        assert!(exported["body"].is_string());
        let reimport = rich::Fragment::from_row(&exported)?;
        assert!(
            !reimport.body.contains('\u{fffd}') || source.contains('\u{fffd}'),
            "{source:?}"
        );
        let mut second = projected.clone();
        rich::Fragment::from_row(&projected)?.write(&mut second);
        assert_eq!(second, projected, "fixture {}", example["example"]);
    }
    Ok(())
}

#[test]
fn extension_roundtrip() -> Result<()> {
    for (source, plain) in [
        ("## Title ## {#top .hero}", "Title"),
        ("Title\n=====", "Title"),
        (
            "See [[Roadmap|milestones]] or [[Other]]",
            "See milestones or Other",
        ),
        ("![Chart](https://example.com/p.png \"Sales\")", "\u{fffc}"),
        ("![[plan.png]]", "\u{fffc}"),
        ("[Guide][doc]\n\n[doc]: /docs \"Title\"", "Guide\n\n"),
        ("<https://example.com>", "https://example.com"),
        ("$x+1$ and $$a=b$$", "\u{fffc} and \u{fffc}"),
        ("See [^a].\n\n[^a]: Long **note**", "See a.\n\na Long note"),
        ("Term\n:   Meaning", "Term\nMeaning"),
        (
            "| A | **B** |\n|:---|---:|\n| 🌱 | [link](https://example.com) |",
            "\u{fffc}",
        ),
        ("---", "────────────"),
        (
            "<mark>hi</mark> <strong>there</strong> H<sub>2</sub>O",
            "hi there H2O",
        ),
        ("x^2^ H~2~O", "x2 H2O"),
        ("a &amp; b \\*", "a & b *"),
        ("> [!TIP]\n> Read\n> Me", "Read\nMe"),
        (">Quote", "Quote"),
        ("`[[literal]]`", "[[literal]]"),
    ] {
        let mut row = json!({"id":"one","body":source});
        rich::Fragment::from_row(&row)?.write(&mut row);
        assert_eq!(row["body"], plain, "{source}: {row}");
        let doc = haru_replica::Document::restore(None)?;
        let saved = doc.edit(Domain::Notes, &row, 1)?;
        let restored = haru_replica::Document::restore(Some(&saved.snapshot))?.project(
            Domain::Notes,
            "one",
            2,
        )?;
        assert_eq!(rich::runs(&restored)?, rich::runs(&row)?);
        let exported = rich::export(&restored);
        let again = rich::Fragment::from_row(&exported)?;
        assert_eq!(again.body, plain, "{source} exported as {exported}");
        assert_eq!(
            again.marks,
            rich::runs(&row)?,
            "{source} exported as {exported}"
        );
    }
    Ok(())
}

#[test]
fn html_and_inline_objects() -> Result<()> {
    let raw = r#"<div><h2>News</h2><p>Hello &amp; <strong>world</strong></p><script>alert(1)</script><p><img src="haru-file:key" alt="Chart"></p></div>"#;
    let doc = rich::input(raw, &[]);
    assert_eq!(doc["body"], "News\nHello & world\nChart");
    assert_eq!(doc["richRuns"][0]["kind"], "bold");
    assert_eq!(doc["richRuns"][2]["value"], "haru-file:key");
    assert_eq!(
        rich::input(
            r#"Read <span class="x">this</span> <!-- hidden -->now."#,
            &[]
        )["body"],
        "Read this now."
    );
    assert_eq!(
        rich::input("Here <script>bad()</script>ok", &[])["body"],
        "Here ok"
    );
    assert_eq!(
        rich::input("use \x60<div>code</div>\x60", &[])["body"],
        "use <div>code</div>"
    );
    let mut row = json!({"id":"one","body":"🌱 \u{fffc} \u{fffc}","richRuns":[
      {"kind":"image","start":3,"length":1,"value":"haru-file:key"},
      {"kind":"payload","start":3,"length":1,"value":"\"Chart\""},
      {"kind":"math","start":5,"length":1,"value":"2"},
      {"kind":"payload","start":5,"length":1,"value":serde_json::to_string(r"\frac{1}{2}").unwrap()}]});
    let marks = row.as_object_mut().unwrap().remove("richRuns").unwrap();
    rich::set_runs(&mut row, serde_json::from_value(marks)?);
    for domain in [Domain::Notes, Domain::Tasks, Domain::Journal] {
        let doc = haru_replica::Document::restore(None)?;
        let saved = doc.edit(domain, &row, 1)?;
        let restored =
            haru_replica::Document::restore(Some(&saved.snapshot))?.project(domain, "one", 2)?;
        assert_eq!(
            rich::export(&restored)["body"],
            r"🌱 ![Chart](haru-file:key) $$\frac{1}{2}$$"
        );
    }
    Ok(())
}

#[test]
fn offline_previews_keep_source_after_reopen() -> Result<()> {
    let chart = r#"---
title: Publishing
config:
  theme: forest
---
%%{init: {'flowchart': {'rankSpacing': 65}}}%%
flowchart LR
 A[🌱] --> B"#;
    let math = r"\frac{1}{2}";
    for domain in [Domain::Tasks, Domain::Notes, Domain::Journal] {
        let scratch = tempfile::tempdir().unwrap();
        let file = scratch.path().join("test.sqlite");
        let open = || Store::open_encrypted(file.to_str().unwrap(), domain, &[37; 32]);
        let mut db = open()?;
        db.capture(
            &json!({"now":1,"data":json!([{"id":"one","title":"A","body":"Draft"}]).to_string()}),
        )?;
        let mut row = db.get("one")?;
        row["body"] = json!("\u{fffc}\n\n\u{fffc}");
        let marks = json!([
            {"kind":"fence","start":0,"length":1,"value":"mermaid"},
            {"kind":"payload","start":0,"length":1,"value":json!(chart).to_string()},
            {"kind":"math","start":3,"length":1,"value":"2"},
            {"kind":"payload","start":3,"length":1,"value":json!(math).to_string()}
        ]);
        rich::set_runs(&mut row, serde_json::from_value(marks)?);
        row["revision"] = json!(2);
        row["modified"] = json!(2);
        db.save(&row)?;
        drop(db);
        let loaded = open()?.get("one")?;
        assert_eq!(loaded["body"], row["body"]);
        assert_eq!(
            rich::export(&loaded)["body"],
            format!("```mermaid\n{chart}\n```\n\n$${math}$$")
        );
    }
    Ok(())
}

#[test]
fn valid_v1_is_rejected_without_rewriting_rows() -> Result<()> {
    let scratch = tempfile::tempdir().unwrap();
    let path = scratch.path().join("notes.sqlite");
    let open = || Store::open(path.to_str().unwrap(), Domain::Notes);
    drop(open()?);
    let raw = rusqlite::Connection::open(&path)?;
    raw.pragma_update(None, "user_version", 12)?;
    for (id, length) in [("one", 2), ("two", 2)] {
        let row = json!({"id":id,"revision":1,"body":"🌱","richVersion":1,
            "richRuns":[{"kind":"bold","start":0,"length":length,"value":"1"}]});
        raw.execute("INSERT INTO notes VALUES(?,1,?)", [id, &row.to_string()])?;
    }
    assert!(open().is_err());
    assert_eq!(
        raw.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))?,
        12
    );
    assert_eq!(
        raw.query_row(
            "SELECT count(*) FROM notes WHERE json_extract(data,'$.richVersion')=1",
            [],
            |r| r.get::<_, i64>(0)
        )?,
        2
    );
    Ok(())
}
