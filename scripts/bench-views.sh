#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
./scripts/bindings.sh
work=$(mktemp -d /tmp/haru-interactions.XXXXXX)
trap 'rm -rf "$work"' EXIT
# Use one revision across products even if another build regenerates bindings
# or Swift files change while the benchmarks are running.
cp -R apple/Apps apple/Packages build/bindings tests/ux/{InteractionBench,TaskEvents,TaskTableBench,ScaleBench,DropCommits,NativeDrops,NativeLibraryChecks}.swift \
  target/release/libharu_ffi.a "$work/"
products=(Tasks Notes Journal)
events=${HARU_EVENTS:-0}
if [[ "$events" == native-drops ]]; then
  [[ "${HARU_NATIVE_MOUSE:-0}" == 1 ]] || { echo "Native drags require HARU_NATIVE_MOUSE=1 on an idle desktop" >&2; exit 2; }
  products=(Tasks Notes)
fi
if [[ "$events" == sidebar ]]; then
  export HARU_PHASES=sidebar HARU_CYCLES=1 HARU_INSPECTOR=1 HARU_NAVIGATION=0 HARU_REPLAY=0 HARU_DATED=0 HARU_DENSE=0
  events=1
fi
if [[ "$events" == drops ]]; then
  export HARU_PHASES=release HARU_CYCLES=1 HARU_DATED=1 HARU_REPLAY=0 HARU_DENSE=0
  if [[ "${HARU_DISPLAY:-0}" == 1 ]]; then export HARU_FRAMES=1; fi
  events=1
fi
# The scale runner is copied outside the temporary directory and needs
# a standalone executable. Only native input runs use the testable dylib.
if [[ "${HARU_SCALE:-0}" == 1 ]]; then events=0; fi
if [[ "$events" == rows ]]; then
  export HARU_CYCLES=1 HARU_PHASES=scroll HARU_LONG_SCROLL=1 HARU_BENCH_COUNT=1000
  export HARU_INSPECTOR=0 HARU_REPLAY=0 HARU_DATED=0
  events=1
  compare_rows=1
else
  compare_rows=0
fi
if [[ "$events" == frames ]]; then
  export HARU_FRAMES=1
  events=suite
fi
if [[ "$events" == graphics ]]; then events=suite; fi
if [[ "$events" == 1 || "$events" == suite ]]; then products=(Tasks); fi
if (( $# )); then products=("$@"); fi
optimization=(-O)
if [[ "${HARU_DIAGNOSTIC:-0}" == 1 ]]; then optimization=(-Onone); fi
for product in "${products[@]}"; do
  case "$product" in
    Notes|Tasks|Journal) ;;
    *) echo "Expected Notes, Tasks or Journal" >&2; exit 2 ;;
  esac
  export HARU_TEST_DIR="$work/$product"
  mkdir "$HARU_TEST_DIR"
  runner="$work/runner-$product"
  echo "$product • $optimization • ${HARU_BENCH_COUNT:-250} requested documents"
  flags=("$optimization" -D HARU_BENCH -D ${product:u} -module-cache-path build/modules
    -I "$work"/bindings -Xcc -fmodule-map-file="$work"/bindings/haru_ffiFFI.modulemap)
  if [[ "${HARU_LIBRARY_CHECKS:-0}" == 1 && "$product" != Tasks ]]; then
    flags+=(-D HARU_LIBRARY_CHECKS)
  fi
  if [[ "$compare_rows" == 1 || "${HARU_AUDIT:-0}" == 1 ]]; then flags+=(-gline-tables-only); fi
  sources=("$work"/bindings/haru_ffi.swift
    "$work"/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift
    "$work"/Apps/$product/**/*.swift "$work"/Apps/Mac/**/*.swift)
  libraries=("$work"/libharu_ffi.a -framework Metal -framework QuartzCore -lsqlite3)
  module=(-whole-module-optimization -import-objc-header "$work"/Packages/HaruCoreBridge/Core.h)
  if [[ "$events" == native-drops ]]; then
    case "$product" in
      Tasks) surfaces=(list board matrix timeline calendar board-column list-matrix list-calendar board-matrix calendar-matrix) ;;
      Notes) surfaces=(canvas) ;;
      *) echo "Native drag tests support Tasks and Notes" >&2; exit 2 ;;
    esac
    swiftc "${flags[@]}" "${module[@]}" -num-threads 8 -enable-testing -emit-library -emit-module \
      -module-name HaruBench -emit-module-path "$work/HaruBench.swiftmodule" \
      "${sources[@]}" "${libraries[@]}" -o "$work/libHaruBench.dylib"
    swiftc "${flags[@]}" -parse-as-library -I "$work" -L "$work" -lHaruBench \
      -Xlinker -rpath -Xlinker "$work" "$work/NativeDrops.swift" -o "$runner"
    for surface in "${surfaces[@]}"; do
      if [[ -n "${HARU_SURFACE:-}" && "$surface" != "$HARU_SURFACE" ]]; then continue; fi
      export HARU_TEST_DIR="$work/$product/$surface"
      mkdir "$HARU_TEST_DIR"
      if [[ "$product" == Tasks ]]; then "$runner" "$surface" seed; fi
      if [[ ${HARU_DROP_WORKERS:-0} != 0 ]]; then
        python3 tests/ux/loaded_drops.py "$runner" "$surface"
      else
        "$runner" "$surface"
      fi
    done
    continue
  fi
  if [[ ( "$events" == 1 || "$events" == suite ) && "$product" == Tasks ]]; then
    # Use the same optimized module for native input and the full model replay.
    swiftc "${flags[@]}" "${module[@]}" -num-threads 8 -enable-testing -emit-library -emit-module \
      -module-name HaruBench -emit-module-path "$work/HaruBench.swiftmodule" \
      "${sources[@]}" "${libraries[@]}" -o "$work/libHaruBench.dylib"
    swiftc "${flags[@]}" -D HARU_EVENT_MODULE -parse-as-library -I "$work" -L "$work" \
      -lHaruBench -Xlinker -rpath -Xlinker "$work" "$work"/{TaskEvents,TaskTableBench,InteractionBench,ScaleBench}.swift -o "$runner"
  else
    swiftc "${flags[@]}" "${module[@]}" -num-threads 4 -parse-as-library "${sources[@]}" \
      "$work"/{InteractionBench,ScaleBench,NativeLibraryChecks}.swift "${libraries[@]}" -o "$runner"
  fi
  if [[ "${HARU_SCALE:-0}" == 1 ]]; then
    destination="${HARU_SCALE_BIN:-build/scale}"
    mkdir -p "$destination"
    cp "$runner" "$destination/$product"
    continue
  fi
  if [[ "$events" == suite && "$product" == Tasks ]]; then
    function run_task_fixture() {
      local fixture=$1
      shift
      local directory="$work/$fixture"
      mkdir "$directory"
      echo "Tasks • $fixture"
      for action in seed run; do
        env HARU_TEST_DIR="$directory" HARU_CYCLES="${HARU_CYCLES:-3}" \
          HARU_REPLAY=0 HARU_BOARD_ONLY=0 HARU_DATED=0 HARU_IDLE=0 "$@" "$runner" "$action"
      done
    }
    if [[ "${HARU_EVENTS:-0}" == graphics ]]; then
      # Each workload starts in a fresh process. Reuse identical task IDs
      # across the dense selection, scrolling and Board runs.
      export HARU_CYCLES=1 HARU_BENCH_COUNT=250 HARU_INSPECTOR=0 HARU_DISPLAY=0
      export HARU_REPLAY=0 HARU_DATED=0 HARU_IDLE=0 HARU_HZ=120 HARU_FAST=1
      run_task_fixture cellActions HARU_PHASES=cellActions HARU_DENSE=0 HARU_NAVIGATION=1 HARU_FRAMES=0
      export HARU_DENSE=1 HARU_NAVIGATION=0
      "$runner" seed
      for workload in selection scroll selectedFrames board-y board-x; do
        fixture="$work/$workload"
        cp -R "$HARU_TEST_DIR" "$fixture"
        export HARU_FRAMES=1 HARU_AXIS=vertical HARU_PHASES="$workload"
        case "$workload" in
          selection) export HARU_FRAMES=0 HARU_PHASES='extendSelection select' ;;
          board-y) export HARU_PHASES=board ;;
          board-x) export HARU_PHASES=board HARU_AXIS=horizontal ;;
        esac
        HARU_TEST_DIR="$fixture" "$runner" run
      done
      continue
    fi
    if [[ "${HARU_CELL_PARITY:-0}" == 1 ]]; then
      # Reuse the same task identifiers at both widths.
      output=$(mktemp -d "$PWD/build/task-cell-parity.XXXXXX")
      echo "Task cell snapshots • $output"
      export HARU_CYCLES=1 HARU_BENCH_COUNT=250 HARU_INSPECTOR=0
      export HARU_PHASES=cellParity HARU_FRAMES=0 HARU_REPLAY=0 HARU_DATED=0
      for dense in 0 1; do
        seed="$work/seed-$dense"
        mkdir "$seed"
        HARU_TEST_DIR="$seed" HARU_DENSE="$dense" "$runner" seed
        for nav in 0 1; do
          label="dense-$dense-nav-$nav"
          fixture="$work/$label"
          cp -R "$seed" "$fixture"
          HARU_TEST_DIR="$fixture" HARU_DENSE="$dense" HARU_NAVIGATION="$nav" "$runner" run
          mkdir "$output/$label"
          cp "$fixture"/{idle,hover,selecting,extended}.png "$output/$label/"
          if [[ "$dense" == 0 ]]; then cp "$fixture/editing.png" "$output/$label/"; fi
        done
      done
      continue
    fi
    if [[ "${HARU_FRAMES:-0}" == 1 ]]; then
      export HARU_CYCLES=1 HARU_INSPECTOR="${HARU_INSPECTOR:-0}"
      # Compare the app's Instruments frame lifetimes with capture timestamps
      # in the same sweep. Opt in explicitly because these traces can be large.
      if [[ "${HARU_HITCH_TRACE:-0}" == 1 ]]; then
        output=$(mktemp -d "$PWD/build/task-hitches.XXXXXX")
        echo "Task frame trace • $output"
        export HARU_DENSE=1 HARU_BENCH_COUNT=250 HARU_REPLAY=0 HARU_DATED=0 HARU_IDLE=0
        export HARU_NAVIGATION="${HARU_NAVIGATION:-$HARU_INSPECTOR}" HARU_FAST="${HARU_FAST:-1}"
        export HARU_HZ="${HARU_HZ:-120}" HARU_DISPLAY="${HARU_DISPLAY:-1}"
        export HARU_PHASES="${HARU_PHASES:-selectedFrames}"
        "$runner" seed
        trace_args=()
        for key in HARU_TEST_DIR HARU_FRAMES HARU_CYCLES HARU_BENCH_COUNT HARU_DENSE HARU_REPLAY \
          HARU_DATED HARU_IDLE HARU_INSPECTOR HARU_NAVIGATION HARU_FAST HARU_HZ HARU_DISPLAY HARU_PHASES; do
          trace_args+=(--env "$key=${(P)key}")
        done
        xcrun xctrace record --template 'Animation Hitches' --time-limit 18s \
          --output "$output/list.trace" --target-stdout "$output/runner.log" \
          "${trace_args[@]}" --launch -- "$runner" run
        grep -E '^(pipeline|frames|displayed|window samples|cycle)' "$output/runner.log"
        grep -q '^cycle 1 released true true' "$output/runner.log"
        continue
      fi
      if [[ "${HARU_DENSE_MATRIX:-0}" == 1 ]]; then
        export HARU_DENSE=1 HARU_BENCH_COUNT=250 HARU_REPLAY=0 HARU_DATED=0 HARU_IDLE=0
        "$runner" seed
        # Each launch gets the same data without sharing selection or editors.
        function run_dense_fixture() {
          local phase=$1 bars=$2 hz=$3 fast=$4
          local fixture="$work/${phase}-${hz}hz-bars${bars}-fast${fast}"
          echo "Tasks • ${fixture:t}"
          cp -R "$HARU_TEST_DIR" "$fixture"
          HARU_TEST_DIR="$fixture" HARU_PHASES="$phase" HARU_FAST="$fast" HARU_HZ="$hz" \
            HARU_INSPECTOR="$bars" HARU_NAVIGATION="$bars" "$runner" run
        }
        for bars in 0 1; do
          for phase in passiveHits cellParity keyboardRows select extendSelection; do
            HARU_DISPLAY=0 run_dense_fixture "$phase" "$bars" 60 0
          done
        done
        for fast in 1 0; do
          for hz in 120 60; do
            for bars in 0 1; do
              for phase in scroll selectedFrames; do
                run_dense_fixture "$phase" "$bars" "$hz" "$fast"
              done
            done
          done
        done
        continue
      fi
      run_task_fixture listFrames HARU_PHASES=scroll
      run_task_fixture selectedFrames HARU_PHASES=selectedFrames
      # Dense fixtures exercise the list with all properties and nested tasks.
      if [[ "${HARU_DENSE:-0}" == 1 ]]; then continue; fi
      run_task_fixture boardFrames HARU_PHASES=board HARU_AXIS=vertical
      run_task_fixture boardHorizontal HARU_PHASES=board HARU_AXIS=horizontal
      run_task_fixture timelineVertical HARU_PHASES=timeline HARU_DATED=1 HARU_AXIS=vertical
      run_task_fixture timelineHorizontal HARU_PHASES=timeline HARU_DATED=1 HARU_AXIS=horizontal
      run_task_fixture matrixFrames HARU_PHASES=matrix
      run_task_fixture calendarFrames HARU_PHASES=calendar HARU_DATED=1
      continue
    fi
    run_task_fixture isolated HARU_REPLAY=1 HARU_BOARD_ONLY=1 HARU_VM=1
    run_task_fixture list HARU_PHASES='select fold scroll'
    run_task_fixture continuous HARU_PHASES=continuous HARU_CYCLES=1
    run_task_fixture selectionScroll HARU_PHASES=selectionScroll HARU_BENCH_COUNT=250 HARU_INSPECTOR=0 HARU_CYCLES=1
    run_task_fixture edges HARU_PHASES=edges HARU_BENCH_COUNT=250 HARU_INSPECTOR=0 HARU_CYCLES=1
    run_task_fixture groups HARU_TWO_GROUPS=1 HARU_PHASES='fold scroll' HARU_CYCLES=1
    run_task_fixture disclosures HARU_TWO_GROUPS=1 HARU_PHASES=disclosures HARU_CYCLES=1
    run_task_fixture fresh HARU_PHASES=scroll HARU_CYCLES=1
    run_task_fixture complete HARU_PHASES=complete HARU_CYCLES=1
    run_task_fixture picker HARU_PHASES=layoutPicker HARU_CYCLES=1
    run_task_fixture menus HARU_PHASES=menus HARU_CYCLES=1
    run_task_fixture paletteResults HARU_PHASES=paletteResults HARU_CYCLES=1
    run_task_fixture nativeHabits HARU_PHASES=nativeHabits HARU_CYCLES=1
    run_task_fixture cellActions HARU_PHASES=cellActions HARU_DENSE=0 HARU_NAVIGATION=1 HARU_INSPECTOR=0 HARU_CYCLES=1
    run_task_fixture table HARU_PHASES=table HARU_BENCH_COUNT=250 HARU_INSPECTOR=0 HARU_CYCLES=1
    run_task_fixture rowHits HARU_PHASES=rowHits HARU_CYCLES=1
    run_task_fixture dated HARU_DATED=1 HARU_PHASES=timeline HARU_IDLE=1
    run_task_fixture other HARU_PHASES='timeline board' HARU_IDLE=1
    run_task_fixture full HARU_REPLAY=1
    continue
  fi
  if [[ "$compare_rows" == 1 && "$product" == Tasks ]]; then
    unset HARU_TABLE
    "$runner" seed
    # Each renderer opens its own copy of the identical seed. Rotate which
    # one starts first and keep trace overhead out of the timing runs.
    modes=(production native allocate)
    for round in {1..3}; do
      for mode in "${modes[@]}"; do
        echo "round $round • $mode"
        fixture="$work/$round-$mode"
        cp -R "$HARU_TEST_DIR" "$fixture"
        unset HARU_TABLE
        if [[ "$mode" != production ]]; then export HARU_TABLE="$mode"; fi
        HARU_TEST_DIR="$fixture" "$runner" run
      done
      modes=("${modes[@]:1}" "$modes[1]")
    done
    if [[ "${HARU_TRACE:-0}" == 1 ]]; then
      for mode in "${modes[@]}"; do
        unset HARU_TABLE
        trace_args=()
        if [[ "$mode" != production ]]; then trace_args=(--env HARU_TABLE="$mode"); fi
        fixture="$work/trace-$mode"
        cp -R "$HARU_TEST_DIR" "$fixture"
        xcrun xctrace record --template "${HARU_TRACE_TEMPLATE:-Time Profiler}" --time-limit 90s \
          --env HARU_TEST_DIR="$fixture" --env HARU_CYCLES=1 --env HARU_BENCH_COUNT=1000 \
          --env HARU_PHASES=scroll --env HARU_LONG_SCROLL=1 "${trace_args[@]}" \
          --output "$PWD/build/rows-$mode-$(date +%s).trace" --launch -- "$runner" run
      done
    fi
    continue
  fi
  "$runner" seed
  "$runner" run
  if [[ "${HARU_EVENTS:-0}" == drops && "$product" == Tasks ]]; then
    swiftc "${flags[@]}" -parse-as-library -I "$work" -L "$work" -lHaruBench \
      -Xlinker -rpath -Xlinker "$work" "$work/DropCommits.swift" -o "$work/commits"
    export HARU_TEST_DIR="$work/commits-fixture"
    mkdir "$HARU_TEST_DIR"
    "$runner" seed
    "$work/commits"
  fi
  if [[ "${HARU_TRACE:-0}" == 1 ]]; then
    xcrun xctrace record --template "${HARU_TRACE_TEMPLATE:-Animation Hitches}" --time-limit 90s \
      --env HARU_TEST_DIR="$HARU_TEST_DIR" --env HARU_CYCLES=1 \
      --env HARU_AUDIT="${HARU_AUDIT:-0}" --env HARU_AUDIT_COMPONENTS="${HARU_AUDIT_COMPONENTS:-0}" \
      --env HARU_OPEN_ONLY="${HARU_OPEN_ONLY:-0}" \
      --env HARU_SCROLL_ONLY="${HARU_SCROLL_ONLY:-0}" --env HARU_BENCH_COUNT="${HARU_BENCH_COUNT:-250}" \
      --output "$PWD/build/views-$product-$(date +%s).trace" --launch -- "$runner" run
  fi
done
