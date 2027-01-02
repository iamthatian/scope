#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
./scripts/bindings.sh
export HARU_TEST_DIR=$(mktemp -d /tmp/haru-bench.XXXXXX)
trap 'rm -rf "$HARU_TEST_DIR"' EXIT
for product in Notes Tasks Journal; do
  echo "$product • ${HARU_BENCH_COUNT:-250} local documents"
  swiftc -enable-bare-slash-regex -D HARU_BENCH -O -whole-module-optimization -num-threads 4 -D ${product:u} -module-cache-path build/modules -parse-as-library \
    -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings \
    -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift \
    apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
    apple/Apps/$product/**/*.swift apple/Apps/Mac/**/*.swift tests/ux/Bench.swift target/release/libharu_ffi.a \
    -framework Metal -framework QuartzCore -lsqlite3 -o "$HARU_TEST_DIR/bench"
  "$HARU_TEST_DIR/bench" seed
  python3 - "$HARU_TEST_DIR/bench" <<'PY'
import subprocess, sys, time
samples, layouts = [], []
for _ in range(10):
    t = time.perf_counter()
    with subprocess.Popen([sys.argv[1], 'start', '--layout'], stdout=subprocess.PIPE) as p:
        assert p.stdout.readline().strip() == b'ready'
        samples.append(1000 * (time.perf_counter() - t))
        assert p.stdout.readline().strip() == b'layout'
        layouts.append(1000 * (time.perf_counter() - t))
    assert p.returncode == 0
print(f'Process to first local list (no window) median {(sorted(samples)[4]+sorted(samples)[5])/2:.2f} ms max {max(samples):.2f} ms')
print(f'Process to first offscreen SwiftUI layout median {(sorted(layouts)[4]+sorted(layouts)[5])/2:.2f} ms max {max(layouts):.2f} ms')
PY
  "$HARU_TEST_DIR/bench" run
done
