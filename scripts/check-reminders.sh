#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d /tmp/haru-notifications.XXXXXX)
trap 'rm -rf "$work"' EXIT
unset HARU_TEST_DIR
plutil -create xml1 "$work/Info.plist"
plutil -insert CFBundleIdentifier -string dev.ianpark.haru-reminder-check "$work/Info.plist"
swiftc -parse-as-library -D TASKS -module-cache-path build/modules \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$work/Info.plist" \
  apple/Packages/HaruPlatform/TaskReminders.swift tests/platform/ReminderRequests.swift -o "$work/test"
"$work/test"
