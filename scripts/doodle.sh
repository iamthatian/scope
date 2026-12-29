#!/bin/zsh
set -eu
cd "${0:A:h:h}"
sdk=${1:-macosx}
case "$sdk" in
  macosx) target="$(uname -m)-apple-macos26" ;;
  iphoneos) target=arm64-apple-ios17 ;;
  iphonesimulator) target=arm64-apple-ios17-simulator ;;
  *) exit 2 ;;
esac
root=$PWD
dd=${HARU_DOODLE_ROOT:-$root/../doodle}
dd=${dd:a}
out=$root/build/doodle/$sdk
mkdir -p "$out"
tmp=$(mktemp -d "$out/tmp.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
flags=(-target "$target" -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" -O2 -std=c17)
if [[ -f "$dd/include/doodle_draw.h" ]]; then
  flags+=(-I"$dd/include" -I. -DHARU_DOODLE)
  python3 - "$dd/shaders/metal/primitive.metal" <<'PY'
import json, pathlib, sys
shader = pathlib.Path(sys.argv[1]).read_text()
pathlib.Path("dd_metal_shaders.h").write_text("static const char *const DD_METAL_PRIMITIVE_MSL = " + json.dumps(shader) + ";")
PY
  clang $flags -c "$dd"/src/{base/{allocator,arena},math/{affine,camera,geometry},draw/{atlas,draw},spatial/rtree}.c
  metal=$dd/src/gpu/metal
  # CAMetalLayer.displaySyncEnabled is macOS-only.
  sed '/layer.displaySyncEnabled/i\
#if TARGET_OS_OSX
/layer.displaySyncEnabled/a\
#endif
' "$metal/metal_surface.m" > metal_surface.m
  clang $flags -I"$metal" -fobjc-arc -c metal_surface.m "$metal"/metal_{device,buffer,texture,sampler,pipeline,command}.m
else
  echo "Doodle unavailable, using native Canvas" >&2
fi
clang $flags -c "$root/apple/Doodle/"{Scene,Index}.c
# Preserve active linker inputs when repeated builds produce the same library.
ZERO_AR_DATE=1 libtool -static -o libHaruScene.a *.o
if ! cmp -s libHaruScene.a "$out/libHaruScene.a"; then
  mv libHaruScene.a "$out/"
fi
