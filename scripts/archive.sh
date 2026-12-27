#!/bin/zsh
# Build local archives only. Never upload or change developer portal state.
set -euo pipefail
cd "${0:A:h:h}"
flags=()
mode=()
case "${1:-}" in
  --unsigned) flags=(CODE_SIGNING_ALLOWED=NO); mode=(--unsigned) ;;
  ""|--local-export) ;;
  *) echo "usage: scripts/archive.sh [--unsigned|--local-export]" >&2; exit 2 ;;
esac
python3 scripts/check-release.py
mkdir -p build/archives
dir=$(mktemp -d "$PWD/build/archives/run.XXXXXX")
echo "Local archive directory $dir"
result=0
for platform in macOS iOS; do
  project=Haru
  suffix=""
  if [[ "$platform" == iOS ]]; then project=HaruPhone; suffix=Phone; fi
  for product in Tasks Notes Journal; do
    scheme="Haru$product$suffix"
    archive="$dir/$scheme.xcarchive"
    echo "Archiving $scheme"
    if ! xcodebuild -quiet -project "apple/$project.xcodeproj" -scheme "$scheme" \
      -destination "generic/platform=$platform" -configuration Release \
      -derivedDataPath "$dir/dd-$platform" -archivePath "$archive" \
      COMPILER_INDEX_STORE_ENABLE=NO "${flags[@]}" archive >"$dir/$scheme.log" 2>&1; then
      echo "FAIL archive $scheme"
      grep -i 'error:' "$dir/$scheme.log" | tail -6 || true
      result=1
      continue
    fi
    if ! python3 scripts/check-release.py "${mode[@]}" "$archive/Products/Applications/Haru$product.app"; then
      result=1
      continue
    fi
    if [[ "${1:-}" == --local-export ]]; then
      ./scripts/export-local.sh "$archive" || result=1
    fi
  done
done
if [[ "$result" == 0 && "${1:-}" != --unsigned ]]; then
  mkdir -p build/release
  selected=$(mktemp "$PWD/build/release/selected.XXXXXX")
  print -r -- "$dir" > "$selected"
  mv "$selected" build/release/selected-archives
  echo "PASS six signed archives in $dir"
  if [[ "${1:-}" == --local-export ]]; then
    python3 scripts/check-release.py --collect "$dir"
  fi
fi
exit "$result"
