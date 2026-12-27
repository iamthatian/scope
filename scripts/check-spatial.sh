#!/bin/zsh
set -eu
cd "${0:A:h:h}"
[[ -f build/doodle/macosx/libHaruScene.a ]] || scripts/doodle.sh macosx
clang -O2 -Iapple/Doodle -mmacosx-version-min=26 tests/scene/Spatial.c \
  build/doodle/macosx/libHaruScene.a -o build/doodle/spatial
build/doodle/spatial
swiftc -target arm64-apple-macos26 -module-cache-path build/modules -D SCENE_BENCH \
  -parse-as-library -I apple/Doodle tests/scene/Geometry.swift \
  apple/Packages/HaruCoreBridge/Graph.swift apple/Packages/HaruSharedUI/CanvasIndex.swift \
  build/doodle/macosx/libHaruScene.a -framework Metal -framework QuartzCore -o build/doodle/geometry
build/doodle/geometry
