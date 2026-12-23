"""Checks every transit leg of Transitous plans against the agency's own GTFS file.

For each leg: the agency trip_id exists, its service runs on that date (calendar.txt and
calendar_dates.txt, so holidays count), and the boarding and alighting times match the agency's
stop_times.txt. Transitous keeps whole minutes, so 09:05:13 in the agency file matches 09:05.

Usage:  tools/fetch_test_trips.sh DIR      (plans into DIR/trips, agency GTFS into DIR/gtfs)
        python3 tools/verify_schedules.py DIR/trips DIR/gtfs
"""
import csv, io, json, sys, zipfile, glob, os, datetime
from zoneinfo import ZoneInfo

TRIPS_DIR, GTFS_DIR = sys.argv[1], sys.argv[2]
FEEDS = {"us-ma-MBTA": "mbta", "us-il-CTA": "cta", "us-il-Metra": "metra", "us-il-Pace": "pace",
         "us-ma-PVTA": "pvta", "us-Amtrak": "amtrak"}

def parse_trip(tid):
    date, time, rest = tid.split("_", 2)
    feed, native = rest.split("_", 1)
    return date, feed, native

legs = []
for p in sorted(glob.glob(os.path.join(TRIPS_DIR, "*.json"))):
    name = os.path.basename(p)[:-5]
    for i, it in enumerate(json.load(open(p)).get("itineraries", [])):
        for l in it["legs"]:
            if l.get("tripId"):
                legs.append((name, i, l))

need = {}
for name, i, l in legs:
    date, feed, native = parse_trip(l["tripId"])
    need.setdefault(feed, set()).add(native)

gtfs = {}
for feed, ids in need.items():
    if feed not in FEEDS:
        continue
    z = zipfile.ZipFile(os.path.join(GTFS_DIR, FEEDS[feed] + ".zip"))
    def rd(f, z=z):
        for r in csv.DictReader(io.TextIOWrapper(z.open(f), "utf-8-sig"), skipinitialspace=True):
            yield {k.strip(): (v or "").strip() for k, v in r.items() if k}
    tz = next(rd("agency.txt"))["agency_timezone"]
    trips = {r["trip_id"]: r for r in rd("trips.txt") if r["trip_id"] in ids}
    st = {}
    for r in rd("stop_times.txt"):
        if r["trip_id"] in ids:
            st.setdefault(r["trip_id"], []).append(r)
    cal = {r["service_id"]: r for r in rd("calendar.txt")} if "calendar.txt" in z.namelist() else {}
    dates = {}
    if "calendar_dates.txt" in z.namelist():
        for r in rd("calendar_dates.txt"):
            dates[(r["service_id"], r["date"])] = r["exception_type"]
    stops = {r["stop_id"]: r for r in rd("stops.txt")}
    gtfs[feed] = (tz, trips, st, cal, dates, stops)

def runs(feed, service, date):
    tz, trips, st, cal, dates, stops = gtfs[feed]
    ex = dates.get((service, date))
    if ex == "1": return True
    if ex == "2": return False
    c = cal.get(service)
    if not c or not (c["start_date"] <= date <= c["end_date"]): return False
    wd = datetime.date(int(date[:4]), int(date[4:6]), int(date[6:])).weekday()
    return c[["monday","tuesday","wednesday","thursday","friday","saturday","sunday"][wd]] == "1"

def gtfs_time(date, hms, tz):
    h, m, s = map(int, hms.split(":"))
    d = datetime.datetime(int(date[:4]), int(date[4:6]), int(date[6:]), 12, tzinfo=ZoneInfo(tz))
    return (d - datetime.timedelta(hours=12)).timestamp() + h * 3600 + m * 60 + s  # "noon minus 12h" rule

def iso(t): return datetime.datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp()

ok = bad = skipped = 0
for name, i, l in legs:
    date, feed, native = parse_trip(l["tripId"])
    label = f"{name}#{i} {l['mode']} {l.get('routeShortName') or l.get('tripShortName') or ''} ({l.get('agencyName')})"
    if feed not in gtfs:
        print(f"  --    {label}: no official GTFS checked (feed {feed})"); skipped += 1; continue
    tz, trips, st, cal, dates, stops = gtfs[feed]
    problems = []
    t = trips.get(native)
    if not t: problems.append("trip_id not in agency GTFS")
    else:
        if not runs(feed, t["service_id"], date): problems.append(f"service {t['service_id']} not running on {date}")
        rows = st.get(native, [])
        def find(stop):
            s = stop.split("_", 1)[1] if "_" in stop else stop
            return [r for r in rows if r["stop_id"] == s]
        fr, to = find(l["from"]["stopId"]), find(l["to"]["stopId"])
        dep = iso(l["scheduledStartTime"]); arr = iso(l["scheduledEndTime"])
        if not fr: problems.append(f"boarding stop {l['from']['stopId']} not on trip")
        # Transitous keeps whole minutes: 09:05:13 in the agency file is planned as 09:05.
        elif not any(0 <= gtfs_time(date, r["departure_time"], tz) - dep < 60 for r in fr): problems.append(f"departure differs: GTFS {fr[0]['departure_time']} vs {l['scheduledStartTime']}")
        if not to: problems.append(f"alighting stop {l['to']['stopId']} not on trip")
        elif not any(0 <= gtfs_time(date, r["arrival_time"], tz) - arr < 60 for r in to): problems.append(f"arrival differs: GTFS {to[0]['arrival_time']} vs {l['scheduledEndTime']}")
    local = datetime.datetime.fromtimestamp(iso(l["scheduledStartTime"]), ZoneInfo(l["from"].get("tz") or tz))
    if problems: bad += 1; print(f"  BAD   {label}: " + "; ".join(problems))
    else: ok += 1; print(f"  ok    {label}: {l['from']['name']} {local:%a %H:%M %Z} -> {l['to']['name']} matches the agency schedule (trip {native}, {date})")
print(f"\n{ok} legs match the agency schedules, {bad} differ, {skipped} not checked")
