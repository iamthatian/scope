#!/bin/zsh
# Apple Silicon, iPhone 17 simulator. Fixtures use fixed point coordinates.
set -euo pipefail
cd "${0:A:h:h}"
./scripts/bindings.sh
dir=$(mktemp -d /tmp/haru-touch.XXXXXX)
device=""
cleanup() {
  if [[ -n "$device" ]]; then
    xcrun simctl shutdown "$device" || true
    xcrun simctl delete "$device"
  fi
  rm -rf "$dir"
}
trap cleanup EXIT
cp -R apple/Apps apple/Packages build/bindings "$dir/"
device=$(xcrun simctl create HaruTouch com.apple.CoreSimulator.SimDeviceType.iPhone-17)
xcrun simctl boot "$device"
(
export SDKROOT=$(xcrun --sdk iphonesimulator --show-sdk-path)
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export RUSTC="$(rustup which --toolchain stable rustc)"
DYLD_LIBRARY_PATH="$("$RUSTC" --print sysroot)/lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" \
  cargo build --offline --locked --release --lib -p haru-ffi --target aarch64-apple-ios-sim
for product in Notes Tasks; do
  app="$dir/$product.app"
  mkdir -p "$app"
  python3 - "$app" "$product" <<'PY'
import plistlib,sys
app, name = sys.argv[1:]
with open(app + "/Info.plist", "wb") as f:
    plistlib.dump(dict(CFBundleIdentifier="dev.haru.bench." + name, CFBundleExecutable=name,
        CFBundleName=name, CFBundlePackageType="APPL", CFBundleShortVersionString="1.0",
        CFBundleVersion="1", MinimumOSVersion="17.0", UIDeviceFamily=[1], UILaunchScreen={},
        UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes":False,"UISceneConfigurations":{}},
        CADisableMinimumFrameDurationOnPhone=True), f)
PY
  work="$dir/$product"
  mkdir -p "$work/obj"
  sources=("$dir/bindings/haru_ffi.swift" "$dir"/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift
    "$dir/Apps/$product/Model.swift" "$dir/Apps/$product/Features"/**/*.swift)
  python3 - "$work" "${sources[@]}" <<'PY'
import json, sys
with open(sys.argv[1] + "/map.json", "w") as f:
    json.dump({p: {"object": f"{sys.argv[1]}/obj/{i}.o"} for i,p in enumerate(sys.argv[2:])}, f)
PY
  flags=(-O -parse-as-library -module-cache-path build/modules -sdk "$SDKROOT"
    -target arm64-apple-ios17.0-simulator -D ${product:u} -I "$dir/bindings"
    -Xcc -fmodule-map-file="$dir/bindings/haru_ffiFFI.modulemap")
  swiftc "${flags[@]}" -D HARU_BENCH -enable-batch-mode -j8 -driver-batch-count 10 \
    -import-objc-header "$dir/Packages/HaruCoreBridge/Core.h" -enable-testing -emit-object -emit-module \
    -module-name TouchUI -emit-module-path "$work/TouchUI.swiftmodule" \
    -output-file-map "$work/map.json" "${sources[@]}"
  swiftc "${flags[@]}" -I "$work" tests/ux/TouchFixture.swift "$work"/obj/*.o \
    target/aarch64-apple-ios-sim/release/libharu_ffi.a -lsqlite3 -o "$app/$product"
  codesign -s - -f "$app"
  xcrun simctl install "$device" "$app"
done
)
count=${HARU_DROP_SAMPLES:-3}
start=$(date "+%Y-%m-%d %H:%M:%S")
xcodebuild -project tests/ux/TouchDrops.xcodeproj -scheme TouchDrops -derivedDataPath "$dir/dd" \
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO test -test-iterations "$count"
# The isolated simulator's drag service sees touch-up after UIKit cancels
# the app's touch. A missing record must never fall back to the callback.
xcrun simctl spawn "$device" log show --start "$start" --style ndjson \
  --predicate 'process == "druid" AND eventMessage BEGINSWITH "Observed touch up for touch"' >"$dir/lifts.jsonl"
for route in canvas board matrix timeline; do
  product=Tasks
  if [[ $route == canvas ]]; then product=Notes; fi
  data=$(xcrun simctl get_app_container "$device" dev.haru.bench.$product data)
  cp "$data/Documents/$route.txt" "$dir/"
done
python3 tests/ux/touch_latency.py "$dir" "$count"
