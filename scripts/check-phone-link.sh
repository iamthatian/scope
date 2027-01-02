#!/bin/zsh
# Compile and link the phone sources without provisioning or installing an app.
set -euo pipefail
cd "${0:A:h:h}"
[[ -f build/bindings/haru_ffi.swift ]] || ./scripts/bindings.sh
export RUSTC="$(rustup which --toolchain stable rustc)"
# rust-objcopy uses the LLVM dylib from the selected compiler, even when
# the cargo on PATH came from Homebrew. Keep this scoped to the Rust build.
rust_lib="$("$RUSTC" --print sysroot)/lib"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
tmp=$(mktemp -d /tmp/haru-phone.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
for platform in iphoneos iphonesimulator; do
  triple=aarch64-apple-ios
  target=arm64-apple-ios17.0
  if [[ "$platform" == iphonesimulator ]]; then
    triple+=-sim
    target+=-simulator
  fi
  export SDKROOT="$(xcrun --sdk "$platform" --show-sdk-path)"
  DYLD_LIBRARY_PATH="$rust_lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" cargo build --offline --locked --release --lib -p haru-ffi --target "$triple"
  for product in Tasks Notes Journal; do
    xcrun swiftc -whole-module-optimization -num-threads 4 -parse-as-library -module-cache-path build/modules -sdk "$SDKROOT" -target "$target" \
      -D ${product:u} -D DEBUG -D HARU_APP_GROUPS -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
      -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
      build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
      apple/Apps/$product/Model.swift apple/Apps/$product/Features/**/*.swift apple/Phone/*.swift target/$triple/release/libharu_ffi.a \
      -lsqlite3 -o "$tmp/$product"
    echo "PASS $product linked for $platform"
  done
done
