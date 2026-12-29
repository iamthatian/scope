#!/bin/zsh
# Build and run the editor benchmark corpus.
#
#   ./scripts/bench-editor.sh [--json] [--strict] [--quick] [--output path]
#
# Signposts are emitted continuously under subsystem "Haru", category "Editor".
# Capture a release trace with Instruments:
#
#   ./scripts/bench-editor.sh --profile [template] [benchmark args...]
#
# Default template is "Time Profiler"; "Allocations" and "Animation Hitches"
# are supported xctrace templates. The emitted OSSignposter intervals also show
# up in the Points of Interest instrument when added to a custom template.
# Traces are written under build/benchmarks/editor.trace and opened with:
#
#   open build/benchmarks/editor.trace
set -eu
cd "${0:A:h:h}"
[[ -f build/bindings/haru_ffi.swift ]] || ./scripts/bindings.sh
mkdir -p build/benchmarks
binary=build/benchmarks/benchEditor
if [[ ! -x "$binary" || "${HARU_BENCH_REBUILD:-1}" == "1" ]]; then
  swiftc -O -whole-module-optimization -D HARU_BENCH -D TASKS -num-threads 4 \
    -parse-as-library -module-cache-path build/modules \
    -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I apple/Doodle -I build/bindings \
    -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
    apple/Packages/{HaruCoreBridge,HaruSharedUI,HaruPlatform,HaruEditor,HaruUI,HaruCloudKit}/*.swift \
    apple/Apps/Tasks/*.swift tests/editor/Benchmark.swift \
    target/release/libharu_ffi.a build/doodle/macosx/libHaruScene.a \
    -framework Metal -framework QuartzCore -framework AppKit -lsqlite3 -o "$binary"
fi
if [[ "${1:-}" == "--profile" ]]; then
  shift
  template="${1:-Time Profiler}"
  [[ $# -gt 0 ]] && shift
  trace=build/benchmarks/editor.trace
  rm -rf "$trace" build/benchmarks/profile
  mkdir -p build/benchmarks/profile
  xcrun xctrace record --template "$template" --output "$trace" --launch -- \
    "$binary" --output build/benchmarks/profile/metrics.json "$@"
  echo "Saved Instruments trace: $trace"
else
  exec "$binary" "$@"
fi
