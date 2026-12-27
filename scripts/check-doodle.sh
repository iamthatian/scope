#!/bin/zsh
set -eu
cd "${0:A:h:h}"
./scripts/doodle.sh macosx
clang -fobjc-arc -mmacosx-version-min=26 -Iapple/Doodle tests/scene/Smoke.m \
  build/doodle/macosx/libHaruScene.a -framework QuartzCore -framework Metal \
  -framework Foundation -o build/doodle/smoke
build/doodle/smoke
