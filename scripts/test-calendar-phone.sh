#!/bin/zsh
set -euo pipefail
unsetopt BG_NICE
cd "${0:A:h:h}"
out="$PWD/build/calendar-phone"
mkdir -p "$out"
exec > >(tee "$out/result.log") 2>&1
echo "Looking for an unlocked iPhone…"
id=${1:-$(xcrun xcdevice list --timeout 6 | python3 -c '
import json,sys
phones=[d["identifier"] for d in json.load(sys.stdin) if not d["simulator"] and d["available"] and d.get("modelName","").startswith("iPhone")]
if len(phones)!=1: sys.exit("Connect one unlocked iPhone or specify its UDID")
print(phones[0])')}
echo "Building and signing Tasks. The Rust build can take several minutes."
echo "Full build log: $out/build.log"
xcodebuild -project apple/HaruPhone.xcodeproj -scheme HaruTasksPhone -configuration Debug \
  -destination "platform=iOS,id=$id" -derivedDataPath "$out/derived" build >"$out/build.log" 2>&1 &
builder=$!
while kill -0 "$builder" 2>/dev/null; do
  sleep 3
  if (( SECONDS >= 15 && SECONDS % 15 < 3 )); then
    echo "Building Tasks · ${SECONDS}s elapsed"
  fi
done
if ! wait "$builder"; then
  grep -A6 -E '^error(\[|:)|: error:|^fatal error:' "$out/build.log" | head -40 || true
  tail -10 "$out/build.log"
  exit 1
fi
echo "Build succeeded. Installing Tasks and running calendar checks…"
bundle=dev.ianpark.haru-tasks
xcrun devicectl device install app --device "$id" "$out/derived/Build/Products/Debug-iphoneos/HaruTasks.app"
nonce=$(uuidgen)
DEVICECTL_CHILD_HARU_CALENDAR_PROBE="$nonce" xcrun devicectl device process launch --device "$id" --terminate-existing "$bundle"
for attempt in {1..15}; do
  sleep 2
  if xcrun devicectl device copy from --device "$id" --domain-type appDataContainer --domain-identifier "$bundle" --source "Library/Caches/$nonce.txt" --destination "$out/$nonce.txt" 2>/dev/null; then
    cat "$out/$nonce.txt"
    echo
    grep -q '^PASS calendar cases=25$' "$out/$nonce.txt"
    exit $?
  fi
done
echo "Missing probe result"
exit 1
