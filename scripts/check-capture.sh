#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export HARU_TEST_DIR=$(mktemp -d /tmp/haru-capture.XXXXXX)
trap 'rm -rf "$HARU_TEST_DIR"' EXIT
cargo test --offline --locked -p haru-core --test quick_capture
./scripts/bindings.sh
swiftc -whole-module-optimization -num-threads 2 -module-cache-path build/modules -parse-as-library -D NOTES \
  -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings \
  -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
  apple/Packages/{HaruCoreBridge,HaruPlatform,HaruDocument,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
  apple/Apps/Notes/Model.swift apple/Apps/Notes/Features/**/*.swift tests/platform/CaptureBridge.swift target/release/libharu_ffi.a \
  -framework Metal -framework QuartzCore -lsqlite3 -o "$HARU_TEST_DIR/check"
"$HARU_TEST_DIR/check"
if grep -a -q 'Private Journal text' "$HARU_TEST_DIR"/{Tasks,Notes,Integration}/*; then
  echo "Journal content escaped its store" >&2
  exit 1
fi
