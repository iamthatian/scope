#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
out=build/search/HaruSearchBench.app/Contents
mkdir -p "$out/MacOS"
cat >"$out/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>HaruSearchBench</string>
<key>CFBundleIdentifier</key><string>dev.ianpark.HaruSearchBench</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>HaruSearchBench</string>
</dict></plist>
PLIST
swiftc -module-cache-path build/modules -parse-as-library -O -D HARU_SEARCH_WINDOW tests/search/Bench.swift \
  build/search/macosx/{Notes,Tasks,Journal}.o "${CARGO_TARGET_DIR:-target/search-release}/release/libharu_ffi.a" \
  build/doodle/macosx/libHaruScene.a -lsqlite3 -framework Metal -framework QuartzCore -o "$out/MacOS/HaruSearchBench"
codesign --force --sign - build/search/HaruSearchBench.app
