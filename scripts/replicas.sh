#!/bin/zsh
set -eu
cd "${0:A:h:h}"
if [[ "${HARU_SKIP_BINDINGS:-0}" != 1 ]]; then ./scripts/bindings.sh; fi
archive=${HARU_FFI_ARCHIVE:-target/release/libharu_ffi.a}
if [[ ! -f "$archive" ]]; then
  echo "Missing FFI archive $archive. Set HARU_FFI_ARCHIVE to a compatible archive." >&2
  exit 1
fi
for mode in plain encrypted; do
flags=(-D NOTES)
if [[ "$mode" == encrypted ]]; then flags+=(-D HARU_CIPHER_TEST); fi
sources=$(mktemp -d /tmp/haru-replicas-src.XXXXXX)
mkdir -p "$sources/Packages"
cp -R apple/Packages/{HaruCoreBridge,HaruPlatform,HaruCloudKit,HaruDocument,HaruEditor,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace} "$sources/Packages/"
mkdir -p "$sources/Apps/Notes" "$sources/tests"
cp -R apple/Apps/Notes/Model.swift apple/Apps/Notes/Features "$sources/Apps/Notes/"
cp tests/replication/Devices.swift "$sources/tests/"
swiftc "${flags[@]}" -module-cache-path build/modules -parse-as-library \
  -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings \
  -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift "$sources"/Packages/**/*.swift "$sources"/Apps/Notes/**/*.swift "$sources"/tests/*.swift "$archive" -lsqlite3 -o build/testDevices
root=$(mktemp -d /tmp/haru-devices.XXXXXX)
run_peer() { HARU_TEST_DIR="$root/$1" build/testDevices "$2"; }
source scripts/replica-phases.sh
rm -rf "$root"
rm -rf "$sources"
echo "PASS $mode two independent local replicas, three domains, CloudKit record conversion, restarts and retries"
done
