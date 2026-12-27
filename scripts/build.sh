#!/bin/zsh
set -eu
cd "${0:A:h:h}"
# Xcode launches external targets without the interactive shell's PATH.
export PATH="$PATH:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
./scripts/bindings.sh
mkdir -p build/Haru.iconset
swiftc -module-cache-path build/modules scripts/Icon.swift -o build/icon
products=(Tasks Notes Journal)
if (( $# )); then products=("$@"); fi
for product in "$products[@]"; do
  case "$product" in Tasks|Notes|Journal) ;; *) exit 2;; esac
  name=Haru$product
  scheme=haru-${product:l}
  root=build
  if [[ -n "${HARU_TEST_DIR:-}" ]]; then
    suffix=${HARU_TEST_LABEL:-test}
    root=build/$suffix
    scheme=$scheme-$suffix
  fi
  app="$root/$name.app/Contents"
  mkdir -p "$app/MacOS" "$app/Resources"
  cp "apple/PhoneConfig/$product.xcassets/HaruScene.imageset/Scene.png" "$app/Resources/HaruScene.png"
  build/icon "$app/Resources/Haru.icns" "$product"
  cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.ianpark.$scheme</string>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleName</key><string>Haru $product</string>
<key>CFBundleDisplayName</key><string>Haru $product</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2</string>
<key>CFBundleVersion</key><string>2</string>
<key>CFBundleIconFile</key><string>Haru.icns</string>
<key>NSFaceIDUsageDescription</key><string>Unlock your journal on this device.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Transcribe a recording on this device when you choose Transcribe.</string>
<key>NSMicrophoneUsageDescription</key><string>Record a voice attachment when you choose Start recording.</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>$scheme</string></array></dict></array>
</dict></plist>
PLIST
  if [[ "$product" == Journal ]]; then
    plutil -insert NSCalendarsFullAccessUsageDescription -string "Show events on the day you review in Journal. Events are not saved to your entries." "$app/Info.plist"
  fi
  if [[ "$product" == Tasks ]]; then
    plutil -insert NSCalendarsFullAccessUsageDescription -string "Show your Apple Calendar events beside tasks and add time blocks you confirm." "$app/Info.plist"
  fi
  if [[ -n "${HARU_TEST_DIR:-}" ]]; then plutil -replace CFBundleName -string "Haru $product ($suffix)" "$app/Info.plist"; plutil -replace CFBundleDisplayName -string "Haru $product ($suffix)" "$app/Info.plist"; plutil -replace HaruTestDirectory -string "$HARU_TEST_DIR" "$app/Info.plist"; fi
  ui=(apple/Packages/{HaruUI,HaruSharedUI}/*.swift)
  ui+=(apple/Packages/HaruEditor/*.swift)
  swiftc -whole-module-optimization -num-threads 4 -D ${product:u} -module-cache-path build/modules -enable-bare-slash-regex -parse-as-library -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I apple/Doodle -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruPlatform,HaruCloudKit}/*.swift "${ui[@]}" apple/Apps/$product/*.swift target/release/libharu_ffi.a build/doodle/macosx/libHaruScene.a -framework Metal -framework QuartzCore -lsqlite3 -o "$app/MacOS/$name"
  codesign --force --sign - "$root/$name.app"
  codesign --verify --deep --strict "$root/$name.app"
done
