#!/bin/zsh
set -eu
cd "${0:A:h:h}"
scripts/check-spatial.sh
if [[ ! -f target/release/libharu_ffi.a || crates/haru-model/src/canvas.rs -nt target/release/libharu_ffi.a ]] || ! grep -qs "case canvasDocument(" build/bindings/haru_ffi.swift; then
  scripts/bindings.sh
fi
swiftc -module-cache-path build/modules -D TASKS -I build/bindings \
  -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
  apple/Packages/HaruCoreBridge/CanvasDocument.swift apple/Packages/HaruComponents/Canvas/{NativeDrawing,CanvasHandles}.swift \
  target/release/libharu_ffi.a -lsqlite3 \
  apple/Packages/HaruEditor/PencilSheet.swift tests/editor/SketchBoardTests.swift -o build/canvas/sketch
build/canvas/sketch
if [[ " $* " == *" --with-bindings "* ]]; then
  swiftc -module-cache-path build/modules -parse-as-library -I build/bindings \
    -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
    tests/scene/Transaction.swift target/release/libharu_ffi.a -lsqlite3 -o build/canvas/transaction && build/canvas/transaction
fi
if [[ " $* " == *" --handles "* ]]; then
  swiftc -module-cache-path build/modules -parse-as-library \
    apple/Packages/HaruComponents/Canvas/{NativeDrawing,CanvasHandles}.swift tests/scene/HandleProbe.swift \
    -o build/canvas/handle-probe
  build/canvas/handle-probe
fi
