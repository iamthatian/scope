#!/bin/zsh
# Explicit LiveTest build only. Never launch an ordinary app as a fixture.
set -eu
cd "${0:A:h:h}"
[[ "$CONFIGURATION" == LiveTest && "${BUILT_PRODUCTS_DIR:t}" == LiveTest ]] || exit 2
mkdir -p build
exec >build/live-cloud.log 2>&1
unset SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION
export HARU_LIVE_ID=$(uuidgen)
# Public read-only GitHub fixture in the isolated development run only.
export HARU_VERIFY_WATCHES="${HARU_VERIFY_WATCHES:-1}"
echo "Run $HARU_LIVE_ID"
run_phase() {
  local app="$BUILT_PRODUCTS_DIR/Haru$1.app"
  echo "$1 $2"
  "$app/Contents/MacOS/Haru$1" "$2"
}
for p in Tasks Notes Journal; do run_phase "$p" migrate; done
for p in Notes Journal; do run_phase "$p" cross; done
echo "PASS migration and cross-app access"
result=0
for p in Tasks Notes Journal; do
  if run_phase "$p" upload && run_phase "$p" receive && run_phase "$p" verify; then
    echo "PASS $p iCloud round trip"
  else
    result=1
  fi
  run_phase "$p" cleanup || result=1
done
if [[ $result == 0 ]]; then
  for p in Tasks Notes Journal; do run_phase "$p" purgeFixtures; done
  echo "PASS live suite"
fi
exit $result
