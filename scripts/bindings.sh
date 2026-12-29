#!/bin/zsh
set -eu
cd "${0:A:h:h}"
export PATH="$PATH:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin"
# Xcode can supply the SDK version when building an aggregate target. Read
# the app minimum for every producer of the shared host archive.
MACOSX_DEPLOYMENT_TARGET=$(awk '$1 == "MACOSX_DEPLOYMENT_TARGET" {print $3; exit}' apple/Config/Haru.xcconfig)
: "${MACOSX_DEPLOYMENT_TARGET:?Missing Haru macOS deployment target}"
export MACOSX_DEPLOYMENT_TARGET
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
cargo build -p haru-ffi --locked --offline --release --lib
cargo build -p haru-ffi --locked --offline --features bindgen --bin haru-bindgen
mkdir -p build/bindings
export CARGO_NET_OFFLINE=true
tmp=$(mktemp -d build/bindings.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
target/debug/haru-bindgen generate --library target/release/libharu_ffi.dylib --language swift --out-dir "$tmp" --no-format

# Rebuilding the same bindings must not invalidate an active Swift compilation.
for generated in "$tmp"/*; do
  dest="build/bindings/${generated:t}"
  if ! cmp -s "$generated" "$dest"; then mv "$generated" "$dest"; fi
done

./scripts/doodle.sh macosx
