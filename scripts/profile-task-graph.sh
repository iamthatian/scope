#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
root="$PWD/build/task-graph-profile${GRAPH_PROFILE_SUFFIX:-}"
app="$root/HaruTasks.app/Contents"
if [[ ${1:-} == build ]]; then
  mkdir -p "$app/MacOS" "$root/obj"
  clang -O2 tests/scene/GraphBuildMonitor.c -o "$root/monitor"
  plutil -create xml1 "$app/Info.plist"
  for pair in CFBundleIdentifier:dev.ianpark.haru-tasks-graphprofile CFBundleExecutable:HaruTasks CFBundleName:HaruTasks CFBundlePackageType:APPL HaruTestDirectory:"$root/test"; do
    plutil -replace "${pair%%:*}" -string "${pair#*:}" "$app/Info.plist"
  done
  # Freeze inputs for the duration of an optimized whole-module build.
  src=$(mktemp -d "$root/sources.XXXXXX")
  mkdir -p "$src/apple/Apps" "$src/build" "$src/tests/scene" "$src/target/release"
  cp -cR apple/Packages "$src/apple/"
  cp -cR apple/Apps/Tasks "$src/apple/Apps/"
  cp -cR build/bindings "$src/build/"
  cp -c tests/scene/GraphAppProfile.swift "$src/tests/scene/"
  cp -c target/release/libharu_ffi.a "$src/target/release/"
  ln -s "$PWD/apple/Doodle" "$src/apple/Doodle"
  mkdir -p "$src/build/doodle/macosx"
  cp -c build/doodle/macosx/libHaruScene.a "$src/build/doodle/macosx/"
  cache="$PWD/build/modules"
  cd "$src"
  swiftc -O -whole-module-optimization -num-threads 6 -D TASKS -D GRAPH_PROFILE \
    -module-cache-path "$cache" -enable-bare-slash-regex -parse-as-library \
    -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I apple/Doodle -I build/bindings \
    -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
    apple/Packages/{HaruCoreBridge,HaruSharedUI,HaruPlatform,HaruEditor,HaruUI,HaruCloudKit}/*.swift \
    apple/Apps/Tasks/*.swift tests/scene/GraphAppProfile.swift target/release/libharu_ffi.a \
    build/doodle/macosx/libHaruScene.a -framework Metal -framework QuartzCore -lsqlite3 -o "$app/MacOS/HaruTasks"
  exit
fi
case "${1:-}" in
  baseline) export GRAPH_BASELINE=1 ;;
  metal) unset GRAPH_BASELINE ;;
  *) echo "Usage: $0 build|baseline|metal" >&2; exit 2 ;;
esac
if [[ ${GRAPH_COUNT:-25} != <2-2000> ]]; then
  echo "GRAPH_COUNT must be between 2 and 2000" >&2
  exit 2
fi
export HARU_TEST_DIR=$(mktemp -d /tmp/haru-graph.XXXXXX)
plutil -replace HaruTestDirectory -string "$HARU_TEST_DIR" "$app/Info.plist"
codesign --force --sign - "$root/HaruTasks.app"
echo "$HARU_TEST_DIR"
if [[ ! -x "$root/monitor" ]]; then
  clang -O2 tests/scene/GraphBuildMonitor.c -o "$root/monitor"
fi
"$root/monitor" "$app/MacOS/HaruTasks"
cp "$HARU_TEST_DIR/frames.csv" "$root/$1.csv"
if [[ ${GRAPH_VERIFY_120:-0} == 1 ]]; then
  python3 scripts/graph-frame-report.py --verify-120 "$root/$1.csv"
else
  python3 scripts/graph-frame-report.py "$root/$1.csv"
fi
