#!/usr/bin/env bash
# Takes the App Store screenshots on a 6.9" iPhone and a 13" iPad
# simulator, into build/store_screenshots/<device>/. The app runs
# tool/screenshots/store_main.dart, which steps through the screens and
# prints "SHOT:<name>" when one is ready.
#
#   tool/store_screenshots.sh            # both devices
#   tool/store_screenshots.sh iphone     # just one
set -euo pipefail
cd "$(dirname "$0")/.."

device_name() {
  case "$1" in
    iphone) echo "iPhone 18 Pro Max" ;;
    ipad) echo "iPad Pro 13-inch (M5)" ;;
    *) echo "Unknown device: $1 (use iphone or ipad)" >&2; exit 1 ;;
  esac
}

shoot() { # shoot <key>
  local name out="build/store_screenshots/$1"
  name=$(device_name "$1")
  local id
  id=$(xcrun simctl list devices available | grep -F "$name (" | head -1 |
    sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
  mkdir -p "$out"
  xcrun simctl boot "$id" 2>/dev/null || true
  xcrun simctl bootstatus "$id" -b >/dev/null
  # Apple's usual clean status bar.
  xcrun simctl status_bar "$id" override --time 9:41 --dataNetwork wifi \
    --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 \
    --batteryState charged --batteryLevel 100
  flutter run -d "$id" -t tool/screenshots/store_main.dart </dev/null 2>&1 |
    while IFS= read -r line; do
      if [[ "$line" =~ SHOT:([A-Za-z0-9-]+) ]]; then
        xcrun simctl io "$id" screenshot "$out/${BASH_REMATCH[1]}.png" >/dev/null
        echo "saved $out/${BASH_REMATCH[1]}.png"
      elif [[ "$line" == *SHOT_MISSING* || "$line" == *Error* || "$line" == *EXCEPTION* ]]; then
        echo "$line"
      elif [[ "$line" == *SHOTS_DONE* ]]; then
        pkill -f "store_main.dart" || true
        break
      fi
    done
}

for key in ${@:-iphone ipad}; do shoot "$key"; done
