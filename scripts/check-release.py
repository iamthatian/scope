#!/usr/bin/env python3
"""Check source capabilities, or validate an actual archive before distribution."""
import argparse
import plistlib
import subprocess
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
    if phone and domain == "Journal":
        require(ent.get("com.apple.developer.healthkit"), "Journal missing HealthKit")
    if distribution:
        require(ent[push] == "production", "Development push entitlement")
        require(ent.get("com.apple.developer.icloud-container-environment") == "Production",
                "Distribution bundle must use production CloudKit")
        for target in (ent, extension):
            require(not target.get("get-task-allow") and not target.get("com.apple.security.get-task-allow"),
                    "Distribution build permits debugging")


def signed(app):
    subprocess.run(["codesign", "--verify", "--strict", "--deep", str(app)], check=True)
    return plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", "-", str(app)]))


def check_bundle(app, unsigned, distribution):
    domain = app.stem.removeprefix("Haru")
    require(domain in DOMAINS, "Unexpected application name")
    phone = not (app / "Contents").is_dir()
    sub = "" if phone else "Contents"
    meta = read(app / sub / "Info.plist")
    bundle = "dev.ianpark.haru-" + domain.lower()
    require(meta["CFBundleIdentifier"] == bundle, "Unexpected host identifier")
    extensions = list((app / sub / "PlugIns").glob("*.appex"))
    require(len(extensions) == 1, f"Expected one embedded share extension for {bundle}")
    ext = extensions[0]
    info = read(ext / sub / "Info.plist")
    require(info["CFBundleIdentifier"] == bundle + ".capture" and info["HaruDomain"] == domain,
            "Incorrect extension identity")
    for key in ("CFBundleVersion", "CFBundleShortVersionString"):
        require(meta[key] == info[key], f"Extension {key} mismatch")
    if not unsigned:
        capabilities(domain, phone, signed(app), signed(ext), distribution)
    print("PASS", "unsigned structure" if unsigned else "signed capabilities", app)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--unsigned", action="store_true")
    mode.add_argument("--distribution", action="store_true")
    parser.add_argument("apps", nargs="*", type=Path)
    options = parser.parse_args()
    for domain in DOMAINS:
        for phone in (False, True):
            config = ROOT / ("PhoneConfig" if phone else "Config")
            suffix = "Phone" if phone else ""
            capabilities(domain, phone, read(config / (domain + ".entitlements")),
                         read(ROOT / "Share" / (domain + suffix + ".entitlements")))
    print("PASS six app and six extension entitlement configurations")
    require(options.apps or not (options.unsigned or options.distribution), "Supply built app paths")
    for app in options.apps:
        check_bundle(app, options.unsigned, options.distribution)


if __name__ == "__main__":
    main()
