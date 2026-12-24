#!/bin/bash
# Runs the app's sample-data screens in an iPhone simulator, in light and dark, and saves screenshots.
# Used by .github/workflows/screenshots.yml. Usage: take_screenshots.sh path/to/FreemanNav.app out-dir
# Set SCREENS="story-card stories journal" to take only those screens (empty or "all": every screen).
# Set MODES="light dark bigtext" (the default) to choose which passes run; CI runs one mode per job, side by side.
#
# Each picture is taken when the app writes Documents/demo-ready (Demo.markReady: routes loaded, map camera
# still, tiles drawn), at most 28 seconds after launch, or 3 seconds for screens with no map or route.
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

DATA=""   # the app's data folder, found after the first launch; it stays the same for every launch

wanted() { [ -z "${SCREENS:-}" ] || [ "${SCREENS:-}" = all ] || [[ " $SCREENS " == *" $1 "* ]]; }
mode() { [[ " ${MODES:-light dark bigtext} " == *" $1 "* ]]; }

shoot() {   # appearance scenario [suffix]
  local name="$2-$1${3:-}" file="$OUT/$2-$1${3:-}.png" limit=28
  case "$2" in settings|recorder|take|stories|journal|my-stories|trip-cost-settings) limit=3 ;; esac
  xcrun simctl ui "$UDID" appearance "$1"
  [ -n "$DATA" ] && rm -f "$DATA/Documents/demo-ready"
  local t0=$SECONDS
  xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" -demo "$2" >/dev/null
  [ -z "$DATA" ] && DATA=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data 2>/dev/null || true)
  local how="timed out"
  for _ in $(seq $((limit * 4))); do
    if [ -n "$DATA" ] && [ -f "$DATA/Documents/demo-ready" ]; then how="ready"; break; fi
    sleep 0.25
  done
  # A blank screen (app still starting, slow machine) makes a tiny PNG: wait and take it again.
  for attempt in 1 2 3 4; do
    xcrun simctl io "$UDID" screenshot --type=png "$file" >/dev/null
    [ "$(stat -f %z "$file")" -gt 150000 ] && break
    echo "  $name looks blank, retrying"
    sleep 3
  done
  echo "saved $name after $((SECONDS - t0)) s ($how, $(stat -f %z "$file") bytes)"
  # Raw MapKit steps of the route on screen (Demo.dumpRoute), for turning surprises into tests.
  [ -n "$DATA" ] && cp "$DATA"/Documents/route-*.json "$OUT"/ 2>/dev/null || true
}

ALL="search results preview tolls walk-preview ride transit-preview transit-trip nearby regional driving driving-estimate walking arrival settings recorder take story-card stories journal my-stories trip-cost toll-list trip-cost-settings gas gas-ping cost-none cost-mpg cost-price cost-both cost-split cost-restart"
BIG="search preview tolls transit-preview transit-trip driving story-card stories journal trip-cost toll-list trip-cost-settings arrival gas gas-ping"

for appearance in light dark; do
  mode "$appearance" || continue
  for s in $ALL; do wanted "$s" && shoot "$appearance" "$s"; done
done

# Largest standard text size, for clipping.
if mode bigtext; then
  xcrun simctl ui "$UDID" content_size accessibility-extra-large
  for s in $BIG; do wanted "$s" && shoot light "$s" -bigtext; done
  xcrun simctl ui "$UDID" content_size large
fi
echo "took $SECONDS s in all"
