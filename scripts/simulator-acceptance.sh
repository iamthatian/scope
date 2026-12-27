#!/bin/zsh
# New device on every run. No personal app, calendar or iCloud data is used.
set -euo pipefail
cd "${0:A:h:h}"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
unset SDKROOT SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION MACOSX_DEPLOYMENT_TARGET
unset BUILT_PRODUCTS_DIR CONFIGURATION_BUILD_DIR TARGET_BUILD_DIR OBJROOT SYMROOT DSTROOT
unset ARCHS CURRENT_ARCH PLATFORM_NAME EFFECTIVE_PLATFORM_NAME CONFIGURATION XCODE_DEVELOPER_DIR_PATH
mkdir -p build/release
exec >build/release/acceptance.log 2>&1
date
products=(Tasks Notes Journal)
if [[ "${HARU_MEDIA_ONLY:-0}" == 1 ]]; then
  products=(Notes Journal)
  export HARU_MEDIA_TESTS=1
fi
case "${HARU_ACCEPTANCE_PRODUCT:-}" in
  Tasks|Notes|Journal) products=("$HARU_ACCEPTANCE_PRODUCT") ;;
  '') ;;
  *) echo 'Choose Tasks, Notes or Journal'; exit 2 ;;
esac
# Build with Xcode so each simulator executable has its Keychain entitlements.
for product in "${products[@]}"; do
  xcodebuild -quiet -project apple/HaruPhone.xcodeproj -scheme "Haru${product}Phone" \
    -destination 'generic/platform=iOS Simulator' -configuration Debug \
    -derivedDataPath "$PWD/build/release/accept-dd" COMPILER_INDEX_STORE_ENABLE=NO \
    'OTHER_SWIFT_FLAGS=$(inherited) -D HARU_ACCEPTANCE' build
  root="build/release/accept-dd/Build/Products/Debug-iphonesimulator/Haru$product.app"
  [[ -x "$root/Haru$product" ]]
  echo "PASS simulator build $product"
done
runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json,sys
items=[r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and ".iOS-" in r["identifier"]]
print(max(items,key=lambda r:tuple(map(int,r["version"].split("."))))["identifier"])')
device=$(xcrun simctl create "Haru acceptance $(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")
[[ -n "$device" ]]
echo "Disposable iPhone 17 $device $runtime"
cleanup() {
  xcrun simctl shutdown "$device" || true
  xcrun simctl delete "$device" || echo "FAIL simulator cleanup $device"
}
trap cleanup EXIT
xcrun simctl bootstatus "$device" -b
xcrun simctl ui "$device" content_size accessibility-extra-extra-extra-large
xcrun simctl ui "$device" increase_contrast enabled
result=0
for product in "${products[@]}"; do
  echo "Testing $product"
  app="dev.ianpark.haru-${product:l}"
  xcrun simctl install "$device" "$PWD/build/release/accept-dd/Build/Products/Debug-iphonesimulator/Haru$product.app"
  if [[ "$product" == Tasks ]]; then
    xcrun simctl privacy "$device" grant calendar "$app"
  fi
  container=$(xcrun simctl get_app_container "$device" "$app" data)
  verdict="$container/Documents/acceptance.txt"
  if [[ "$product" == Tasks ]]; then
    python3 - "$container/Documents" <<'PYFIX'
from pathlib import Path
import json,sys
dest = Path(sys.argv[1])
dest.mkdir(exist_ok=True)
for name in ('pull','issue'):
    src=Path('build/release/github', name+'.json')
    value=json.loads(src.read_text()) if src.exists() else dict(title='Sample',state='closed' if name=='pull' else 'open',merged=True if name=='pull' else None)
    value["html_url"]="https://github.com/fixture/sample/"+("pull/2" if name=="pull" else "issues/1")
    (dest/(name+'.json')).write_text(json.dumps(value))
PYFIX
  fi
  if [[ "$product" != Tasks && "${HARU_MEDIA_TESTS:-0}" == 1 ]]; then
    python3 tests/platform/stage_media.py "$product" "$container/Documents"
  fi
  SIMCTL_CHILD_HARU_MEDIA_ONLY="${HARU_MEDIA_ONLY:-0}" SIMCTL_CHILD_HARU_DISPOSABLE=1 SIMCTL_CHILD_HARU_UX_BENCH=1 xcrun simctl launch --stdout="$PWD/build/release/$product-output.log" --stderr="$PWD/build/release/$product-error.log" "$device" "$app"
  for i in {1..60}; do [[ -s "$verdict" ]] && break; sleep 1; done
  if [[ -s "$verdict" ]]; then
    if [[ "$product" != Tasks && "${HARU_MEDIA_TESTS:-0}" == 1 ]] &&
      ! grep -q '^PASS pinned media fixtures after reopen' "$verdict"; then
      result=1
    fi
    cat "$verdict"
    echo
    if [[ "$product" == Tasks ]] && ! grep -q 'authenticated GitHub watch and rules (fixture)' "$verdict"; then
      echo "FAIL missing GitHub watch check"
      result=1
    fi
    if [[ "$product" != Tasks && "${HARU_MEDIA_ONLY:-0}" == 1 ]]; then
      grep -q '^PASS pinned media fixtures after reopen' "$verdict" || result=1
    elif ! grep -q '^PASS mounted editor' "$verdict" ||
       ! grep -q '^PASS local synchronizable Keychain lookup' "$verdict" ||
       ! grep -q '^Verified 40 imports' "$verdict" ||
       grep -Eq 'FAIL|OVER TARGET' "$verdict"; then
      result=1
    fi
  else
    echo "FAIL $product did not finish"
    result=1
  fi
  xcrun simctl terminate "$device" "$app" || true
done
trap - EXIT
xcrun simctl shutdown "$device" || true
xcrun simctl delete "$device"
if [[ "$result" == 0 ]]; then echo "PASS simulator acceptance"; fi
exit "$result"
