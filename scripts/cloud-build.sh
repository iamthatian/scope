#!/bin/zsh
set -eu
cd "${0:A:h:h}"
: "${HARU_SIGN_IDENTITY:?Set HARU_SIGN_IDENTITY to the Apple Development signing identity}"
: "${HARU_PROFILE_DIR:?Set HARU_PROFILE_DIR to the directory with macOS development profiles}"
[[ -z "${HARU_TEST_DIR:-}" ]] || exit 2
products=(Tasks Notes Journal)
if (( $# )); then products=("$@"); fi
mkdir -p build/cloud
for product in "$products[@]"; do
  case "$product" in Tasks|Notes|Journal) ;; *) exit 2;; esac
  profile="$HARU_PROFILE_DIR/$product.provisionprofile"
  security cms -D -i "$profile" -o "build/cloud/$product.plist"
  python3 - "$product" <<'PY'
import datetime, pathlib, plistlib, sys
product = sys.argv[1]
root = pathlib.Path("build/cloud")
profile = plistlib.loads((root / (product + ".plist")).read_bytes())
bundle = "dev.ianpark.haru-" + product.lower()
team = profile["TeamIdentifier"][0]
container = "iCloud." + bundle
allowed = profile["Entitlements"]
if profile["ExpirationDate"] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None):
    sys.exit("Expired profile for " + bundle)
required = {
    "com.apple.application-identifier": profile["ApplicationIdentifierPrefix"][0] + "." + bundle,
    "com.apple.developer.team-identifier": team,
    "com.apple.developer.icloud-container-identifiers": [container],
    "com.apple.developer.icloud-services": ["CloudKit"],
    "com.apple.developer.aps-environment": "development",
    "com.apple.developer.icloud-container-environment": "Development",
}
for key, value in required.items():
    options = allowed.get(key, [])
    if not isinstance(options, list):
        options = [options]
    if not all(v in options or "*" in options for v in (value if isinstance(value, list) else [value])):
        sys.exit(f"{bundle} profile does not authorize {key} = {value}")
required["com.apple.security.device.audio-input"] = True
if product in ("Tasks","Journal"):
    required["com.apple.security.personal-information.calendars"] = True
(root / (product + ".entitlements")).write_bytes(plistlib.dumps(required))
PY
done
./scripts/build.sh "$products[@]"
for product in "$products[@]"; do
  app="build/cloud/Haru$product.app"
  ditto "build/Haru$product.app" "$app"
  cp "$HARU_PROFILE_DIR/$product.provisionprofile" "$app/Contents/embedded.provisionprofile"
  codesign --force --sign "$HARU_SIGN_IDENTITY" --entitlements "build/cloud/$product.entitlements" "$app"
  codesign --verify --strict --deep "$app"
done
