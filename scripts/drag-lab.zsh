#!/bin/zsh
# Uses the local Tasks build's generated FFI bindings and static libraries.
set -eu
cd "${0:A:h:h}"
platform=${1:-mac}
out=build/drag-lab/$platform
app="$out/Haru Drag Lab.app"
flags=()
if [[ $platform = mac || $platform = check ]]; then
  bundle=$app/Contents
  bin=$bundle/MacOS
  libs=(target/release/libharu_ffi.a -framework Metal -framework QuartzCore)
elif [[ $platform = sim ]]; then
  bin=$app
  bundle=$app
  export SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)"
  flags=(-sdk "$SDKROOT" -target arm64-apple-ios17.0-simulator)
  libs=(target/aarch64-apple-ios-sim/release/libharu_ffi.a)
else
  echo 'Usage: scripts/drag-lab.zsh mac | check | sim [simulator UDID]' >&2
  exit 1
fi
mkdir -p "$bin"
python3 tests/drag-lab/prepare.py "$out" "$bundle" "$platform"
# A long whole-module build must see a single revision, even while apps are being edited.
snapshot=$(mktemp -d "$out/sources.XXXXXX")
mkdir -p "$snapshot/Packages" "$snapshot/Apps" "$snapshot/tests"
if [[ $platform = mac || $platform = check ]]; then
  cp -R apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace,HaruEditor} "$snapshot/Packages/"
  cp -R apple/Apps/Tasks apple/Apps/Mac "$snapshot/Apps/"
else
  cp -R apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace} "$snapshot/Packages/"
  mkdir -p "$snapshot/Apps/Tasks"
  cp apple/Apps/Tasks/Model.swift "$snapshot/Apps/Tasks/"
  cp -R apple/Apps/Tasks/Features "$snapshot/Apps/Tasks/"
  cp -R apple/Phone "$snapshot/Phone"
  cp "$out/Phone.swift" "$snapshot/Phone/Phone.swift"
fi
# Substitute the disposable comparison copies used by the lab.
cp "$out/AppleCalendar.swift" "$snapshot/Packages/HaruPlatform/AppleCalendar.swift"
cp "$out/CalendarPanel.swift" "$snapshot/Apps/Tasks/Features/Calendar/CalendarPanel.swift"
cp "$out/SearchActions.swift" "$snapshot/Packages/HaruComponents/Inputs/SearchActions.swift"
cp tests/drag-lab/*.swift "$snapshot/tests/"
if [[ $platform = check ]]; then
  sed -i '' 's/@main struct DragLab/struct DragLab/' "$snapshot/tests/Lab.swift"
  cp tests/drag-lab/checks/{MacRegions,CrossViewDrops}.swift "$snapshot/tests/"
fi
cp "${libs[1]}" "$snapshot/libharu_ffi.a"
libs[1]="$snapshot/libharu_ffi.a"
sources=("$snapshot"/tests/*.swift "$snapshot"/Packages/**/*.swift "$snapshot"/Apps/**/*.swift)
if [[ $platform = sim ]]; then sources+=("$snapshot"/Phone/*.swift); fi
xcrun swiftc -whole-module-optimization -num-threads 3 -parse-as-library -D TASKS -D HARU_BENCH -D HARU_DRAG_LAB \
  -module-cache-path build/modules "${flags[@]}" -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
  -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift "${sources[@]}" \
  "${libs[@]}" -lsqlite3 -o "$bin/DragLab"
codesign -s - -f "$app"
if [[ $platform = check ]]; then "$bin/DragLab"; fi
if [[ $platform = sim && -n ${2:-} ]]; then
  xcrun simctl install "$2" "$app"
  xcrun simctl launch --terminate-running-process "$2" dev.haru.draglab
fi
echo "$app"
