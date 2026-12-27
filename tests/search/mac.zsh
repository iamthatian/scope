#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-target/search-release}
cargo build --offline --locked --release -p haru-ffi --lib --features search-bench
tests/search/flows.zsh macosx
swiftc -module-cache-path build/modules -parse-as-library -O tests/search/Bench.swift build/search/macosx/{Notes,Tasks,Journal}.o \
  "$CARGO_TARGET_DIR/release/libharu_ffi.a" build/doodle/macosx/libHaruScene.a \
  -lsqlite3 -framework Metal -framework QuartzCore -o build/search/macosx/bench
build/search/macosx/bench
