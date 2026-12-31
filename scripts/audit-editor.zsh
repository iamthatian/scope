#!/bin/zsh
# Run from a visible Mac session. Supply a Markdown fixture as the only argument.
# Keep collecting independent scenarios after a failed performance gate.
set -eu
cd "${0:A:h:h}"
if (( $# > 1 )); then
  print -u2 "usage: $0 [document.md]"
  exit 2
fi
mkdir -p build/benchmarks
out=$(mktemp -d build/benchmarks/editor-audit.XXXXXXXX)
print "Audit directory $out"
args=(--task-window --large-library --rich-blocks)
if (( $# )); then
  [[ -s "$1" ]] || { print -u2 "Missing or empty fixture $1"; exit 2; }
  args+=(--stress-markdown "$1")
fi
result=0
run_editor_case() {
  local name=$1
  shift
  print "Running $name"
  if ! ./scripts/bench-editor.sh --strict --output "$out/$name.json" "$@" >"$out/$name.log" 2>&1; then
    print -u2 "Failed $name. See $out/$name.log"
    [[ -s "$out/$name.json" ]] || exit 2
    result=1
  fi
}
export HARU_BENCH_REBUILD=1
run_editor_case suite
export HARU_BENCH_REBUILD=0
if ! ./scripts/bench-editor.sh --display-audit >"$out/display.log" 2>&1; then
  print -u2 "Failed display audit. See $out/display.log"
  result=1
fi
# The operation runner creates both fixtures for subsequent window scenarios.
run_editor_case operation --operation-audit "${args[@]}"
for scenario in video return scroll edit middle; do
  run_editor_case "$scenario" "--$scenario-audit" "${args[@]}" --media-dir build/benchmarks/operation-media
done
python3 scripts/report-editor-audit.py "$out" >"$out/report.md"
print "Report $out/report.md"
exit "$result"
