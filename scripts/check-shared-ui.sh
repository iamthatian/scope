#!/bin/zsh
set -eu
cd "${0:A:h:h}"
[[ -f build/bindings/haru_ffi.swift ]] || ./scripts/bindings.sh
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
for product in Notes Tasks Journal; do
  swiftc -whole-module-optimization -typecheck -module-cache-path build/modules -sdk "$sdk" -target arm64-apple-ios17.0-simulator \
    -D ${product:u} -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings \
    -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
    apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift apple/Apps/$product/Model.swift apple/Apps/$product/Features/**/*.swift
  echo "PASS iOS Simulator type check: $product"
done
