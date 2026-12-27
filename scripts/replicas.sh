#!/bin/zsh
set -eu
cd "${0:A:h:h}"
./scripts/bindings.sh
for mode in plain encrypted; do
flags=()
if [[ "$mode" == encrypted ]]; then flags=(-D HARU_CIPHER_TEST); fi
swiftc -whole-module-optimization -num-threads 3 -D NOTES -I apple/Doodle -enable-bare-slash-regex "${flags[@]}" -module-cache-path build/modules -parse-as-library -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift apple/Apps/Notes/Model.swift apple/Packages/{HaruCoreBridge,HaruPlatform,HaruCloudKit,HaruSharedUI,HaruEditor}/*.swift tests/replication/Devices.swift target/release/libharu_ffi.a build/doodle/macosx/libHaruScene.a -framework Metal -framework QuartzCore -lsqlite3 -o build/testDevices
root=$(mktemp -d /tmp/haru-devices.XXXXXX)
run_peer() { HARU_TEST_DIR="$root/$1" build/testDevices "$2"; }
source scripts/replica-phases.sh
rm -rf "$root"
echo "PASS $mode two independent local replicas, three domains, CloudKit record conversion, restarts and retries"
done
