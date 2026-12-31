#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
./scripts/bindings.sh
cargo build --locked --offline --release -p haru-cli
dir=$(mktemp -d /tmp/haru-automation.XXXXXX)
trap 'rm -rf "$dir"' EXIT
swiftc -parse-as-library -module-cache-path build/modules \
  -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings \
  -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift apple/Packages/HaruCoreBridge/{Models,CanvasDocument,Writing,SemanticDocument,SemanticTable,TaskDate}.swift \
  apple/Packages/HaruPlatform/AppDiscovery.swift tests/automation/Owner.swift \
  target/release/libharu_ffi.a -lsqlite3 -o "$dir/owner"
python3 tests/automation/contracts.py target/release/haru "$dir/owner"
