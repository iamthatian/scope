"""Exercise the local export checks without developer credentials or real packages."""
import hashlib
import plistlib
import runpy
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
check = runpy.run_path(str(ROOT / "scripts/check-release.py"))
TEAM = "NY5862KS94"


def write(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(obj))


def fixture(root, domain, phone):
    suffix = "Phone" if phone else ""
    scheme = "Haru" + domain + suffix
    bundle = "dev.ianpark.haru-" + domain.lower()
    folder = root / (scheme + ".export.fixture")
    out = folder / "output"
    write(root / (scheme + ".xcarchive") / "Info.plist", dict(ApplicationProperties=dict(
        CFBundleIdentifier=bundle, Team=TEAM, CFBundleShortVersionString="1", CFBundleVersion="7")))
    (root / (scheme + ".xcarchive.exported")).write_text(folder.name)
    write(out / "ExportOptions.plist", dict(method="app-store-connect", destination="export",
          teamID=TEAM, iCloudContainerEnvironment="Production", manageAppVersionAndBuildNumber=False))
    config = ROOT / "apple" / ("PhoneConfig" if phone else "Config")
    ent = check["read"](config / (domain + ".entitlements"))
    ent["aps-environment" if phone else "com.apple.developer.aps-environment"] = "production"
    ent["com.apple.developer.icloud-container-environment"] = "Production"
    ext = check["read"](ROOT / "apple/Share" / (domain + suffix + ".entitlements"))
    identifier = "application-identifier" if phone else "com.apple.application-identifier"
    ent[identifier] = TEAM + "." + bundle
    ext[identifier] = ent[identifier] + ".capture"
    fields = dict(team=dict(id=TEAM), certificate=dict(type="Apple Distribution"),
                  versionNumber="1", buildNumber="7")
    name = "Haru " + domain + (".ipa" if phone else ".pkg")
    write(out / "DistributionSummary.plist", {
        name: [dict(**fields, entitlements=ent, embeddedBinaries=[dict(**fields, entitlements=ext)])]})
    data = scheme.encode()
    (out / name).write_bytes(data)
    (folder / "verified.sha256").write_text(f"{hashlib.sha256(data).hexdigest()}  {name}\n")


class LocalExport(unittest.TestCase):
    def test_collect(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for domain in check["DOMAINS"]:
                for phone in [False, True]:
                    fixture(root, domain, phone)
            check["collect"](root)
            archive = root / "Haru-distribution.zip"
            with zipfile.ZipFile(archive) as packages:
                self.assertEqual(len(packages.namelist()), 7)
                for line in packages.read("SHA256SUMS").decode().splitlines():
                    digest, name = line.split()
                    self.assertEqual(digest, hashlib.sha256(packages.read(name)).hexdigest())
            original = archive.read_bytes()
            out = root / "HaruNotes.export.fixture/output"
            summary = out / "DistributionSummary.plist"
            info = check["read"](summary)
            host = info["Haru Notes.pkg"][0]
            extension = host["embeddedBinaries"][0]
            cases = [
                (extension, "buildNumber", "6", "Version mismatch"),
                (extension["entitlements"], check["SERVICES"], ["CloudKit"], "Capture extension"),
                (host["entitlements"], "com.apple.security.temporary-exception.files.home-relative-path.read-only",
                 ["/"], "Unexpected migration exception"),
                (host["entitlements"], "com.apple.developer.aps-environment", "development", "Development push"),
                (host["certificate"], "type", "Apple Development", "Distribution identity"),
            ]
            for obj, key, value, reason in cases:
                with self.subTest(reason=reason):
                    old = obj.copy()
                    obj[key] = value
                    write(summary, info)
                    with self.assertRaisesRegex(SystemExit, reason):
                        check["collect"](root)
                    obj.clear()
                    obj.update(old)
            write(summary, info)
            (out / "Haru Notes.pkg").write_bytes(b"changed")
            with self.assertRaisesRegex(SystemExit, "Changed export"):
                check["collect"](root)
            options = out / "ExportOptions.plist"
            write(options, dict(check["read"](options), destination="upload"))
            with self.assertRaisesRegex(SystemExit, "Unexpected export"):
                check["collect"](root)
            self.assertEqual(archive.read_bytes(), original)


if __name__ == "__main__":
    unittest.main()
