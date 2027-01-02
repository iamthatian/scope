#!/bin/zsh
# Use the app's generated bindings and libraries. Pass a booted simulator ID
# for UIKit, or no arguments for AppKit.
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build/modules build/editor-phase
dir=$(mktemp -d build/editor-phase/check.XXXXXX)
export HARU_TEST_DIR=$(mktemp -d /tmp/haru-editor-check.XXXXXX)
mkdir "$dir/src"
fixture=tests/ux/EditorSurfaces.swift
if [[ ${HARU_EDITOR_COMPARISON:-0} == 1 && $# == 0 ]]; then
  fixture=tests/editor/comparison/Native.swift
else
  cp tests/editor/ExtensionRegistryTests.swift "$dir/src/"
fi
cp apple/Packages/{HaruCoreBridge,HaruDocument,HaruSharedUI,HaruPlatform,HaruCloudKit}/*.swift "$fixture" "$dir/src/"
if (( $# == 0 )); then
  cp apple/Packages/{HaruUI,HaruEditor}/*.swift apple/Apps/Tasks/*.swift "$dir/src/"
  flags=()
  libs=(target/release/libharu_ffi.a -framework Metal -framework QuartzCore)
  bin=$dir/EditorSurfaces
else
  device=$1
  export SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)"
  cp apple/Phone/*.swift apple/Apps/Tasks/Model.swift "$dir/src/"
  sed -i '' 's/@main struct HaruPhone/struct HaruPhone/' "$dir/src/Phone.swift"
  flags=(-sdk "$SDKROOT" -target arm64-apple-ios17.0-simulator)
  libs=(target/aarch64-apple-ios-sim/release/libharu_ffi.a)
  app=$dir/EditorSurfaces.app
  mkdir "$app"
  bin=$app/EditorSurfaces
fi
xcrun swiftc -whole-module-optimization -num-threads 3 -parse-as-library -D TASKS -D HARU_BENCH \
  -enable-bare-slash-regex -module-cache-path build/modules "${flags[@]}" \
  -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings \
  -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
  "$dir/src"/*.swift "${libs[@]}" -lsqlite3 -o "$bin"
if (( $# == 0 )); then
  "$bin"
else
  id=local.haru.editorChecks.$(uuidgen)
  plutil -create xml1 "$app/Info.plist"
  plutil -insert CFBundleIdentifier -string "$id" "$app/Info.plist"
  plutil -insert CFBundleExecutable -string EditorSurfaces "$app/Info.plist"
  plutil -insert CFBundleName -string EditorSurfaces "$app/Info.plist"
  plutil -insert CFBundleVersion -string 1 "$app/Info.plist"
  plutil -insert CFBundlePackageType -string APPL "$app/Info.plist"
  plutil -insert UIDeviceFamily -json '[1,2]' "$app/Info.plist"
  plutil -insert UILaunchScreen -json '{}' "$app/Info.plist"
  codesign -s - -f "$app"
  xcrun simctl install "$device" "$app"
  trap 'xcrun simctl uninstall "$device" "$id"' EXIT
  xcrun simctl launch --console "$device" "$id" | tee "$dir/result"
  grep -q '^PASS UIKit structural movement' "$dir/result"
fi
