#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/modules
export HARU_PREVIEW_HELPER="$PWD/build/HaruPreview"
swiftc -parse-as-library -O -D HARU_BENCH -D HARU_RENDER_HELPER -module-cache-path build/modules \
  apple/Packages/HaruRendering/Inline/InlineRenderer.swift -o "$HARU_PREVIEW_HELPER"
swiftc -O -D HARU_BENCH -module-cache-path build/modules apple/Packages/HaruRendering/Inline/InlineRenderer.swift tests/editor/DiagramBench.swift -o build/diagram-bench
HARU_TEST_DIR="$PWD/build" build/diagram-bench
