#!/bin/zsh
# Usage: scripts/bench-phone-lists.sh [Tasks|Notes|Journal]
# Measures real PhoneHome list layout in a disposable Apple Silicon simulator.
set -euo pipefail
cd "${0:A:h:h}"
product=${1:-Tasks}
case $product in Tasks|Notes|Journal) ;; *) echo "Expected Tasks, Notes or Journal" >&2; exit 2;; esac
./scripts/bindings.sh
export RUSTC="$(rustup which --toolchain stable rustc)"
export SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
triple=aarch64-apple-ios-sim
DYLD_LIBRARY_PATH="$("$RUSTC" --print sysroot)/lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" \
  cargo build -j 2 --offline --locked --release --lib -p haru-ffi --target "$triple"

dir=$(mktemp -d /tmp/haru-phone-list.XXXXXX)
device=""
cleanup() {
  if [[ -n "$device" ]]; then
    xcrun simctl shutdown "$device" || true
    xcrun simctl delete "$device"
  fi
  rm -rf "$dir"
}
trap cleanup EXIT
app="$dir/$product.app"
id="dev.haru.nativebench.$product"
if [[ "$product" == Notes && "${HARU_NOTE_DRAG:-0}" == 1 ]]; then
  id=dev.haru.phase5.notes.reuse
fi
mkdir "$app"

# Mount just the list while retaining the actual PhoneHome state and observation.
# Keep this in a temporary copy so it works against pre-migration sources too.
python3 - "$dir/Fixture.swift" "$app" "$product" "$id" <<'PY'
from pathlib import Path
import plistlib, sys
fixture, app, name, identifier = sys.argv[1:]
source = Path("apple/Phone/Phone.swift").read_text().replace("@main struct HaruPhone", "struct HaruPhone")
start = source.index("  var body: some View {", source.index("struct PhoneHome: View {"))
source = source[:start] + "  var body: some View { itemList }\n  private " + source[start:].lstrip().replace("var body:", "var originalBody:", 1)
Path(fixture).write_text(source + "\n" + Path("tests/ux/PhoneListBenchmark.swift").read_text())
Path(app, "Info.plist").write_bytes(plistlib.dumps(dict(
    CFBundleIdentifier=identifier, CFBundleExecutable=name, CFBundleName=name, CFBundlePackageType="APPL",
    CFBundleShortVersionString="1.0", CFBundleVersion="1", MinimumOSVersion="17.0", UIDeviceFamily=[1,2],
    CADisableMinimumFrameDurationOnPhone=True, UILaunchScreen={}, UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes":False, "UISceneConfigurations":{}})))
PY
sources=(apple/Phone/*.swift)
flags=()
if [[ -e apple/Apps/Tasks/Features/Detail/TaskPropertyStripPhone.swift ]]; then flags=(-D HARU_NATIVE_STRIP); fi
if [[ -e apple/Phone/RecordViewport.swift ]]; then flags+=(-D HARU_NATIVE_RECORDS); fi
if [[ "${HARU_AUDIT:-0}" == 1 ]]; then
  flags+=(-D HARU_DISPLAY_AUDIT -gline-tables-only tests/ux/DisplayAudit.swift)
fi
xcrun swiftc -O -whole-module-optimization -num-threads 2 -parse-as-library \
  -module-cache-path build/modules -sdk "$SDKROOT" -target arm64-apple-ios17.0-simulator \
  "${flags[@]}" -D ${product:u} -D HARU_BENCH -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
  -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
  apple/Apps/$product/Model.swift apple/Apps/$product/Features/**/*.swift "${sources[@]:#apple/Phone/Phone.swift}" "$dir/Fixture.swift" \
  target/$triple/release/libharu_ffi.a -lsqlite3 -o "$app/$product"
codesign -s - -f "$app"

device=$(xcrun simctl create HaruPhoneListBench "${HARU_BENCH_DEVICE:-com.apple.CoreSimulator.SimDeviceType.iPhone-17}")
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
if [[ "${HARU_AUDIT:-0}" == 1 && "${HARU_TRACE:-0}" == 1 ]]; then
  xcrun xctrace record --device "$device" --template 'Time Profiler' --time-limit 25s \
    --output "$PWD/build/mobile-$product-$(date +%s).trace" --launch -- "$id"
  xcrun simctl terminate "$device" "$id" 2>/dev/null || true
  xcrun simctl uninstall "$device" "$id"
  xcrun simctl install "$device" "$app"
fi
if [[ "$id" == dev.haru.phase5.notes.reuse ]]; then
  cp -R tests/ux/TouchDrops.xcodeproj "$dir/"
  cp tests/ux/NoteLibraryDrag.swift "$dir/TouchDrops.swift"
  xcodebuild -project "$dir/TouchDrops.xcodeproj" -scheme TouchDrops -derivedDataPath "$dir/dd" \
    -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO test
  exit
fi
container=$(xcrun simctl get_app_container "$device" "$id" data)
mkdir -p "$container/Documents/fixture"
launch=$(SIMCTL_CHILD_HARU_MATRIX_TEST="${HARU_MATRIX_TEST:-0}" SIMCTL_CHILD_HARU_BOARD_TEST="${HARU_BOARD_TEST:-0}" SIMCTL_CHILD_HARU_GALLERY_TEST="${HARU_GALLERY_TEST:-0}" SIMCTL_CHILD_HARU_TEST_DIR="$container/Documents/fixture" xcrun simctl launch \
  --stdout="$dir/stdout" --stderr="$dir/stderr" "$device" "$id")
result="$container/Documents/result.txt"
for i in {1..90}; do [[ -s "$result" ]] && break; sleep 1; done
if [[ ! -s "$result" ]]; then cat "$dir/stderr" >&2; exit 1; fi
cat "$result"
echo
if grep -qE 'FAIL|complete false' "$result"; then exit 1; fi
# The simulator process footprint is a host measurement, not device GPU memory.
pid=${launch##* }
if [[ "$launch" == "$id: "* && "$pid" == <-> ]]; then
  /usr/bin/vmmap -summary "$pid" | grep -E 'footprint|CoreAnimation|IOSurface|IOAccelerator|IOKit|CoreGraphics' || true
fi
