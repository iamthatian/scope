#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p build
swiftc -O -parse-as-library -module-cache-path build/modules -D SCENE_BENCH -D TASKS \
  apple/Packages/HaruCoreBridge/Graph.swift apple/Packages/HaruComponents/Graph/{GraphLayout,GraphRoute,GraphInteraction,GraphMetal}.swift \
  tests/scene/Spatial.swift -o build/spatial-scene
build/spatial-scene
