#!/bin/zsh
set -eu
cd "${0:A:h:h}"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
case "${PLATFORM_NAME:-iphoneos}" in
  iphoneos) triple=aarch64-apple-ios ;;
  iphonesimulator) triple=aarch64-apple-ios-sim ;;
  *) exit 2 ;;
esac
unset MACOSX_DEPLOYMENT_TARGET
export RUSTC="$(rustup which --toolchain stable rustc)"
# rust-objcopy uses the LLVM dylib from the selected compiler, even when
# the cargo on PATH came from Homebrew. Keep this scoped to the Rust build.
rust_lib="$("$RUSTC" --print sysroot)/lib"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export SDKROOT="$(xcrun --sdk "${PLATFORM_NAME:-iphoneos}" --show-sdk-path)"
DYLD_LIBRARY_PATH="$rust_lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" cargo build --offline --locked --release --lib -p haru-ffi --target "$triple"
(unset IPHONEOS_DEPLOYMENT_TARGET SDKROOT RUSTC; ./scripts/bindings.sh)

./scripts/doodle.sh "${PLATFORM_NAME:-iphoneos}"
