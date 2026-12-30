#!/bin/zsh
# Uses the local Tasks build's generated FFI bindings and static libraries.
set -eu
cd "${0:A:h:h}"
platform=${1:-mac}
out=build/drag-lab/$platform
app="$out/Haru Drag Lab.app"
flags=()
if [[ $platform = mac || $platform = check ]]; then
  flags=(-I apple/Doodle)
  bundle=$app/Contents
  bin=$bundle/MacOS
  libs=(target/release/libharu_ffi.a build/doodle/macosx/libHaruScene.a -framework Metal -framework QuartzCore)
  sources=(apple/Packages/{HaruUI,HaruEditor}/*.swift apple/Apps/Tasks/*.swift)
elif [[ $platform = sim ]]; then
  bin=$app
  bundle=$app
  export SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)"
  flags=(-sdk "$SDKROOT" -target arm64-apple-ios17.0-simulator)
  libs=(target/aarch64-apple-ios-sim/release/libharu_ffi.a)
  sources=(apple/Phone/*.swift apple/Apps/Tasks/Model.swift)
  sources=("${sources[@]:#apple/Phone/Phone.swift}" "$out/Phone.swift")
else
  echo 'Usage: scripts/drag-lab.zsh mac | check | sim [simulator UDID]' >&2
  exit 1
fi
mkdir -p "$bin"
python3 tests/drag-lab/prepare.py "$out" "$bundle" "$platform"
shared=(apple/Packages/{HaruCoreBridge,HaruSharedUI,HaruPlatform,HaruCloudKit}/*.swift)
for name in AppleCalendar CalendarPanel SearchActions; do
  shared=("${shared[@]:#*/$name.swift}" "$out/$name.swift")
done
# A long whole-module build must see a single revision, even while apps are being edited.
snapshot=$(mktemp -d "$out/sources.XXXXXX")
cp "${shared[@]}" "${sources[@]}" tests/drag-lab/*.swift "$snapshot/"
if [[ $platform = check ]]; then
  sed -i '' 's/@main struct DragLab/struct DragLab/' "$snapshot/Lab.swift"
  cp tests/drag-lab/checks/{MacRegions,CrossViewDrops}.swift "$snapshot/"
fi
cp "${libs[1]}" "$snapshot/libharu_ffi.a"
libs[1]="$snapshot/libharu_ffi.a"
if [[ $platform != sim ]]; then
  cp "${libs[2]}" "$snapshot/libHaruScene.a"
  libs[2]="$snapshot/libHaruScene.a"
fi
xcrun swiftc -whole-module-optimization -num-threads 3 -parse-as-library -D TASKS -D HARU_BENCH -D HARU_DRAG_LAB \
  -module-cache-path build/modules "${flags[@]}" -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
  -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift "$snapshot"/*.swift \
  "${libs[@]}" -lsqlite3 -o "$bin/DragLab"
codesign -s - -f "$app"
if [[ $platform = check ]]; then "$bin/DragLab"; fi
if [[ $platform = sim && -n ${2:-} ]]; then
  xcrun simctl install "$2" "$app"
  xcrun simctl launch --terminate-running-process "$2" dev.haru.draglab
fi
echo "$app"
