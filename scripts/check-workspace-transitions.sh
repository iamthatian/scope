#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d /tmp/haru-transition.XXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir -p build/modules "$work/library"
./scripts/bindings.sh
cp -R apple/Apps apple/Packages build/bindings target/release/libharu_ffi.a "$work/"
swiftc -D HARU_BENCH -D TASKS -whole-module-optimization -num-threads 8 -parse-as-library \
  -module-cache-path build/modules -enable-bare-slash-regex \
  -import-objc-header "$work/Packages/HaruCoreBridge/Core.h" \
  -I "$work/bindings" -Xcc -fmodule-map-file="$work/bindings/haru_ffiFFI.modulemap" \
  "$work/bindings/haru_ffi.swift" \
  "$work"/Packages/{HaruCoreBridge,HaruPlatform,HaruCloudKit,HaruDocument,HaruEditor,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
  "$work"/Apps/Tasks/**/*.swift "$work"/Apps/Mac/**/*.swift tests/ux/WorkspaceTransitionBench.swift tests/ux/WindowChromeTests.swift \
  "$work/libharu_ffi.a" \
  -framework Metal -framework QuartzCore -lsqlite3 -o "$work/transition-bench"
HARU_TEST_DIR="$work/library" "$work/transition-bench"
