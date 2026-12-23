#!/bin/sh
# Fetches the 12 test trips from Transitous and the agencies' own GTFS files, for verify_schedules.py.
# Usage: tools/fetch_test_trips.sh DIR [YYYY-MM-DD]   (default date: next Wednesday)
set -eu
DIR=$1; DAY=${2:-$(python3 -c "import datetime as d; t=d.date.today(); print(t+d.timedelta((2-t.weekday())%7 or 7))")}
UA="FreemanNav/1.0.9 (+https://github.com/aidenprograms/freeman-nav)"
mkdir -p "$DIR/trips" "$DIR/gtfs"
q() { curl -sS -A "$UA" -o "$DIR/trips/$1.json" "https://api.transitous.org/api/v5/plan?fromPlace=$2&toPlace=$3&time=${DAY}T$4:00Z&numItineraries=3&realtimeMode=OFF"; sleep 2; }
q boston-subway      42.3555,-71.0605 42.3736,-71.1190 14:00
q commuter-rail      42.3657,-71.0611 42.5244,-70.8964 14:30
q worcester          42.3473,-71.0754 42.2615,-71.7948 15:00
q springfield-ma     42.1065,-72.5933 42.3868,-72.5301 15:00
q cape-cod           41.6532,-70.2846 41.5515,-70.6148 15:00
q cta-train          41.8857,-87.6309 41.9786,-87.9048 15:00
q cta-bus            41.9219,-87.6366 41.8817,-87.6313 15:00
q metra              41.8789,-87.6403 41.7795,-88.1455 22:00
q pace               42.0334,-87.8834 42.0565,-87.9727 15:00
q champaign          40.1159,-88.2411 41.8789,-87.6403 14:00
q carbondale         37.7258,-89.2165 40.1159,-88.2411 12:00
q effingham-chicago  39.1200,-88.5434 41.8789,-87.6403 22:00
g() { curl -sSL -A "Mozilla/5.0" -o "$DIR/gtfs/$1.zip" "$2"; }
g mbta   https://cdn.mbta.com/MBTA_GTFS.zip
g cta    https://www.transitchicago.com/downloads/sch_data/google_transit.zip
g metra  https://schedules.metrarail.com/gtfs/schedule.zip
g pace   "https://pacebus.com/sites/default/files/$(date +%Y-%m)/GTFS.zip"
g pvta   http://www.pvta.com/g_trans/google_transit.zip
g amtrak https://content.amtrak.com/content/gtfs/GTFS.zip
echo "Fetched trips for $DAY into $DIR"
