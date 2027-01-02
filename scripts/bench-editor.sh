#!/bin/zsh
# Build and run the editor benchmark corpus.
#
#   ./scripts/bench-editor.sh [--json] [--strict] [--quick] [--output path]
#
#   ./scripts/bench-editor.sh --bookmark-audit
#   python3 tests/editor/link_preview.py build/benchmarks/benchEditor [--live]
# The first command checks local persistence, caret stability and undo.
# The second drives preview, embed, editing and PDF controls with a loopback
# fixture. --live adds a public GitHub PR and muted YouTube playback.
#
#   ./scripts/bench-editor.sh --stress --rich-blocks [--stress-markdown path]
# The rich workload prepends 32 sections with diagrams, equations and tables.
#
#   ./scripts/bench-editor.sh --scroll-audit --task-window --strict [--stress-markdown path] [--output path]
# --task-window mounts the Tasks workspace with navigation and properties open.
# Add --rich-blocks for 32 rich sections and a generated PNG in the task.
# Omit --task-window to measure just the editor.
# Keep the window visible. Four 8-second runs (2s with --quick) exercise
# 2,400 and 36,000 pt/s at 60 and 120 Hz. Above the display's maximum
# refresh rate a timer measures workload capacity only. Strict mode fails
# on stationary frames, forced block layouts, p99 above the frame budget,
# incomplete samples or more than 1% missed ticks.
#
#   ./scripts/bench-editor.sh --edit-audit --task-window --strict [--rich-blocks] [--stress-markdown path]
# Alternate scrolling with 30 editing actions per second of editing.
# Run eight cycles per speed and refresh rate, or one with --quick.
# Check failures and operations in each JSON row, including the SQLite reopen check.
#
#   ./scripts/bench-editor.sh --return-audit --task-window --rich-blocks --large-library --strict
# Hold Return before existing text at the bottom edge. Check the insertion
# line immediately after each key and again after a run-loop interval.
#
#   ./scripts/bench-editor.sh --middle-audit --task-window --large-library --rich-blocks --strict
# Start above an image halfway through the document. Alternate direct and
# marked Hangul input bursts with downward scrolling. Omit --quick for both.
# Use --media-dir build/benchmarks/operation-media for video and audio too.
#
#   ./scripts/bench-editor.sh --video-audit --task-window --rich-blocks --strict
# Sample the native player during edits above a synthetic inline movie.
#   ./scripts/bench-editor.sh --visual-video-audit
# Check captured pixels as well. Requires Screen Recording access and Pillow.
#
#   ./scripts/bench-editor.sh --operation-audit --task-window --rich-blocks --strict --output build/benchmarks/operations.json
# Includes per-command timings, typed lines above media and caret/scroll deltas.
# Supply --media-dir with test.mp4 and test.m4a to override generated fixtures.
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
if [[ "${1:-}" == "--visual-video-audit" && $# != 1 ]]; then
  print -u2 'The visual audit uses its own fixed window and testsrc2 fixture.'
  exit 2
fi
if (( (${@[(I)--operation-audit]} || ${@[(I)--video-audit]} || ${@[(I)--visual-video-audit]}) && ! ${@[(I)--media-dir]} )); then
  media=build/benchmarks/operation-media
  mkdir -p "$media"
  ffmpeg -nostdin -loglevel error -y -f lavfi -i testsrc2=size=640x360:rate=24:duration=2 -c:v libx264 -pix_fmt yuv420p "$media/test.mp4"
  ffmpeg -nostdin -loglevel error -y -f lavfi -i anullsrc=r=44100:cl=mono -t 2 -c:a aac "$media/test.m4a"
  set -- "$@" --media-dir "$media"
fi
binary=build/benchmarks/benchEditor
if [[ ! -x "$binary" || "${HARU_BENCH_REBUILD:-1}" == "1" ]]; then
  swiftc -O -whole-module-optimization -D HARU_BENCH -D TASKS -num-threads 4 \
    -parse-as-library -module-cache-path build/modules \
    -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings \
    -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
    apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
    apple/Apps/Tasks/**/*.swift apple/Apps/Mac/**/*.swift tests/editor/Benchmark.swift \
    target/release/libharu_ffi.a \
    -framework Metal -framework QuartzCore -framework AppKit -lsqlite3 -o "$binary"
fi
if [[ "${1:-}" == "--visual-video-audit" ]]; then
  out=$(mktemp -d build/benchmarks/visual-video.XXXXXXXX)
  print "Visual audit directory $out"
  swiftc -O -parse-as-library -module-cache-path build/modules tests/editor/CaptureVideo.swift -o "$out/capture"
  "$out/capture" "$binary" "$media" "$out/frames" >"$out/capture.log"
  exec python3 tests/editor/check_video.py "$out/frames"
elif [[ "${1:-}" == "--profile" ]]; then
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
