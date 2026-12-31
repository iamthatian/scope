#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p build/canvas
if [[ ! -f target/release/libharu_ffi.a || crates/haru-model/src/canvas.rs -nt target/release/libharu_ffi.a ]] || ! grep -qs "case canvasDocument(" build/bindings/haru_ffi.swift; then
  scripts/bindings.sh
fi
swiftc -O -whole-module-optimization -module-cache-path build/modules -parse-as-library \
  -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift apple/Packages/HaruCoreBridge/CanvasDocument.swift \
  tests/scene/DocumentBench.swift target/release/libharu_ffi.a -lsqlite3 -o build/canvas/document
build/canvas/document
