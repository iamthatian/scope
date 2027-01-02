#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build/modules
# The title field now uses task drafts and the picker uses shared domain colors.
swiftc -parse-as-library -module-cache-path build/modules -D TASKS -D HARU_BENCH \
  -whole-module-optimization -num-threads 4 -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
  -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruPlatform,HaruCloudKit,HaruUI,HaruDocument,HaruSharedUI,HaruEditor}/*.swift \
  apple/Apps/Tasks/*.swift tests/ux/PanelSmoke.swift tests/ux/WorkspaceSmoke.swift tests/ux/DisplayAudit.swift \
  target/release/libharu_ffi.a -framework Metal -framework QuartzCore -lsqlite3 \
  -o build/workspace-smoke
export HARU_TEST_DIR=$(mktemp -d /tmp/haru-display.XXXXXX)
trap 'rm -rf "$HARU_TEST_DIR"' EXIT
build/workspace-smoke

# Supply the UDID of a booted iPad to include the adaptive workspace check.
if (( $# == 0 )); then exit 0; fi
device=$1
app=build/WorkspaceSmoke.app
bundle=local.haru.workspaceSmoke
mkdir -p "$app"
cp tests/ux/PhoneWorkspaceSmoke.plist "$app/Info.plist"
export SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun swiftc -parse-as-library -module-cache-path build/modules -sdk "$SDKROOT" \
  -D TASKS apple/Packages/HaruSharedUI/{PhoneTaskCells,PhoneMatrixLayout,TaskTitleField,TaskViewport,TaskCalendarGrid,ScheduleTracking,PopoverField,NativePanel,NativePopoverAnchor,SuggestionSurface}.swift \
  -target arm64-apple-ios17.0-simulator apple/Phone/PhoneNavigation.swift apple/Phone/PhoneWorkspace.swift \
  tests/ux/PanelSmoke.swift tests/ux/PhoneWorkspaceSmoke.swift -o "$app/WorkspaceSmoke"
xcrun simctl install "$device" "$app"
result="$(xcrun simctl get_app_container "$device" "$bundle" data)/Documents/result"
xcrun simctl terminate "$device" "$bundle" 2>/dev/null || true
: > "$result"
xcrun simctl launch "$device" "$bundle" "${@:2}"
for attempt in {1..30}; do
  if [[ -s "$result" ]]; then
    echo "Simulator workspace $(cat "$result")"
    [[ "$(cat "$result")" == PASS ]]
    exit
  fi
  sleep 1
done
echo "Timed out waiting for workspace smoke test" >&2
exit 1
