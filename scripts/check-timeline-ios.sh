#!/bin/zsh
# Render the task timeline using an isolated simulator and synthetic workspace.
set -euo pipefail
cd "${0:A:h:h}"
out="$PWD/build/timeline-ios"
mkdir -p "$out"
xcodebuild -quiet -project apple/HaruPhone.xcodeproj -scheme HaruTasksPhone \
  -destination 'generic/platform=iOS Simulator' -configuration Debug \
  -derivedDataPath "$out/dd" COMPILER_INDEX_STORE_ENABLE=NO \
  'OTHER_SWIFT_FLAGS=$(inherited) -D HARU_ACCEPTANCE' build
runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json,sys
items=[r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and ".iOS-" in r["identifier"]]
print(max(items,key=lambda r:tuple(map(int,r["version"].split("."))))["identifier"])')
device=$(xcrun simctl create "Haru timeline $(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")
[[ -n "$device" ]]
cleanup() {
  xcrun simctl shutdown "$device" || true
  xcrun simctl delete "$device"
}
trap cleanup EXIT
xcrun simctl bootstatus "$device" -b
app=dev.ianpark.haru-tasks
xcrun simctl install "$device" "$out/dd/Build/Products/Debug-iphonesimulator/HaruTasks.app"
container=$(xcrun simctl get_app_container "$device" "$app" data)
SIMCTL_CHILD_HARU_TIMELINE_SNAPSHOTS=1 SIMCTL_CHILD_HARU_DISPOSABLE=1 SIMCTL_CHILD_HARU_UX_BENCH=1 \
  xcrun simctl launch --stderr="$out/errors.log" "$device" "$app"
verdict="$container/Documents/acceptance.txt"
for i in {1..60}; do [[ -s "$verdict" ]] && break; sleep 1; done
cat "$verdict"
grep -q 'PASS Timeline snapshots' "$verdict"
cp "$container"/Documents/timeline-*.png "$out/"
