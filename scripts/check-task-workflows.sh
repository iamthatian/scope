#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export HARU_TEST_DIR=$(mktemp -d /tmp/haru-workflows.XXXXXX)
trap 'rm -rf "$HARU_TEST_DIR"' EXIT
./scripts/bindings.sh
swiftc -D HARU_BENCH -D TASKS -whole-module-optimization -num-threads 4 -parse-as-library \
  -module-cache-path build/modules -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
  -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
  apple/Apps/Tasks/**/*.swift apple/Apps/Mac/**/*.swift tests/ux/TaskWorkflows.swift tests/ux/TaskSnapshots.swift target/release/libharu_ffi.a -framework Metal -framework QuartzCore -lsqlite3 -o "$HARU_TEST_DIR/runner"
export HARU_PREVIEW_HELPER="$HARU_TEST_DIR/HaruPreview"
swiftc -parse-as-library -O -D HARU_BENCH -D HARU_RENDER_HELPER -module-cache-path build/modules \
  apple/Packages/HaruRendering/Inline/InlineRenderer.swift -o "$HARU_PREVIEW_HELPER"
if [[ "${HARU_COLD_BENCH:-}" == 1 ]]; then
  python3 scripts/benchmark-cold-editor.py "$HARU_TEST_DIR/runner" "$@"
  exit
fi
if [[ "${HARU_HABITS_ONLY:-}" != 1 && "${HARU_EDITOR_ONLY:-}" != 1 ]]; then
  mkdir -p "$HARU_TEST_DIR/habits"
  HARU_HABITS_ONLY=1 HARU_TEST_DIR="$HARU_TEST_DIR/habits" "$HARU_TEST_DIR/runner"
fi
"$HARU_TEST_DIR/runner"
