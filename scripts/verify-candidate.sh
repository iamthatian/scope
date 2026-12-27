#!/bin/zsh
# Xcode scheme Verify Candidate, My Mac. All distribution products stay on disk.
set -euo pipefail
cd "${0:A:h:h}"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
mkdir -p build/release
exec >build/release/candidate.log 2>&1
date
revision=$(git rev-parse HEAD)
echo "Revision $revision"
pinned() {
  [[ "$revision" == "$(git rev-parse HEAD)" && -z "$(git status --porcelain --untracked-files=normal)" ]]
}
pinned || { echo "FAIL dirty candidate"; exit 1; }
result=0
run_gate() {
  local label=$1
  shift
  pinned || { echo "FAIL source changed"; exit 1; }
  if "$@"; then
    echo "PASS $label"
    last_result=0
  else
    echo "FAIL $label"
    result=1
    last_result=1
  fi
  date
}
run_gate paired ./scripts/paired-cloud.sh
unset SDKROOT SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION MACOSX_DEPLOYMENT_TARGET
unset BUILT_PRODUCTS_DIR CONFIGURATION_BUILD_DIR TARGET_BUILD_DIR OBJROOT SYMROOT DSTROOT
unset ARCHS CURRENT_ARCH PLATFORM_NAME EFFECTIVE_PLATFORM_NAME CONFIGURATION XCODE_DEVELOPER_DIR_PATH
if [[ -d build/public-samples/samples ]]; then
  export HARU_MEDIA_TESTS=1
  echo "Using pinned public migration samples"
fi
run_gate simulator ./scripts/simulator-acceptance.sh
# Record the candidate and select only after all six archives validate.
run_gate archives ./scripts/archive.sh
if [[ -s build/release/selected-archives && "$last_result" == 0 ]]; then
  run_gate distribution ./scripts/distribution-export.sh
fi
pinned || { echo "FAIL source changed"; exit 1; }
if (( result == 0 )); then echo "PASS $revision"; else echo "FAIL $revision"; fi
exit "$result"
