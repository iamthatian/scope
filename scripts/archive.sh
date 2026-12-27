#!/bin/zsh
# Build local archives only. Never upload or change developer portal state.
set -euo pipefail
cd "${0:A:h:h}"
flags=()
mode=()
case "${1:-}" in
  --unsigned) flags=(CODE_SIGNING_ALLOWED=NO); mode=(--unsigned) ;;
  "") ;;
  *) echo "usage: scripts/archive.sh [--unsigned]" >&2; exit 2 ;;
esac
python3 scripts/check-release.py
mkdir -p build/archives
dir=$(mktemp -d "$PWD/build/archives/run.XXXXXX")
echo "Local archive directory $dir"
for platform in macOS iOS; do
  project=Haru
  suffix=""
  if [[ "$platform" == iOS ]]; then project=HaruPhone; suffix=Phone; fi
  for product in Tasks Notes Journal; do
    scheme="Haru$product$suffix"
    archive="$dir/$scheme.xcarchive"
    xcodebuild -quiet -project "apple/$project.xcodeproj" -scheme "$scheme" \
      -destination "generic/platform=$platform" -configuration Release \
      -derivedDataPath "$dir/dd-$platform" -archivePath "$archive" \
      COMPILER_INDEX_STORE_ENABLE=NO "${flags[@]}" archive
    python3 scripts/check-release.py "${mode[@]}" "$archive/Products/Applications/Haru$product.app"
  done
done
