#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export HARU_TEST_DIR=$(mktemp -d /tmp/haru-views.XXXXXX)
trap 'rm -rf "$HARU_TEST_DIR"' EXIT
products=(Notes Tasks Journal)
if (( $# )); then products=("$@"); fi
for product in "${products[@]}"; do
  swiftc -D HARU_BENCH -D ${product:u} -whole-module-optimization -num-threads 4 -parse-as-library \
    -module-cache-path build/modules -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
    -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
    build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
    apple/Apps/$product/**/*.swift apple/Apps/Mac/**/*.swift tests/ux/ViewMemory.swift target/release/libharu_ffi.a \
    -framework Metal -framework QuartzCore -lsqlite3 -o "$HARU_TEST_DIR/runner-$product"
  "$HARU_TEST_DIR/runner-$product"
done
