#!/usr/bin/env python3
"""Exercise the same catalog compiler and resource lookup used by Haru."""
import json
import plistlib
import subprocess
import tempfile
import unicodedata
from pathlib import Path

root = Path(__file__).resolve().parents[1]
catalog = root / "apple/Localization/Localizable.xcstrings"
clip = root / "browser/haru-clip"
# Variants are UI choices. Keep the user's region for numeric date parsing.
variants = {"zh": ["zh-Hans", "zh-Hant"], "pt": ["pt-BR", "pt-PT"]}
languages = (root / "crates/haru-input/tests/languages.tsv").read_text().splitlines()
codes = {row.split("|")[0] for row in languages if row and not row.startswith("#")}
locales = {tag for code in codes for tag in variants.get(code, [code])}
browser = {"zh-Hans": "zh_CN", "zh-Hant": "zh_TW", "pt-BR": "pt_BR", "pt-PT": "pt_PT"}


def check_project(path):
    project = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", path]))
    objects = project["objects"]
    settings = objects[project["rootObject"]]
    assert settings["developmentRegion"] == "en"
    assert set(settings["knownRegions"]) == locales | {"Base"}, path
    for config in objects[settings["buildConfigurationList"]]["buildConfigurations"]:
        assert objects[config]["buildSettings"]["SWIFT_EMIT_LOC_STRINGS"] == "YES"
    for target in objects.values():
        if target["isa"] != "PBXNativeTarget":
            continue
        resources = [objects[objects[f]["fileRef"]].get("path")
                     for phase in target["buildPhases"]
                     if objects[phase]["isa"] == "PBXResourcesBuildPhase"
                     for f in objects[phase]["files"]]
        assert resources.count("Localization/Localizable.xcstrings") == 1, target["name"]
        product = target["name"].removeprefix("Haru").removesuffix("Phone")
        if product in ("Tasks", "Notes", "Journal"):
            folder = product if target["name"].endswith("Phone") else "Mac"
            phrases = "Tasks" if product == "Tasks" else "Writing"
            assert resources.count(f"Localization/{folder}/InfoPlist.xcstrings") == 1
            assert resources.count(f"Localization/{phrases}/AppShortcuts.xcstrings") == 1


def check_metadata(folder):
    for path in catalog.parent.glob("*/*.xcstrings"):
        output = folder / path.parent.name
        output.mkdir(exist_ok=True)
        subprocess.run(["xcrun", "xcstringstool", "compile", path, "-o", output], check=True)
        entries = json.loads(path.read_text())["strings"]
        if path.stem == "AppShortcuts":
            assert len(entries) == (5 if path.parent.name == "Tasks" else 2)
            for key, entry in entries.items():
                assert set(entry["localizations"]) == locales, key
                for translation in entry["localizations"].values():
                    phrases = translation["stringSet"]["values"]
                    assert phrases and all(p.count("${applicationName}") == 1 for p in phrases), key
        else:
            product = path.parent.name
            plist = "Config/Info.plist" if product == "Mac" else f"PhoneConfig/{product}.plist"
            info = plistlib.loads((root / "apple" / plist).read_bytes())
            for key, value in info.items():
                if key.endswith("UsageDescription"):
                    translations = entries[key]["localizations"]
                    assert translations["en"]["stringUnit"]["value"] == value, (plist, key)
                    if key in ("NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"):
                        assert set(translations) == locales, (plist, key)


def check_browser():
    assert json.loads((clip / "manifest.json").read_text())["default_locale"] == "en"
    expected = {browser.get(tag, tag) for tag in locales}
    assert {p.parent.name for p in clip.glob("_locales/*/messages.json")} == expected
    keys = json.loads((clip / "_locales/en/messages.json").read_text()).keys()
    for tag in expected:
        messages = json.loads((clip / "_locales" / tag / "messages.json").read_text())
        assert keys == messages.keys(), tag
        assert all(m["message"].strip() for m in messages.values()), tag


def check_bundle(folder):
    contents = folder / "Probe.app/Contents"
    resources = contents / "Resources"
    resources.mkdir(parents=True)
    binary = contents / "MacOS/Probe"
    binary.parent.mkdir()
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleDevelopmentRegion": "en", "CFBundleExecutable": "Probe",
        "CFBundleIdentifier": "test.HaruProbe", "CFBundlePackageType": "APPL"}))
    subprocess.run(["xcrun", "xcstringstool", "compile", catalog, "-o", resources], check=True)
    subprocess.run(["xcrun", "swiftc", "-module-cache-path", root / "build/modules",
                    root / "tests/localization/Probe.swift", "-o", binary], check=True)
    strings = json.loads(catalog.read_text())["strings"]
    # The shared manual keys ship together. Untranslated extracted keys use English.
    for key, entry in strings.items():
        if entry.get("extractionState") != "manual" or entry.get("shouldTranslate") is False:
            continue
        assert set(entry["localizations"]) == locales, key
        for tag, translation in entry["localizations"].items():
            if "stringUnit" in translation:
                value = translation["stringUnit"]["value"]
                assert value.strip() and value.count("%@") == key.count("%@"), (tag, key)
    counts = [0, 1, 2, 3, 5, 11, 21, 100]
    for tag in sorted(locales):
        bundle = resources / (tag + ".lproj")
        assert (bundle / "Localizable.strings").is_file(), tag
        assert (bundle / "Localizable.stringsdict").is_file(), tag
        header, *rows = json.loads(subprocess.check_output([binary, "-AppleLanguages", f"({tag})"]))
        assert header == [tag, strings["Today"]["localizations"][tag]["stringUnit"]["value"]], header
        for noun, values in zip(["tasks", "notes", "entries"], rows):
            forms = strings["%lld " + noun]["localizations"][tag]["variations"]["plural"]
            # Independent samples for the most error-prone integer categories.
            samples = {"ar": "zero one two few few many many other",
                       "ru": "many one few few many many one many",
                       "en": "other one other other other other other other",
                       "ko": "other " * 8}
            assert len(values) == len(counts)
            for i, value in enumerate(values):
                value = "".join(str(unicodedata.decimal(c)) if c.isdecimal() else c for c in value)
                assert value.strip() and "%" not in value, (tag, value)
                if tag in samples:
                    form = forms[samples[tag].split()[i]]["stringUnit"]["value"]
                    assert value == form.replace("%lld", str(counts[i])), (tag, value, form)
                else:
                    assert value in {f["stringUnit"]["value"].replace("%lld", str(counts[i]))
                                     for f in forms.values()}, (tag, value)


for name in ("Haru", "HaruPhone"):
    check_project(root / f"apple/{name}.xcodeproj/project.pbxproj")
check_browser()
with tempfile.TemporaryDirectory() as temp:
    check_metadata(Path(temp))
    check_bundle(Path(temp))
print(f"PASS localization across {len(locales)} locales, Apple targets and browser message sets")
