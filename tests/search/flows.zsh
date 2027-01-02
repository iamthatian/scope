#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
sdk=$1
case $sdk in
iphoneos) triple=arm64-apple-ios17.0 ;;
macosx) triple=arm64-apple-macos26.0 ;;
*) exit 2 ;;
esac
out=build/search/$sdk
mkdir -p "$out"
src=$(mktemp -d "$out/src.XXXXXX")
trap 'rm -rf "$src"' EXIT
cp -R apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace} "$src/"
for product in Notes Tasks Journal; do
  mkdir -p "$src/$product"
  cp apple/Apps/$product/Model.swift "$src/$product/"
  cp -R apple/Apps/$product/Features "$src/$product/"
done
cp tests/search/EncryptedFlow.swift "$src/"

for product in Notes Tasks Journal; do
  echo "$sdk $product"
  swiftc -parse-as-library -whole-module-optimization -Onone -emit-object -module-name Check$product \
    -sdk "$(xcrun --sdk $sdk --show-sdk-path)" -target "$triple" -swift-version 5 \
    -D HARU_SEARCH_E2E -D HARU_CIPHER_TEST -D ${product:u} -module-cache-path build/modules \
    -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings \
    -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
    "$src"/Haru*/**/*.swift \
    "$src/$product"/**/*.swift "$src/EncryptedFlow.swift" -o "$out/$product.o"
done
