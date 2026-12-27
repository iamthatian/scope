#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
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
    xcrun devicectl device process launch --device "$id" "$bundle"
    for attempt in {1..6}; do
      sleep 2
      result="build/iphone/$p-$$.txt"
      if xcrun devicectl device copy from --device "$id" --domain-type appDataContainer --domain-identifier "$bundle" --source Library/Caches/haru-sync-status.txt --destination "$result" 2>/dev/null; then
        cat "$result"
        echo
        break
      fi
    done
  fi
done
echo 'Launched all three apps'
