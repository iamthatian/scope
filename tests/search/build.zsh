#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
export RUSTC="$(rustup which --toolchain stable rustc)"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)"
cargo build --offline --locked --release --target aarch64-apple-ios -p haru-ffi --lib --features search-bench
tests/search/flows.zsh iphoneos
cp target/aarch64-apple-ios/release/libharu_ffi.a build/search/iphoneos/libharu_ffi.a
