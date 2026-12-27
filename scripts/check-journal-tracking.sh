#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export HARU_TEST_DIR=$(mktemp -d /tmp/haru-tracking.XXXXXX)
trap 'rm -rf "$HARU_TEST_DIR"' EXIT
./scripts/bindings.sh
swiftc -D HARU_BENCH -D JOURNAL -whole-module-optimization -num-threads 4 -parse-as-library \
  -module-cache-path build/modules -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
  -I apple/Doodle -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruSharedUI,HaruPlatform,HaruEditor,HaruUI,HaruCloudKit}/*.swift \
  apple/Apps/Journal/*.swift tests/ux/JournalTracking.swift target/release/libharu_ffi.a build/doodle/macosx/libHaruScene.a -framework Metal -framework QuartzCore -lsqlite3 -o "$HARU_TEST_DIR/runner"
"$HARU_TEST_DIR/runner"
