#!/bin/zsh
# Usage: scripts/bench-task-switches.sh [task counts...]
# Set HARU_DENSE_BASELINE to an older Tasks runner built with the same harness.
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d /tmp/haru-interactions.XXXXXX)
trap 'rm -rf "$work"' EXIT
if [[ -z "${HARU_DENSE_RUNNER:-}" ]]; then
  HARU_SCALE=1 HARU_SCALE_BIN="$work" ./scripts/bench-views.sh Tasks
  HARU_DENSE_RUNNER="$work/Tasks"
fi
export HARU_DENSE_SWITCH=${HARU_DENSE_SWITCH:-30}
export HARU_DENSE_PROJECT=${HARU_DENSE_PROJECT:-1}
export HARU_CYCLES=1
launches=${HARU_DENSE_LAUNCHES:-1}
# Hold both sidebar visibility and split restoration constant across paired launches.
sidebar=YES
if [[ "${HARU_NAVIGATION:-1}" == 0 ]]; then sidebar=NO; fi
[[ "$launches" == <1-100> && "$HARU_DENSE_SWITCH" == <1-10000> ]] || {
  echo "Expected 1–100 launches and 1–10000 samples per direction" >&2
  exit 2
}
if (( $# == 0 )); then set -- 1000 10000; fi
for count in "$@"; do
  [[ "$count" == <250-100000> ]] || { echo "Expected 250–100000 tasks" >&2; exit 2; }
  export HARU_BENCH_COUNT="$count"
  fixture=$(mktemp -d "$work/seed.XXXXXX")
  HARU_TEST_DIR="$fixture" "$HARU_DENSE_RUNNER" seed
  for ((launch = 1; launch <= launches; launch++)); do
    runners=("${HARU_DENSE_BASELINE:-}" "$HARU_DENSE_RUNNER")
    if (( launch % 2 == 0 )); then runners=("$HARU_DENSE_RUNNER" "${HARU_DENSE_BASELINE:-}"); fi
    for runner in "${runners[@]}"; do
      [[ -n "$runner" ]] || continue
      testdir=$(mktemp -d "$work/run.XXXXXX")
      cp -R "$fixture/." "$testdir/"
      echo "Tasks • $count dense tasks • launch $launch • $runner"
      HARU_TEST_DIR="$testdir" "$runner" -TaskSidebarVisible "$sidebar" -TaskRightSidebarVisible NO -TaskSplit.v2 "" run
      if [[ "${HARU_DENSE_CAPTURE:-0}" == 1 ]]; then
        output=$(mktemp -d "build/task-switch-$count.XXXXXX")
        cp "$testdir"/{List,Board,Matrix}.png "$output/"
        echo "Screenshots in $output"
      fi
    done
  done
done
