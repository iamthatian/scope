#!/bin/zsh
# Opt-in only. Use pinned data blobs and isolated test stores.
set -euo pipefail
cd "${0:A:h:h}"
./scripts/bindings.sh
work=$(mktemp -d /tmp/haru-imports.XXXXXX)
trap 'rm -rf "$work"' EXIT
for product in Notes Journal; do
  swiftc -whole-module-optimization -num-threads 3 -D ${product:u} -module-cache-path build/modules \
    -enable-bare-slash-regex -parse-as-library -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
    -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
    build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
    apple/Apps/$product/Model.swift apple/Apps/$product/Features/**/*.swift tests/platform/PublicImports.swift target/release/libharu_ffi.a \
    -framework Metal -framework QuartzCore -lsqlite3 -o "$work/import$product"
done
python3 tests/platform/public_imports.py "$work"
