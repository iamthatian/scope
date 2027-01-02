#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
./scripts/bindings.sh
work=$(mktemp -d /tmp/haru-interactions.XXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir -p build/modules "$work/library"
cp -R apple/Apps apple/Packages build/bindings "$work/"
swiftc -O -whole-module-optimization -num-threads 8 -D TASKS -D HARU_BENCH \
  -module-cache-path build/modules -enable-bare-slash-regex -parse-as-library \
  -import-objc-header "$work/Packages/HaruCoreBridge/Core.h" -I "$work/bindings" \
  -Xcc -fmodule-map-file="$work/bindings/haru_ffiFFI.modulemap" "$work/bindings/haru_ffi.swift" \
  "$work"/Packages/{HaruCoreBridge,HaruPlatform,HaruCloudKit,HaruDocument,HaruEditor,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
  "$work"/Apps/Tasks/**/*.swift "$work"/Apps/Mac/**/*.swift tests/ux/TaskSidebarSmoke.swift \
  target/release/libharu_ffi.a \
  -framework Metal -framework QuartzCore -lsqlite3 -o "$work/sidebar"
HARU_TEST_DIR="$work/library" "$work/sidebar"
