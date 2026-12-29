#!/usr/bin/env python3
"""Check source capabilities, or validate an actual archive before distribution."""
import argparse
import hashlib
import plistlib
import subprocess
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "apple"
GROUPS = "com.apple.security.application-groups"
CLOUD = "com.apple.developer.icloud-container-identifiers"
SERVICES = "com.apple.developer.icloud-services"
DOMAINS = ("Notes", "Tasks", "Journal")


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def read(path):
    return plistlib.loads(path.read_bytes())


def capabilities(domain, phone, ent, extension, distribution=False):
    bundle = "dev.ianpark.haru-" + domain.lower()
    channel = "group.haru.capture." + domain.lower()
    groups = {"group.haru.tasks", "group.haru.integration", channel}
    if domain == "Tasks":
        groups.add("group.haru.widget.tasks")
    if domain == "Notes":
        groups.add("group.haru.notes")
    require(set(ent.get(GROUPS, ())) == groups, f"Wrong app groups for {bundle}")
    require(extension.get(GROUPS) == [channel], f"Wrong capture inbox for {bundle}")
    require(not extension.get(CLOUD) and not extension.get(SERVICES), "Capture extension can access iCloud")
    require(ent.get(CLOUD) == ["iCloud." + bundle], f"Wrong CloudKit container for {bundle}")
    require("CloudKit" in ent.get(SERVICES, ()), f"CloudKit disabled for {bundle}")
    push = "aps-environment" if phone else "com.apple.developer.aps-environment"
    require(ent.get(push) in ("development", "production"), f"Missing push for {bundle}")
    if not phone:
        require(ent.get("com.apple.security.app-sandbox"), f"Missing sandbox for {bundle}")
        prefix = "com.apple.security.temporary-exception."
        migration = {prefix + "files.home-relative-path.read-only":
                     [f"/Library/Application Support/Haru/Local/{domain}/"]}
        require({k: v for k, v in ent.items() if k.startswith(prefix)} in ({}, migration),
                f"Unexpected migration exception for {bundle}")
        require(not any(k.startswith(prefix) for k in extension), "Share extension has sandbox exceptions")
    if phone and domain == "Journal":
        require(ent.get("com.apple.developer.healthkit"), "Journal missing HealthKit")
    if distribution:
        require(ent[push] == "production", "Development push entitlement")
        require(ent.get("com.apple.developer.icloud-container-environment") == "Production",
                "Distribution bundle must use production CloudKit")
        for target in (ent, extension):
            require(not target.get("get-task-allow") and not target.get("com.apple.security.get-task-allow"),
                    "Distribution build permits debugging")


def check_widget(domain, phone, ent, distribution=False):
    expected = ["group.haru.widget.tasks"] if domain == "Tasks" else []
    require(ent.get(GROUPS, []) == expected, "Unexpected widget group")
    require(not any(ent.get(k) for k in (CLOUD, SERVICES)), "Widget has access to private storage")
    if not phone:
        require(ent.get("com.apple.security.app-sandbox"), "Widget missing sandbox")
        require(not any(k.startswith("com.apple.security.temporary-exception.") for k in ent),
                "Widget has sandbox exceptions")
    if distribution:
        require(not ent.get("get-task-allow") and not ent.get("com.apple.security.get-task-allow"),
                "Distribution widget permits debugging")


def signed(app):
    subprocess.run(["codesign", "--verify", "--strict", "--deep", str(app)], check=True)
    return plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", ":-", str(app)]))


def check_bundle(app, unsigned, distribution):
    domain = app.stem.removeprefix("Haru")
    require(domain in DOMAINS, "Unexpected application name")
    # Incremental builds can retain resources removed from the target.
    require(not any(app.rglob("HaruTikZ.html")), f"Obsolete TeX runtime in {app}. Rebuild from a clean product directory.")
    phone = not (app / "Contents").is_dir()
    sub = "" if phone else "Contents"
    meta = read(app / sub / "Info.plist")
    bundle = "dev.ianpark.haru-" + domain.lower()
    require(meta["CFBundleIdentifier"] == bundle, "Unexpected host identifier")
    extensions = list((app / sub / "PlugIns").glob("*.appex"))
    require(len(extensions) == 2, f"Expected share and widget extensions for {bundle}")
    expected = {".capture": "com.apple.share-services", ".widget": "com.apple.widgetkit-extension"}
    found = {}
    for ext in extensions:
        info = read(ext / sub / "Info.plist")
        identifier = info["CFBundleIdentifier"]
        suffix = identifier.removeprefix(bundle)
        require(identifier == bundle + suffix and suffix in expected and suffix not in found
                and info["HaruDomain"] == domain, "Incorrect extension identity")
        require(info["NSExtension"]["NSExtensionPointIdentifier"] == expected[suffix],
                "Wrong extension type")
        found[suffix] = ext
        for key in ("CFBundleVersion", "CFBundleShortVersionString"):
            require(meta[key] == info[key], f"Extension {key} mismatch")
    companions = list((app / "Watch").glob("*.app"))
    has_watch = phone and domain == "Tasks"
    require(len(companions) == int(has_watch), f"Unexpected companion count for {bundle}")
    if has_watch:
        watch = companions[0]
        info = read(watch / "Info.plist")
        require(info.get("WKApplication") and info.get("WKCompanionAppBundleIdentifier") == bundle
                and info["CFBundleIdentifier"] == bundle + ".watchkitapp", "Companion identity mismatch")
        for key in ("CFBundleVersion", "CFBundleShortVersionString"):
            require(info[key] == meta[key], f"Companion {key} mismatch")
        require((watch / "Assets.car").is_file() and
                info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName") == "AppIcon",
                "Companion app icon missing")
        require(all(v for k, v in info.items() if k.endswith("UsageDescription")), "Empty companion purpose string")
        if not unsigned:
            ent = signed(watch)
            require(ent.get("application-identifier") == "NY5862KS94." + bundle + ".watchkitapp"
                    and not any(ent.get(key) for key in (GROUPS, CLOUD, SERVICES)),
                    "Unexpected companion entitlements")
            if distribution:
                require(not ent.get("get-task-allow"), "Companion permits debugging")
    if not unsigned:
        capabilities(domain, phone, signed(app), signed(found[".capture"]), distribution)
        check_widget(domain, phone, signed(found[".widget"]), distribution)
    print("PASS", "unsigned structure" if unsigned else "signed capabilities", app)


def collect(directory):
    """Check Xcode's distribution metadata against the archives and package the six local exports."""
    packages = {}
    versions = set()
    for domain in DOMAINS:
        for phone in (False, True):
            scheme = "Haru" + domain + ("Phone" if phone else "")
            props = read(directory / (scheme + ".xcarchive") / "Info.plist")["ApplicationProperties"]
            selection = (directory / (scheme + ".xcarchive.exported")).read_text().strip()
            require(selection.startswith(scheme + ".export.") and Path(selection).name == selection,
                    f"Unexpected export path for {scheme}")
            folder = directory / selection / "output"
            options = read(folder / "ExportOptions.plist")
            require(options["method"] == "app-store-connect" and options["destination"] == "export"
                    and options["iCloudContainerEnvironment"] == "Production"
                    and options["manageAppVersionAndBuildNumber"] is False
                    and options["teamID"] == props["Team"] == "NY5862KS94", f"Unexpected export for {scheme}")
            (name, (host,)), = read(folder / "DistributionSummary.plist").items()
            key = "application-identifier" if phone else "com.apple.application-identifier"
            embedded = host["embeddedBinaries"]
            targets = {"widget", "capture"}
            if phone and domain == "Tasks":
                targets.add("watchkitapp")
            require(len(embedded) == len(targets), f"Unexpected embedded target count for {scheme}")
            def identity(row):
                ent = row["entitlements"]
                if key in ent:
                    return ent[key]
                # Sandbox-only Mac widgets can omit the application identifier
                # entitlement. Check the signed executable in the expanded export.
                widget = f"Haru{domain}CaptureWidget.appex"
                require(not phone and row.get("name") == widget, f"Missing identity for {scheme}")
                (path,) = (folder.parent / "expanded").glob(
                    f"**/Haru{domain}.app/Contents/PlugIns/{widget}")
                require(signed(path) == ent, f"Widget entitlements mismatch for {scheme}")
                details = subprocess.run(["codesign", "-dv", str(path)], check=True,
                                         capture_output=True, text=True).stderr.splitlines()
                identifier = f"dev.ianpark.haru-{domain.lower()}.widget"
                require(f"Identifier={identifier}" in details and f"TeamIdentifier={props['Team']}" in details,
                        f"Widget signing identity mismatch for {scheme}")
                return props["Team"] + "." + identifier

            identities = [(host, host["entitlements"][key])]
            identities.extend((row, identity(row)) for row in embedded)
            embedded = {identifier.split(".")[-1]: row for row, identifier in identities[1:]}
            require(set(embedded) == targets, "Unexpected embedded targets")
            extension = embedded["capture"]
            widget = embedded["widget"]
            check_widget(domain, phone, widget["entitlements"], True)
            suffix = ".ipa" if phone else ".pkg"
            require(name == "Haru " + domain + suffix, f"Unexpected package for {scheme}")
            bundle = "dev.ianpark.haru-" + domain.lower()
            require(props["CFBundleIdentifier"] == bundle, "Archive identity mismatch")
            for row, actual in identities:
                identifier = bundle if row is host else bundle + "." + actual.split(".")[-1]
                require(row["certificate"]["type"] == "Apple Distribution"
                        and row["team"]["id"] == props["Team"]
                        and actual == props["Team"] + "." + identifier,
                        f"Distribution identity mismatch for {identifier}")
                require(row["versionNumber"] == props["CFBundleShortVersionString"]
                        and row["buildNumber"] == props["CFBundleVersion"], f"Version mismatch for {identifier}")
            capabilities(domain, phone, host["entitlements"], extension["entitlements"], True)
            versions.add(host["versionNumber"])
            data = (folder / name).read_bytes()
            expected = (folder.parent / "verified.sha256").read_text().strip()
            require(expected == f"{hashlib.sha256(data).hexdigest()}  {name}", f"Changed export for {scheme}")
            packages["Haru" + domain + suffix] = data
            print("PASS", name, host["versionNumber"], "build", host["buildNumber"])
    require(len(versions) == 1, "Inconsistent release versions")
    target = directory / "Haru-distribution.zip"
    hashes = {name: hashlib.sha256(data).hexdigest() for name, data in packages.items()}
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        stage = Path(tmp) / target.name
        with zipfile.ZipFile(stage, "w") as output:
            for name, data in packages.items():
                require(data, "Empty package")
                output.writestr(name, data)
            output.writestr("SHA256SUMS", "".join(f"{digest}  {name}\n" for name, digest in hashes.items()))
        with zipfile.ZipFile(stage) as check:
            for name, digest in hashes.items():
                require(hashlib.sha256(check.read(name)).hexdigest() == digest, f"Checksum mismatch for {name}")
        stage.replace(target)
    print("PASS six local distribution packages", target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--unsigned", action="store_true")
    mode.add_argument("--distribution", action="store_true")
    mode.add_argument("--collect", type=Path, metavar="ARCHIVE_DIRECTORY")
    parser.add_argument("apps", nargs="*", type=Path)
    options = parser.parse_args()
    for domain in DOMAINS:
        for phone in (False, True):
            config = ROOT / ("PhoneConfig" if phone else "Config")
            suffix = "Phone" if phone else ""
            capabilities(domain, phone, read(config / (domain + ".entitlements")),
                         read(ROOT / "Share" / (domain + suffix + ".entitlements")))
    check_widget("Notes", False, read(ROOT / "Widgets" / "Widget.entitlements"))
    for phone, name in [(False, "Tasks"), (True, "TasksPhone")]:
        check_widget("Tasks", phone, read(ROOT / "Widgets" / (name + ".entitlements")))
    print("PASS app, share extension and widget source capabilities")
    require(options.apps or not (options.unsigned or options.distribution), "Supply built app paths")
    if options.collect:
        require(not options.apps, "Supply only the archive directory")
        collect(options.collect)
    for app in options.apps:
        check_bundle(app, options.unsigned, options.distribution)


if __name__ == "__main__":
    main()
