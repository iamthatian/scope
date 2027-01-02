#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p build/canvas
swiftc -target arm64-apple-macos26 -module-cache-path build/modules -D SCENE_BENCH -D CANVAS_TEST -O -whole-module-optimization \
  -parse-as-library tests/scene/{Geometry,Palette,Smoke}.swift \
  apple/Packages/HaruCoreBridge/Graph.swift apple/Packages/HaruComponents/Canvas/{CanvasIndex,CanvasSurface,NativeDrawing}.swift \
  -o build/canvas/geometry
build/canvas/geometry
