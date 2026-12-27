#!/bin/zsh
# Xcode's local Release workflow. No upload destination or provisioning changes.
set -euo pipefail
cd "${0:A:h:h}"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
mkdir -p build/release
exec >build/release/signing.log 2>&1
unset SDKROOT SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION MACOSX_DEPLOYMENT_TARGET
unset BUILT_PRODUCTS_DIR CONFIGURATION_BUILD_DIR TARGET_BUILD_DIR OBJROOT SYMROOT DSTROOT
unset ARCHS CURRENT_ARCH PLATFORM_NAME EFFECTIVE_PLATFORM_NAME CONFIGURATION XCODE_DEVELOPER_DIR_PATH
date
./scripts/archive.sh
