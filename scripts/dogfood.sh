#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
[[ "$CONFIGURATION" == Debug ]] || exit 2
unset SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION
if [[ "${HARU_STATUS_ONLY:-0}" != 1 ]]; then
  ./scripts/verify-cloud.sh
fi
exec > build/cloud/libraries.log 2>&1
for product in Tasks Notes Journal; do
  "build/cloud/Haru$product.app/Contents/MacOS/Haru$product" --check-library
done
echo 'PASS library checks'
