#!/bin/zsh
# Build embedded extension bundles without touching a provisioning profile.
set -euo pipefail
cd "${0:A:h:h}"
dd=$(mktemp -d /tmp/haru-share.XXXXXX)
trap 'rm -rf "$dd"' EXIT
for project in Haru HaruPhone; do
  sdk=macosx
  plugins=Contents/PlugIns
  output=Debug
  info=Contents/Info.plist
  if [[ $project == HaruPhone ]]; then
    sdk=iphonesimulator
    plugins=PlugIns
    output=Debug-iphonesimulator
    info=Info.plist
  fi
  for domain in Tasks Notes Journal; do
    name=Haru${domain}CaptureShare
    xcodebuild -quiet -project "apple/$project.xcodeproj" -scheme "$name" -derivedDataPath "$dd/$project" \
      -configuration Debug -sdk "$sdk" CODE_SIGNING_ALLOWED=NO ARCHS=arm64 COMPILER_INDEX_STORE_ENABLE=NO build
    bundle="$dd/$project/Build/Products/$output/Haru$domain.app/$plugins/$name.appex"
    [[ $(plutil -extract HaruDomain raw "$bundle/$info") == "$domain" ]]
    [[ $(plutil -extract CFBundleIdentifier raw "$bundle/$info") == "dev.ianpark.haru-${domain:l}.capture" ]]
    python3 scripts/check-release.py --unsigned "$dd/$project/Build/Products/$output/Haru$domain.app"
    echo "PASS $sdk $domain share and widget extensions"
  done
done
