#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d /tmp/haru-workflows.XXXXXX)
trap 'rm -rf "$work"' EXIT
export HARU_TEST_DIR="$work"
swiftc -D HARU_BENCH -D TASKS -whole-module-optimization -num-threads 4 -parse-as-library \
  -module-cache-path build/modules -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
  -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
  apple/Apps/Tasks/**/*.swift apple/Apps/Mac/**/*.swift tests/interaction/NativeInteraction.swift target/release/libharu_ffi.a \
  -framework Metal -framework QuartzCore -lsqlite3 -o "$work/check"
"$work/check"
