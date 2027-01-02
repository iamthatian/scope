#!/bin/zsh
# Foreground macOS integration check. Send events only to the disposable Tasks app.
set -euo pipefail
cd "${0:A:h:h}"
work="$PWD/build/interaction"
app="$work/HaruInteraction.app/Contents"
mkdir -p "$app/MacOS"
flags=(-D HARU_BENCH -D TASKS -module-cache-path build/modules -I "$PWD/build/bindings"
  -Xcc -fmodule-map-file="$PWD/build/bindings/haru_ffiFFI.modulemap")
swiftc "${flags[@]}" -whole-module-optimization -import-objc-header "$PWD/apple/Packages/HaruCoreBridge/Core.h" \
  -num-threads 6 -enable-testing -emit-library -emit-module -module-name HaruBench \
  -emit-module-path "$work/HaruBench.swiftmodule" "$PWD/build/bindings/haru_ffi.swift" \
  "$PWD"/apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
  "$PWD"/apple/Apps/Tasks/**/*.swift "$PWD"/apple/Apps/Mac/**/*.swift target/release/libharu_ffi.a -framework Metal -framework QuartzCore -lsqlite3 \
  -o "$work/libHaruBench.dylib"
cat > "$app/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.ianpark.HaruInteractionChecks</string>
<key>CFBundleExecutable</key><string>HaruInteraction</string>
<key>CFBundleName</key><string>HaruInteraction</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
swiftc "${flags[@]}" -parse-as-library -I "$work" -L "$work" -lHaruBench \
  -Xlinker -rpath -Xlinker "$work" tests/interaction/LiveInteraction.swift -o "$app/MacOS/HaruInteraction"
export HARU_TEST_DIR=$(mktemp -d /tmp/haru-workflows.XXXXXX)
trap 'rm -rf "$HARU_TEST_DIR"' EXIT
"$app/MacOS/HaruInteraction"
