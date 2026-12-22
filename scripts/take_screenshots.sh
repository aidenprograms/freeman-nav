#!/bin/bash
# Runs the app's sample-data screens in an iPhone simulator, in light and dark, and saves screenshots.
# Used by .github/workflows/screenshots.yml. Usage: take_screenshots.sh path/to/FreemanNav.app out-dir
set -euo pipefail
APP="$1"; OUT="$2"; BUNDLE=com.aidenmcbroom.freemannav
mkdir -p "$OUT"

# Newest iPhone Pro on the newest iOS.
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys, re
d = json.load(sys.stdin)["devices"]
best = None
for runtime, devs in d.items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m: continue
    for dev in devs:
        if re.fullmatch(r"iPhone \d+ Pro", dev["name"]):
            key = (int(m[1]), int(m[2]), dev["name"])
            if best is None or key > best[0]: best = (key, dev["udid"])
print(best[1])')
echo "Simulator: $(xcrun simctl list devices | grep "$UDID")"
xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"
xcrun simctl privacy "$UDID" grant location-always "$BUNDLE" || xcrun simctl privacy "$UDID" grant location "$BUNDLE"
xcrun simctl location "$UDID" set 42.35510,-71.06540
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3

shoot() {   # appearance scenario [suffix]
  xcrun simctl ui "$UDID" appearance "$1"
  xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" -demo "$2" >/dev/null
  sleep 14   # routes, Look Around and map tiles load from Apple
  xcrun simctl io "$UDID" screenshot --type=png "$OUT/$2-$1${3:-}.png" >/dev/null
  echo "saved $2-$1${3:-}"
}

for appearance in light dark; do
  for s in search results preview driving driving-estimate arrival settings recorder take; do
    shoot "$appearance" "$s"
  done
done

# Largest standard text size, for clipping.
xcrun simctl ui "$UDID" content_size accessibility-extra-large
for s in search preview driving; do shoot light "$s" -bigtext; done
xcrun simctl ui "$UDID" content_size large
