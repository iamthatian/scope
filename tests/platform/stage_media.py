"""Stage only pinned data for a disposable simulator. No network or plugins."""
import base64
import hashlib
import json
from pathlib import Path
import sys
from xml.etree import ElementTree

app, directory = sys.argv[1:]
root = Path(directory) / "ImportFixtures"
manifest = {}
for line in Path(__file__).with_name("public-imports.tsv").read_text().splitlines():
    _, sha, name = line.split("\t")
    manifest[name] = sha


def copy(source, destination=None):
    data = (Path("build/public-samples/samples") / source).read_bytes()
    if hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest() != manifest[source]:
        raise ValueError(source)
    path = root / (destination or source)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return data


def digest(data):
    return hashlib.sha256(data).hexdigest()


checks = {}
if app == "Notes":
    copy("help/de/Mobil/Android.md")
    png = "help/en/Attachments/android-tiles.png"
    checks["help"] = [digest(copy(png)), digest(copy("help/en/Attachments/android-app-shortcuts.png"))]
    checks["apple-layout"] = [digest(copy(png, "apple-layout/Attachments/Photo 1.png"))]
    (root / "apple-layout/Page.md").write_text("![Photo](Attachments/Photo%201.png)")
    enex = "evernote/images_with_and_without_size.enex"
    doc = ElementTree.fromstring(copy(enex))
    checks[enex] = [digest(base64.b64decode(data.text)) for data in doc.findall(".//resource/data")]
elif app == "Journal":
    copy("journal/Entries/2026-01-15.html")
    checks["journal"] = [digest(copy(name)) for name in manifest if name.startswith("journal/Resources/")]
    copy("dayone/demo.json")
    checks["dayone"] = [digest(copy("dayone/photos/cf80411fda6ba991b6110b2365fb8286.jpeg"))]
    checks["diarium"] = [digest(copy("diarium/media/2025-06-09_190339000/20250806_47371758961.jpg"))]
    (root / "diarium/Diary.json").write_text(json.dumps([
        {"date": "2025-06-09T19:03:39", "heading": "Sample", "html": "<p>Example</p>"}]))
else:
    raise ValueError(app)
(root / "expected.json").write_text(json.dumps(checks))
