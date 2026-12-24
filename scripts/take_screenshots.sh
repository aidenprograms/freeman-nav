#!/bin/bash
# Runs the app's sample-data screens in an iPhone simulator, in light and dark, and saves screenshots.
# Used by .github/workflows/screenshots.yml. Usage: take_screenshots.sh path/to/FreemanNav.app out-dir
# Set SCREENS="story-card stories journal" to take only those screens (light, dark and large text).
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

wanted() { [ -z "${SCREENS:-}" ] || [[ " $SCREENS " == *" $1 "* ]]; }

shoot() {   # appearance scenario [suffix]
  xcrun simctl ui "$UDID" appearance "$1"
  xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" -demo "$2" >/dev/null
  local file="$OUT/$2-$1${3:-}.png"
  sleep 18   # routes, Look Around and map tiles load from Apple
  case "$2" in search|results|settings|recorder|take) ;; *) sleep 10 ;; esac   # screens that fetch routes
  # A blank screen (app still starting, slow machine) makes a tiny PNG: wait and take it again.
  for attempt in 1 2 3 4; do
    xcrun simctl io "$UDID" screenshot --type=png "$file" >/dev/null
    [ "$(stat -f %z "$file")" -gt 150000 ] && break
    echo "  $2-$1${3:-} looks blank, retrying"
    sleep 10
  done
  echo "saved $2-$1${3:-} ($(stat -f %z "$file") bytes)"
  # Raw MapKit steps of the route on screen (Demo.dumpRoute), for turning surprises into tests.
  local data; data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data 2>/dev/null || true)
  [ -n "$data" ] && cp "$data"/Documents/route-*.json "$OUT"/ 2>/dev/null || true
}

for appearance in light dark; do
  for s in search results preview tolls walk-preview ride transit-preview transit-trip nearby regional driving driving-estimate walking arrival settings recorder take story-card stories journal my-stories trip-cost toll-list trip-cost-settings; do
    wanted "$s" && shoot "$appearance" "$s"
  done
done

# Largest standard text size, for clipping.
xcrun simctl ui "$UDID" content_size accessibility-extra-large
for s in search preview tolls transit-preview transit-trip driving story-card stories journal trip-cost toll-list trip-cost-settings arrival; do wanted "$s" && shoot light "$s" -bigtext; done
xcrun simctl ui "$UDID" content_size large
