#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
export RUSTC="$(rustup which --toolchain stable rustc)"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)"
cargo rustc --offline --locked --release --target aarch64-apple-ios -p haru-storage --lib --features search-bench --crate-type staticlib
