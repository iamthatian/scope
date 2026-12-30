#!/bin/zsh
set -eu
cd "${0:A:h:h}"
device=${1:?Pass a booted simulator UDID with the lab installed}
dir=build/drag-lab/uitests-$device
mkdir -p "$dir"
cp -R tests/ux/TouchDrops.xcodeproj "$dir/"
cp tests/drag-lab/checks/TouchDrops.swift "$dir/TouchDrops.swift"
xcodebuild -project "$dir/TouchDrops.xcodeproj" -scheme TouchDrops -derivedDataPath "$dir/dd" \
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO test "${@:2}"
