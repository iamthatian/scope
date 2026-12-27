#!/bin/zsh
# Run from the Paired Haru scheme on My Mac. Never uninstall an existing app.
set -euo pipefail
cd "${0:A:h:h}"
[[ "$CONFIGURATION" == LiveTest && "${BUILT_PRODUCTS_DIR:t}" == LiveTest ]] || exit 2
macApps=$BUILT_PRODUCTS_DIR
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
unset SDKROOT SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION MACOSX_DEPLOYMENT_TARGET
unset BUILT_PRODUCTS_DIR CONFIGURATION_BUILD_DIR TARGET_BUILD_DIR OBJROOT SYMROOT DSTROOT
unset ARCHS CURRENT_ARCH PLATFORM_NAME EFFECTIVE_PLATFORM_NAME CONFIGURATION XCODE_DEVELOPER_DIR_PATH
export HARU_LIVE_ID=$(uuidgen)
export HARU_PAIRED=1
logs="$PWD/build/paired/$HARU_LIVE_ID"
mkdir -p "$logs"
exec >"$logs/run.log" 2>&1
echo "$HARU_LIVE_ID" >build/paired/latest
date
echo "Paired run $HARU_LIVE_ID"
id=$(xcrun devicectl list devices --timeout 20 | python3 -c '
import re,sys
devices=re.findall(r"([A-Fa-f0-9-]{20,})\s+(?:\(UDID\)\s+)?connected\s+iPhone[^\n]*?\s+physical[ \t]*$", sys.stdin.read(),re.M)
if len(devices)!=1: sys.exit("Expected exactly one connected physical iPhone")
print(devices[0])')
[[ -n "$id" ]]
xcrun devicectl device info lockState --device "$id" --timeout 15 >"$logs/lock.log"
echo "PASS paired iPhone"
dd="$PWD/build/paired/dd"
phoneApps="$dd/Build/Products/Debug-iphoneos"
products=(Tasks Notes Journal)
for product in $products; do
  echo "Building $product"
  xcodebuild -quiet -project apple/HaruPhone.xcodeproj -scheme "Haru${product}Phone" \
    -destination 'generic/platform=iOS' -configuration Debug -derivedDataPath "$dd" \
    COMPILER_INDEX_STORE_ENABLE=NO build >"$logs/$product-build.log" 2>&1 || {
      grep -i 'error:' "$logs/$product-build.log" | tail -5
      exit 1
    }
  for app in "$macApps/Haru$product.app" "$phoneApps/Haru$product.app"; do
    codesign --verify --strict --deep "$app"
    codesign -d --entitlements :- "$app" | python3 -c '
import plistlib,sys
e=plistlib.loads(sys.stdin.buffer.read())
env=e.get("com.apple.developer.icloud-container-environment")
push=e.get("aps-environment", e.get("com.apple.developer.aps-environment"))
print("Signed environment", env, "push", push)
if (env not in ("Development", None) or push!="development"
    or (env is None and not (e.get("get-task-allow") or e.get("com.apple.security.get-task-allow")))
    or e.get("com.apple.developer.icloud-container-identifiers")!=["iCloud.dev.ianpark.haru-"+sys.argv[1].lower()]):
    sys.exit("Refusing an unexpected CloudKit container or environment")
' "$product"
  done
done
mac_phase() {
  echo "Mac $1 $2"
  "$macApps/Haru$1.app/Contents/MacOS/Haru$1" "$2"
}
phone_phase() {
  local product=$1 phase=$2 bundle="dev.ianpark.haru-${1:l}"
  local result="$logs/$product-$phase.txt" log="$logs/$product-$phase.log"
  echo "iPhone $product $phase"
  DEVICECTL_CHILD_HARU_LIVE_ID=$HARU_LIVE_ID DEVICECTL_CHILD_HARU_LIVE_PHASE=$phase \
    xcrun devicectl device process launch --device "$id" --timeout 25 --terminate-existing \
      --json-output "$log.json" "$bundle" >"$log" 2>&1 || { tail -5 "$log"; return 1; }
  for attempt in {1..48}; do
    sleep 2
    if xcrun devicectl device copy from --device "$id" --timeout 10 \
        --domain-type appDataContainer --domain-identifier "$bundle" \
        --source "Library/Caches/haru-$HARU_LIVE_ID-$phase.txt" --destination "$result" >>"$log" 2>&1; then
      cat "$result"
      echo
      if [[ "$phase" == purge ]]; then
        local pid=$(python3 -c 'import sys,json;print(json.load(open(sys.argv[1]))["result"]["process"]["processIdentifier"])' "$log.json")
        [[ "$pid" == <-> ]] && xcrun devicectl device process terminate --device "$id" --pid "$pid" --timeout 12 >>"$log" 2>&1 || return 1
      fi
      grep -Fxq "PASS $product $phase $HARU_LIVE_ID" "$result"
      return $?
    fi
  done
  echo "FAIL timed out on $product $phase"
  return 1
}
phone_editor() {
  local product=$1 bundle="dev.ianpark.haru-${1:l}" pid
  local result="$logs/$product-editor.txt" log="$logs/$product-editor.log"
  echo "iPhone $product editor"
  DEVICECTL_CHILD_HARU_UX_BENCH=1 DEVICECTL_CHILD_HARU_DEVICE_RUN=$HARU_LIVE_ID \
    xcrun devicectl device process launch --device "$id" --timeout 25 --terminate-existing \
      --json-output "$log.json" "$bundle" >"$log" 2>&1 || { tail -5 "$log"; return 1; }
  pid=$(python3 -c 'import sys,json;print(json.load(open(sys.argv[1]))["result"]["process"]["processIdentifier"])' "$log.json") || return 1
  [[ "$pid" == <-> ]] || return 1
  for attempt in {1..45}; do
    sleep 2
    if xcrun devicectl device copy from --device "$id" --timeout 10 \
        --domain-type appDataContainer --domain-identifier "$bundle" \
        --source "Library/Caches/haru-ux-$HARU_LIVE_ID.txt" --destination "$result" >>"$log" 2>&1; then
      cat "$result"
      echo
      break
    fi
  done
  xcrun devicectl device process terminate --device "$id" --pid "$pid" --timeout 12 >>"$log" 2>&1 || return 1
  [[ -f "$result" ]] && grep -q '^PASS mounted editor' "$result" && ! grep -q '^FAIL' "$result"
}
pending=()
phones=()
cleanup() {
  local result=0
  for p in $pending; do mac_phase "$p" cleanup || result=1; done
  for p in $phones; do phone_phase "$p" purge || result=1; done
  for p in $products; do mac_phase "$p" purgeFixtures || result=1; done
  return "$result"
}
trap cleanup EXIT
for p in $products; do
  xcrun devicectl device install app --device "$id" "$phoneApps/Haru$p.app" --timeout 90 >"$logs/$p-install.log" 2>&1
  mac_phase "$p" migrate
done
for p in Notes Journal; do mac_phase "$p" cross; done
result=0
for p in $products; do
  pending+=("$p")
  if ! mac_phase "$p" upload; then result=1; continue; fi
  phones+=("$p")
  if phone_phase "$p" receive && mac_phase "$p" verify && phone_phase "$p" confirm; then
    echo "PASS $p Mac to iPhone to Mac and trash after iPhone relaunch"
  else
    echo "FAIL $p paired verification"
    result=1
  fi
done
trap - EXIT
cleanup || result=1
for p in $products; do
  if ! phone_editor "$p"; then echo "FAIL $p physical editor"; result=1; fi
done
date
if [[ "$result" == 0 ]]; then echo 'PASS paired suite and cleanup'; else echo 'FAIL paired suite'; fi
exit "$result"
