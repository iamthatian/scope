#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
unset SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION
mkdir -p build/iphone
exec >build/iphone/install.log 2>&1
id="${TARGET_DEVICE_IDENTIFIER:-}"
echo "Destination: $PLATFORM_NAME ${TARGET_DEVICE_MODEL:-generic} $CONFIGURATION"
[[ "$ACTION" == build && "$CONFIGURATION" == Debug && -n "$id" && "$id" != *placeholder* ]] || exit 0
case "$PLATFORM_NAME" in
  iphonesimulator) xcrun simctl bootstatus "$id" -b ;;
  iphoneos) [[ "${TARGET_DEVICE_MODEL:-}" == iPhone* ]] || exit 1 ;;
  *) exit 1 ;;
esac
failed=0
for p in Tasks Notes Journal; do
  app="$BUILT_PRODUCTS_DIR/Haru$p.app"
  [[ -x "$app/Haru$p" ]] || exit 1
  codesign --verify "$app"
done
for p in Tasks Notes Journal; do
  app="$BUILT_PRODUCTS_DIR/Haru$p.app"
  bundle="dev.ianpark.haru-${p:l}"
  echo "Installing $p"
  if [[ "$PLATFORM_NAME" == iphonesimulator ]]; then
    xcrun simctl install "$id" "$app"
    xcrun simctl launch "$id" "$bundle"
  else
    xcrun devicectl device install app --device "$id" "$app" --timeout 90
    probe=$(uuidgen)
    DEVICECTL_CHILD_HARU_INSTALL_PROBE="$probe" \
      xcrun devicectl device process launch --device "$id" --timeout 25 --terminate-existing "$bundle"
    checked=0
    for attempt in {1..12}; do
      sleep 2
      result="build/iphone/$p-$$-$attempt.txt"
      if xcrun devicectl device copy from --device "$id" --timeout 10 --domain-type appDataContainer --domain-identifier "$bundle" --source Library/Caches/haru-install-status.txt --destination "$result" 2>/dev/null; then
        grep -Fq " probe=$probe" "$result" || continue
        cat "$result"
        echo
        if grep -Eq "^integrity=ok .* encrypted=1 ready=1 probe=$probe$" "$result"; then
          checked=1
        fi
        break
      fi
    done
    if (( ! checked )); then
      echo "Could not verify encrypted storage for $p"
      failed=1
    fi
  fi
done
echo 'Launched all three apps'
(( failed == 0 )) || exit 1
if [[ "$PLATFORM_NAME" == iphoneos ]]; then echo "PASS three encrypted iPhone libraries"; fi
