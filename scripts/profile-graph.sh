#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p build
swiftc -O -g -parse-as-library -module-cache-path build/modules -D SCENE_BENCH -D TASKS \
  apple/Packages/HaruCoreBridge/Graph.swift apple/Packages/HaruComponents/Graph/Graph{Canvas,Interaction,Layout,Route,Metal}.swift \
  tests/scene/GraphFrames.swift -o build/graph-frames
xcrun xctrace record --template 'Animation Hitches' --time-limit 15s \
  --output "build/Graph-$(date +%s).trace" --launch -- "$PWD/build/graph-frames"
