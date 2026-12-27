#!/bin/zsh
# Only an on-disk export is allowed. Never inherit an upload configuration.
set -euo pipefail
cd "${0:A:h:h}"
archive=${1:A}
[[ -d "$archive" && "$archive" == *.xcarchive ]]
folder=$(mktemp -d "${archive:h}/${archive:t:r}.export.XXXXXX")
python3 - "$folder/options.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],"wb") as out:
    plistlib.dump(dict(method="app-store-connect",destination="export",signingStyle="automatic",
        iCloudContainerEnvironment="Production",manageAppVersionAndBuildNumber=False,
        teamID="NY5862KS94",uploadSymbols=False),out)
PY
flags=()
if [[ "${2:-}" == --provision ]]; then flags=(-allowProvisioningUpdates); fi
if ! xcodebuild "${flags[@]}" -exportArchive -archivePath "$archive" -exportPath "$folder/output" \
    -exportOptionsPlist "$folder/options.plist" >"$folder/export.log" 2>&1; then
  echo "FAIL local distribution export ${archive:t}"
  grep -i 'error:' "$folder/export.log" | tail -6 || true
  exit 1
fi
if [[ "$archive" == *Phone.xcarchive ]]; then
  ditto -x -k "$folder"/output/*.ipa "$folder/expanded"
  python3 scripts/check-release.py --distribution "$folder"/expanded/Payload/*.app
else
  pkgutil --check-signature "$folder"/output/*.pkg
  pkgutil --expand-full "$folder"/output/*.pkg "$folder/expanded"
  hosts=("$folder"/expanded/**/Haru*.app(N/))
  [[ ${#hosts} == 1 ]]
  python3 scripts/check-release.py --distribution "$hosts[1]"
fi
# Pin the verified output even when retrying an earlier partial export.
package=("$folder"/output/*.(ipa|pkg)(N))
[[ ${#package} == 1 ]]
(cd "$folder/output" && shasum -a 256 "${package[1]:t}") > "$folder/verified.sha256"
print -r -- "${folder:t}" > "$folder/selected"
mv "$folder/selected" "$archive.exported"
echo "PASS local distribution export ${archive:t}"
