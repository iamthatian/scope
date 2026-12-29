#!/bin/zsh
# Run from the shared Xcode verification scheme after all three apps are signed.
set -euo pipefail
cd "${0:A:h:h}"
: "${BUILT_PRODUCTS_DIR:?Run the Verify Haru scheme in Xcode}"
unset SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION
mkdir -p build/cloud
exec >build/cloud/verification.log 2>&1
for product in Tasks Notes Journal; do
  app="Haru$product.app"
  sourceApp="$BUILT_PRODUCTS_DIR/$app"
  /usr/bin/codesign --verify --deep --strict --verbose=2 "$sourceApp"
  /usr/bin/python3 - "$sourceApp" "$product" <<'PY'
import pathlib, plistlib, subprocess, sys
app, product = sys.argv[1:]
bundle = 'dev.ianpark.haru-' + product.lower()
data = subprocess.check_output(['codesign', '-d', '--entitlements', ':-', app])
signed = plistlib.loads(data)
profile = plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', app + '/Contents/embedded.provisionprofile']))
groups = {'group.haru.tasks', 'group.haru.integration'}
groups.add('group.haru.capture.' + product.lower())
if product == 'Tasks':
    groups.add('group.haru.widget.tasks')
if product == 'Notes':
    groups.add('group.haru.notes')
assert signed['com.apple.security.app-sandbox']
assert set(signed['com.apple.security.application-groups']) == groups
assert groups.issubset(profile['Entitlements']['com.apple.security.application-groups'])
for values in [signed, profile['Entitlements']]:
    assert values['com.apple.application-identifier'] == 'NY5862KS94.' + bundle
    assert values['com.apple.developer.icloud-container-identifiers'] == ['iCloud.' + bundle]
    assert 'CloudKit' in values['com.apple.developer.icloud-services'] or '*' in values['com.apple.developer.icloud-services']
    assert values['com.apple.developer.aps-environment'] == 'development'
print('Verified', bundle, 'and its CloudKit development profile')
PY
  dest="build/cloud/$app"
  ditto "$sourceApp" "$dest"
  codesign --verify --deep --strict "$dest"
done
echo 'PASS all three development builds'
# Run the production Vision path from the signed development workflow.
# These fixtures never open a personal library or contact CloudKit.
swiftc -parse-as-library apple/Packages/HaruPlatform/TextRecognition.swift tests/platform/Recognition.swift -o build/cloud/check-recognition
result=0
echo "Running Vision"
if build/cloud/check-recognition; then echo "PASS Vision process"; else echo "Vision failed $?"; result=1; fi
for product in Tasks Notes Journal; do
  if "build/cloud/Haru$product.app/Contents/MacOS/Haru$product" --verify-keychain; then echo "PASS $product Keychain"; else echo "Keychain failed $?"; result=1; fi
done
exit "$result"
