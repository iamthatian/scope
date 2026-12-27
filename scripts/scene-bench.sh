#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p build/doodle
if [[ ${1:-} != --reuse ]]; then
  cargo run --offline --locked -p haru-model --example scene_dag > build/doodle/layout.json
  scripts/doodle.sh macosx
  scripts/doodle.sh iphoneos
fi
app=build/doodle/HaruSceneBench.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
cp build/doodle/layout.json "$app/Resources/"
cat >"$app/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleName</key><string>HaruSceneBench</string>
<key>CFBundleExecutable</key><string>HaruSceneBench</string>
<key>CFBundleIdentifier</key><string>dev.ianpark.HaruSceneBench</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
swiftc -target arm64-apple-macos26 -module-cache-path build/modules -D SCENE_BENCH -O -whole-module-optimization -parse-as-library -I apple/Doodle tests/scene/Bench.swift apple/Packages/HaruCoreBridge/Graph.swift apple/Packages/HaruSharedUI/{DoodleSurface,CanvasIndex}.swift build/doodle/macosx/libHaruScene.a -framework Metal -framework QuartzCore -o "$app/MacOS/HaruSceneBench"
codesign --force --sign - "${app:h}"
