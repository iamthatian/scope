#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
# Exercise the same Bundle.main lookup as signed app builds.
app=build/OfflineRendering.app/Contents
mkdir -p build/modules "$app/MacOS" "$app/Resources"
cp -R apple/InlineRender "$app/Resources/"
./scripts/build-preview-helper.sh "$app/MacOS/HaruPreview"
swiftc -D HARU_RENDER_TEST -module-cache-path build/modules \
  apple/Packages/HaruRendering/Inline/InlineRenderer.swift tests/editor/OfflineRendering.swift \
  -o "$app/MacOS/OfflineRendering"
"$app/MacOS/OfflineRendering"
