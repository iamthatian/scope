#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
dev=${1:?Pass the identifier of a booted iPhone simulator}
dir=$(mktemp -d /tmp/haru-first.XXXXXX)
app="$dir/Probe.app"
id="dev.haru.probe.firstpaste.$(uuidgen)"
trap 'xcrun simctl uninstall "$dev" "$id" >/dev/null 2>&1 || true; rm -rf "$dir"' EXIT
mkdir "$app"
cp -R apple/InlineRender "$app/"
cat >"$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleExecutable</key><string>Probe</string>
<key>CFBundleName</key><string>Probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>UILaunchScreen</key><dict/>
</dict></plist>
PLIST
xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios18.0-simulator" -parse-as-library \
  apple/Packages/HaruRendering/Inline/InlineRenderer.swift tests/editor/FirstPasteSimulator.swift -o "$app/Probe"
codesign -s - -f "$app"
for mode in baseline warm demand immediate immediate demand warm baseline; do
  xcrun simctl install "$dev" "$app"
  SIMCTL_CHILD_HARU_PROBE_MODE=$mode xcrun simctl launch "$dev" "$id" >/dev/null
  file="$(xcrun simctl get_app_container "$dev" "$id" data)/Documents/report.txt"
  for attempt in {1..150}; do
    if [[ -f "$file" ]]; then break; fi
    sleep 0.5
  done
  cat "$file"
  grep -q "^$mode ok=1" "$file"
  xcrun simctl uninstall "$dev" "$id"
done
