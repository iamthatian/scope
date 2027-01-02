#!/bin/zsh
set -eu
cd "${0:A:h:h}"
for product in Tasks Notes Journal; do
  xcrun swiftc -typecheck -module-cache-path build/modules -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -target arm64-apple-ios17.0 -D ${product:u} -D DEBUG -D HARU_APP_GROUPS -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift apple/Apps/$product/Model.swift apple/Apps/$product/Features/**/*.swift apple/Phone/*.swift
  echo PASS $product
done
