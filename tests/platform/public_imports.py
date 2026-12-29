"""Opt-in checks against pinned public data. Never run plugins or follow source links."""
import base64
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import zipfile
from collections import Counter
from datetime import datetime
from pathlib import Path
from xml.etree import ElementTree

if not __debug__:
    raise SystemExit("Assertions must be enabled")
work = Path(sys.argv[1]).resolve()
inputs = work / "inputs"
cache = Path("build/public-samples/samples")
for line in Path(__file__).with_name("public-imports.tsv").read_text().splitlines():
    repo, sha, name = line.split("\t")
    dest = inputs / name
    assert dest.resolve().is_relative_to(inputs)
    cached = cache / name
    raw = cached.read_bytes() if cached.is_file() else subprocess.check_output([
        "gh", "api", "--hostname", "github.com", f"repos/{repo}/git/blobs/{sha}",
        "-H", "Accept: application/vnd.github.raw+json"
    ], timeout=90)
    assert hashlib.sha1(f"blob {len(raw)}\0".encode() + raw).hexdigest() == sha, name
    if not cached.exists():
        assert cached.resolve().is_relative_to(cache.resolve())
        cached.parent.mkdir(parents=True, exist_ok=True)
        cached.write_bytes(raw)
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(raw)


def run(app, path, missing=None):
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="haru-imports.") as root:
        result = subprocess.run([work / ("import" + app), path],
                                env=dict(os.environ, HARU_TEST_DIR=root),
                                capture_output=True, timeout=120)
        if missing:
            assert result.returncode == 1 and ("Missing media " + missing).encode() in result.stderr, result.stderr[:200]
            print("PASS refused incomplete", path.name)
            return
        assert result.returncode == 0, (path.name, result.stderr[:200])
        rows = json.loads(result.stdout)
        assert len({row["id"] for row in rows}) == len(rows)
        return rows


def check_archive(app, folder, rows):
    archive = work / (folder.name + ".zip")
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as output:
        for path in folder.rglob("*"):
            if path.is_file():
                output.write(path, path.relative_to(folder))
    def projected(items):
        return Counter(json.dumps({k: v for k, v in row.items() if k != "id"}, sort_keys=True)
                       for row in items)
    actual = projected(run(app, archive))
    expected = projected(rows)
    assert actual == expected, (archive.name, actual - expected, expected - actual)
    print("PASS ZIP matches folder after reopen", folder.name)


def digest(data):
    return hashlib.sha256(data).hexdigest()


for path in sorted((inputs / "evernote").glob("*.enex")):
    notes = ElementTree.parse(path).findall(".//note")
    rows = run("Notes", path)
    expected = Counter((n.findtext("title"), tuple(sorted(
        digest(base64.b64decode(d.text)) for d in n.findall("resource/data")
    ))) for n in notes)
    assert Counter((r["title"], tuple(sorted(r["files"]))) for r in rows) == expected, path.name
    if path.stem == "linked_notes":
        assert any(r["title"] == "Note 2" and "Testing" in r["body"] for r in rows)
    if path.stem == "tasks":
        for task in notes[0].findall("task"):
            mark = "x" if task.findtext("taskStatus") == "completed" else " "
            assert f'- [{mark}] {task.findtext("title")}' in rows[0]["body"]
    print("PASS", path.name, len(rows), "notes and", sum(len(r["files"]) for r in rows), "assets")

vault = inputs / "obsidian"
run("Notes", vault, "goodreads.gif")
# The author's instructions refer to an absent GIF. Use just the complete book notes.
(vault / "Books/Book templater - reqs.md").unlink()
for folder in [vault, inputs / "apple-converted"]:
    rows = run("Notes", folder)
    check_archive("Notes", folder, rows)
    expected = {str(f.relative_to(folder).with_suffix("")): f.read_text().strip()
                for f in folder.rglob("*.md")}
    actual = {str(Path(r["folder"]) / r["title"]): r["body"].strip() for r in rows}
    assert len(rows) == len(expected) and actual == expected, folder.name
    print("PASS", folder.name, len(rows), "Markdown paths and bodies")

for folder in [inputs / "dayone", inputs / "dayone-dev"]:
    source = next(folder.glob("*.json"))
    data = json.loads(source.read_bytes())
    if folder.name == "dayone-dev":
        missing = "842e6f3bf38e93981004c637e8b03967"
        run("Journal", folder, missing)
        # The upstream test export references an absent video. Keep the other
        # five entries unchanged, including the audio and second video.
        data["entries"] = [e for e in data["entries"]
                           if all(v["md5"] != missing for v in e.get("videos", []))]
        assert len(data["entries"]) == 5
        source.write_text(json.dumps(data))
    entries = data["entries"]
    assets = {p.stem: digest(p.read_bytes()) for p in folder.rglob("*")
              if p.is_file() and p != source}
    def check_entry(entry):
        timestamp = datetime.fromisoformat(entry["creationDate"].replace("Z", "+00:00")).timestamp()
        files = sorted(assets[x["md5"]] for k in ("photos", "videos", "audios") for x in entry.get(k, []))
        return round(timestamp, 3), entry.get("starred", False), tuple(files)
    rows = run("Journal", folder)
    check_archive("Journal", folder, rows)
    assert Counter((round(r["timestamp"], 3), r["starred"], tuple(sorted(r["files"])))
                   for r in rows) == Counter(map(check_entry, entries)), folder.name
    print("PASS", folder.name, len(rows), "dates, favorites and", sum(len(r["files"]) for r in rows), "assets")

folder = inputs / "apple-journal"
# The sample omits four decorative HEIC previews. Verify the original
# is rejected, then omit only those image elements in our temporary copy.
run("Journal", folder, "../Resources/")
omitted = set()
def keep_supplied(match):
    target = match.group(1)
    if (folder / "Resources" / target).is_file():
        return match.group()
    omitted.add(target)
    return ""

for doc in (folder / "Entries").glob("*.html"):
    doc.write_text(re.sub(r'<img\b[^>]*src="\.\./Resources/([^"/]+)"[^>]*>',
                          keep_supplied, doc.read_text()))
assert omitted == {"audioPlayButton.heic", "audioWave.heic",
                   "7E030AB1-7B15-4724-88A2-03661C8B36F1.heic",
                   "C6CF0B92-2FD6-4188-BF0E-553188E66729.heic"}
rows = run("Journal", folder)
assert len(rows) == 2
assert all(datetime.fromtimestamp(r["timestamp"]).date().isoformat() == "2026-01-15" for r in rows)
assert {h for r in rows for h in r["files"]} == {
    digest(p.read_bytes()) for p in (folder / "Resources").iterdir()
}
print("PASS Apple Journal 2 entries and 6 media files")

# Synthetic content using the field layout in forum.diariumapp.com/d/3519.
path = inputs / "diarium.json"
path.write_text(json.dumps([{"date": "2024-05-22T16:16:58.6891617", "heading": "Haru",
                             "html": "<p>테스트 <b>entry</b></p>", "tags": ["demo"]}]))
entry, = run("Journal", path)
assert all(x in entry["body"] for x in ("Haru", "테스트", "entry")) and "<p>" not in entry["body"]
print("PASS Diarium example format with synthetic content")

for app, name, paths in [
    ("Notes", "help", ["en/Attachments/android-tiles.png", "en/Attachments/android-app-shortcuts.png"]),
    ("Journal", "journal", ["Resources/8AC2F12A-866E-4289-A728-9301956F0E26.heic",
                            "Resources/2879B47C-D64F-4B9C-A13F-5FAED11DB575.heic"]),
    ("Journal", "diarium", ["media/2025-06-09_190339000/20250806_47371758961.jpg"]),
]:
    folder = inputs / name
    if name == "diarium":
        # Public sidecar, synthetic matching record. No public JSON in the upstream repo.
        (folder / "Diary.json").write_text(json.dumps([
            {"date":"2025-06-09T19:03:39","heading":"Sample","html":"<p>Example</p>"}]))
    row, = run(app, folder)
    assert row["files"] == [digest((folder / p).read_bytes()) for p in paths], name
    if name == "journal":
        assert row["body"].index("8AC2F12A") < row["body"].index("starting") < row["body"].index("2879B47C")
    print("PASS", name, "attachment order and exact bytes after reopen")
run("Journal", inputs / "incomplete", "../Resources/7E030AB1")

# Apple Notes folder-layout test using actual assets but a constructed document.
apple = inputs / "apple-layout"
assets = apple / "Attachments"
assets.mkdir(parents=True)
image = (inputs / "help/en/Attachments/android-tiles.png").read_bytes()
(assets / "Image 1.png").write_bytes(image)
(assets / "List.txt").write_bytes(b"test file")
(apple / "Page.md").write_text("First ![image](Attachments/Image%201.png) next [list](Attachments/List.txt)")
row, = run("Notes", apple)
assert row["files"] == [digest(image), digest(b"test file")]
print("PASS Apple Notes synthetic folder with image and text attachment")

check_archive("Notes", apple, [row])

notion = inputs / "notion"
media = notion / "Trip photos"
media.mkdir(parents=True)
(media / "하루.png").write_bytes(image)
(notion / "Trip.md").write_text("# Trip\n![Photo](Trip%20photos/하루.png)")
rows = run("Notes", notion)
assert len(rows) == 1 and rows[0]["files"] == [digest(image)]
check_archive("Notes", notion, rows)
