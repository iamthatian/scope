#!/bin/zsh
# Explicit Xcode scheme for local exports with automatic signing.
set -euo pipefail
cd "${0:A:h:h}"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
unset SDKROOT SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION MACOSX_DEPLOYMENT_TARGET
unset BUILT_PRODUCTS_DIR CONFIGURATION_BUILD_DIR TARGET_BUILD_DIR OBJROOT SYMROOT DSTROOT
unset ARCHS CURRENT_ARCH PLATFORM_NAME EFFECTIVE_PLATFORM_NAME CONFIGURATION XCODE_DEVELOPER_DIR_PATH
mkdir -p build/release
exec >build/release/exports.log 2>&1
date
dir=$(cat build/release/selected-archives)
[[ "${dir:A:h}" == "$PWD/build/archives" && ${dir:t} == run.* && -d "$dir" ]]
result=0
for scheme in HaruTasks HaruNotes HaruJournal HaruTasksPhone HaruNotesPhone HaruJournalPhone; do
  archive="$dir/$scheme.xcarchive"
  app="$archive/Products/Applications/${scheme%Phone}.app"
  echo "Checking $scheme"
  if ! python3 scripts/check-release.py "$app"; then
    echo "FAIL $scheme archive validation"
    result=1
    continue
  fi
  ./scripts/export-local.sh "$archive" --provision || result=1
done
if [[ "$result" == 0 ]]; then
  python3 scripts/check-release.py --collect "$dir"
fi
exit "$result"
