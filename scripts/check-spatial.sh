#!/bin/zsh
set -eu
cd "${0:A:h:h}"
[[ -f build/doodle/macosx/libHaruScene.a ]] || scripts/doodle.sh macosx
clang -O2 -Iapple/Doodle -mmacosx-version-min=26 tests/scene/Spatial.c \
  build/doodle/macosx/libHaruScene.a -o build/doodle/spatial
build/doodle/spatial
