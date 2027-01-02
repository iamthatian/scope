#!/bin/zsh
set -eu
cd "${0:A:h:h}"
output=$1
mkdir -p "${output:h}"
flags=()
if [[ -n "${ARCHS:-}" ]]; then
  for arch in ${=ARCHS}; do flags+=(-target "$arch-apple-macosx${MACOSX_DEPLOYMENT_TARGET}"); done
fi
# Build one slice at a time for universal archives.
build_slice() {
  xcrun swiftc -parse-as-library -O -D HARU_RENDER_HELPER -module-cache-path "${MODULE_CACHE_DIR:-build/modules}" \
    apple/Packages/HaruRendering/Inline/InlineRenderer.swift "$@"
}
if (( ${#flags} > 2 )); then
  slices=()
  for arch in ${=ARCHS}; do
    slice="$DERIVED_FILE_DIR/HaruPreview-$arch"
    build_slice -target "$arch-apple-macosx${MACOSX_DEPLOYMENT_TARGET}" -o "$slice"
    slices+=("$slice")
  done
  xcrun lipo -create "${slices[@]}" -output "$output"
else
  build_slice "${flags[@]}" -o "$output"
fi
sign=()
if [[ -n "${CODE_SIGN_ENTITLEMENTS:-}" ]]; then
  sign+=(--entitlements apple/Config/Preview.entitlements)
fi
if [[ "${ENABLE_HARDENED_RUNTIME:-}" == YES ]]; then sign+=(--options runtime); fi
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "${sign[@]}" "$output"
