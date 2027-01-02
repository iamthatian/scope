#!/bin/zsh
# Build the app modules once, then link the replay independently.
set -euo pipefail
cd "${0:A:h:h}"
work=$1
shift
[[ "$work" == /tmp/haru-interactions.* ]] || exit 2
if [[ ! -d "$work/Packages" ]]; then
  cp -R apple/{Apps,Packages} build/bindings target/release/libharu_ffi.a "$work/"
fi
for product in "$@"; do
  case $product in Tasks|Notes|Journal) ;; *) exit 2;; esac
  dir=$work/$product
  mkdir -p "$dir"
  flags=(-O -D HARU_BENCH -D ${product:u} -module-cache-path build/modules
    -I "$work"/bindings -Xcc -fmodule-map-file="$work"/bindings/haru_ffiFFI.modulemap)
  if [[ ! -f "$dir/libHaruBench.dylib" ]]; then
    echo "Compiling $product"; date
    swiftc "${flags[@]}" -whole-module-optimization -num-threads 5 -enable-testing \
      -import-objc-header "$work/Packages/HaruCoreBridge/Core.h" \
      -emit-library -emit-module -module-name HaruBench -emit-module-path "$dir/HaruBench.swiftmodule" \
      "$work"/bindings/haru_ffi.swift "$work"/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
      "$work"/Apps/$product/**/*.swift "$work"/Apps/Mac/**/*.swift "$work"/libharu_ffi.a \
      -framework Metal -framework QuartzCore -lsqlite3 -o "$dir/libHaruBench.dylib"
  fi
  if [[ ${MODULE_ONLY:-0} != 1 ]]; then
    if [[ -f "$work/Packages/HaruCloudKit/SyncRefresh.swift" ]]; then flags+=(-D HARU_BATCHED_SYNC); fi
    if [[ $product == Tasks ]] && grep -q 'func taskDesktop(' "$work/Apps/Mac/Application.swift"; then
      flags+=(-D HARU_TASK_DESKTOP)
    fi
    if [[ $product == Tasks ]] && grep -q 'func refreshFromSync(' "$work/Apps/Tasks/Model.swift"; then
      flags+=(-D HARU_ASYNC_TASK_SYNC)
    fi
    swiftc "${flags[@]}" -D HARU_EVENT_MODULE -parse-as-library -I "$dir" -L "$dir" -lHaruBench \
      -Xlinker -rpath -Xlinker "$dir" tests/ux/{ScaleBench,SyncReplay}.swift -o "$dir/replay"
  fi
done
