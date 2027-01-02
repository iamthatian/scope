#!/bin/zsh
# Synthetic, isolated workloads for an Apple Silicon iOS simulator.
set -euo pipefail
cd "${0:A:h:h}"
./scripts/bindings.sh
export RUSTC="$(rustup which --toolchain stable rustc)"
export SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
triple=aarch64-apple-ios-sim
DYLD_LIBRARY_PATH="$("$RUSTC" --print sysroot)/lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" \
  cargo build --offline --locked --release --lib -p haru-ffi --target "$triple"
dir=$(mktemp -d /tmp/haru-bench.XXXXXX)
trap 'rm -rf "$dir"' EXIT
export SIMCTL_CHILD_HARU_TEST_DIR="$dir"
for product in Notes Tasks Journal; do
  xcrun swiftc -D HARU_BENCH -O -whole-module-optimization -num-threads 4 -parse-as-library \
    -module-cache-path build/modules -sdk "$SDKROOT" -target arm64-apple-ios17.0-simulator \
    -D ${product:u} -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
    -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
    build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
    apple/Apps/$product/Model.swift apple/Apps/$product/Features/**/*.swift tests/ux/Bench.swift target/$triple/release/libharu_ffi.a \
    -lsqlite3 -o "$dir/bench-$product"
  echo "Built $product simulator benchmark"
  if [[ "${1:-}" != --build-only ]]; then
    for phase in seed start run; do
      echo "$product simulator: $phase"
      xcrun simctl spawn "${1:-booted}" "$dir/bench-$product" "$phase"
    done
  fi
done
