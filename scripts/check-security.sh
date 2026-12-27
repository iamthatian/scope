#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
./scripts/bindings.sh
swiftc -whole-module-optimization -num-threads 3 -D NOTES -I apple/Doodle -enable-bare-slash-regex -D HARU_CIPHER_TEST -module-cache-path build/modules -parse-as-library \
  -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings \
  -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
  apple/Apps/Notes/Model.swift apple/Packages/{HaruCoreBridge,HaruPlatform,HaruCloudKit,HaruSharedUI,HaruEditor}/*.swift tests/replication/Security.swift \
  target/release/libharu_ffi.a build/doodle/macosx/libHaruScene.a -framework Metal -framework QuartzCore -lsqlite3 -o build/testSecurity
root=$(mktemp -d /tmp/haru-devices.XXXXXX)
trap 'rm -rf "$root"' EXIT
HARU_TEST_DIR="$root/A" build/testSecurity
