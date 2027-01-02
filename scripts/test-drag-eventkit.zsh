#!/bin/zsh
set -eu
cd "${0:A:h:h}"
device=${1:?Supply a booted, disposable iOS simulator UDID}
mkdir -p build/drag-lab
out=$(mktemp -d build/drag-lab/eventkit.XXXXXX)
app=$out/EventKitDrop.app
mkdir -p "$app" "$out/src/Packages" "$out/src/Phone" "$out/src/Apps/Tasks"
cp -R apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace} "$out/src/Packages/"
cp apple/Phone/*.swift "$out/src/Phone/"
cp apple/Apps/Tasks/Model.swift "$out/src/Apps/Tasks/"
cp -R apple/Apps/Tasks/Features "$out/src/Apps/Tasks/"
cp tests/drag-lab/checks/EventKitDrop.swift "$out/src/"
sed -i '' 's/@main struct HaruPhone/struct HaruPhone/' "$out/src/Phone/Phone.swift"
export SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun swiftc -whole-module-optimization -num-threads 3 -parse-as-library -D TASKS -module-cache-path build/modules \
  -sdk "$SDKROOT" -target arm64-apple-ios17.0-simulator -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
  -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
  "$out/src"/*.swift "$out/src"/Packages/**/*.swift "$out/src"/Phone/*.swift "$out/src"/Apps/Tasks/**/*.swift target/aarch64-apple-ios-sim/release/libharu_ffi.a -lsqlite3 -o "$app/EventKitDrop"
id=dev.haru.draglab.eventkit.$(uuidgen)
python3 - "$app/Info.plist" "$id" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as f:
    plistlib.dump(dict(CFBundleIdentifier=sys.argv[2], CFBundleExecutable="EventKitDrop", CFBundleName="EventKitDrop",
        CFBundlePackageType="APPL", CFBundleVersion="1", CFBundleShortVersionString="1.0",
        MinimumOSVersion="17.0", UIDeviceFamily=[1,2], UILaunchScreen={},
        NSCalendarsFullAccessUsageDescription="Move and remove a test event in a temporary local simulator calendar."), f)
PY
codesign -s - -f "$app"
xcrun simctl install "$device" "$app"
trap 'xcrun simctl uninstall "$device" "$id"' EXIT
xcrun simctl privacy "$device" grant calendar "$id"
xcrun simctl launch --console "$device" "$id" | tee "$out/result.log"
grep -q '^PASS EventKit' "$out/result.log"
