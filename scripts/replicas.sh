#!/bin/zsh
set -eu
cd "${0:A:h:h}"
./scripts/bindings.sh
for mode in plain encrypted; do
flags=()
if [[ "$mode" == encrypted ]]; then flags=(-D HARU_CIPHER_TEST); fi
swiftc "${flags[@]}" -module-cache-path build/modules -parse-as-library -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruPlatform,HaruCloudKit}/*.swift tests/replication/Devices.swift target/release/libharu_ffi.a -lsqlite3 -o build/testDevices
root=$(mktemp -d /tmp/haru-devices.XXXXXX)
run_device() { HARU_TEST_DIR="$root/$1" build/testDevices "$2"; }
run_device A seed
run_device A send
run_device B receive
run_device A retry
for side in A B; do
  run_device "$side" offline
  run_device "$side" send
  run_device "$side" retry
done
for side in A B; do
  run_device "$side" receive
  run_device "$side" verify
done
echo "PASS $mode two independent local replicas, three domains, CloudKit record conversion, restarts and retries"
done
