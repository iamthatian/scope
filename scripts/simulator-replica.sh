#!/bin/zsh
# Run the same encrypted fixtures across two native runtimes. The only shared
# files are synthetic wire packets and the stand-in for iCloud Keychain.
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build
if [[ -n "${BUILT_PRODUCTS_DIR:-}" ]]; then
  exec >build/simulator-replica.log 2>&1
fi
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
unset SDKROOT SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION
root=$(mktemp -d /tmp/haru-devices.XXXXXX)
device=""
cleanup() {
  if [[ -n "$device" ]]; then
    xcrun simctl shutdown "$device" || true
    xcrun simctl delete "$device" || true
  fi
  rm -rf "$root"
}
trap cleanup EXIT
if [[ "${1:-}" != --build-only ]]; then
  # No other simulator is booted, shut down, erased or selected by this test.
  runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json,sys
items=[r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and ".iOS-" in r["identifier"]]
print(max(items,key=lambda r:tuple(map(int,r["version"].split("."))))["identifier"])')
  device=$(xcrun simctl create "Haru replica ${root:t}" com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")
  [[ -n "$device" ]]
  xcrun simctl bootstatus "$device" -b
fi
PLATFORM_NAME=iphonesimulator ./scripts/ios-rust.sh
packages=(apple/Packages/{HaruCoreBridge,HaruPlatform,HaruCloudKit,HaruDocument,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift)
notes=(apple/Apps/Notes/Model.swift apple/Apps/Notes/Features/**/*.swift)
common=(-D HARU_CIPHER_TEST -D NOTES -whole-module-optimization -num-threads 4 -module-cache-path build/modules
  -parse-as-library -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings
  -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift
  "${packages[@]}" "${notes[@]}" tests/replication/Devices.swift)
swiftc "${common[@]}" apple/Packages/HaruEditor/**/*.swift -sdk "$(xcrun --sdk macosx --show-sdk-path)" target/release/libharu_ffi.a -lsqlite3 -o "$root/mac"
swiftc "${common[@]}" -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target arm64-apple-ios17.0-simulator target/aarch64-apple-ios-sim/release/libharu_ffi.a -lsqlite3 -o "$root/phone"
echo "PASS Mac and iOS replica harness linked"
[[ "${1:-}" != --build-only ]] || exit 0
run_peer() {
  if [[ "$1" == A ]]; then
    HARU_TEST_DIR="$root/A" "$root/mac" "$2"
  else
    SIMCTL_CHILD_HARU_TEST_DIR="$root/B" xcrun simctl spawn "$device" "$root/phone" "$2"
  fi
}
source scripts/replica-phases.sh
echo "PASS encrypted Mac and iOS simulator replicas, all three domains"
