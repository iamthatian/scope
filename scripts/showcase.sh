#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build/showcase
export HARU_TEST_DIR=$(mktemp -d /tmp/haru-showcase.XXXXXX)
trap 'rm -rf "$HARU_TEST_DIR"' EXIT
./scripts/bindings.sh
if (( ! $# )); then set -- Tasks Notes Journal; fi
for product in "$@"; do
  swiftc -D HARU_BENCH -D ${product:u} -module-cache-path build/modules -parse-as-library \
    -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings \
    -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
    apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
    apple/Apps/$product/**/*.swift apple/Apps/Mac/**/*.swift tests/ux/Showcase.swift target/release/libharu_ffi.a \
    -lsqlite3 -o "$HARU_TEST_DIR/render-$product"
  "$HARU_TEST_DIR/render-$product"
done
