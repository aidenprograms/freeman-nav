#!/usr/bin/env python3
"""Builds small static schedule files for the agencies Transitous is missing (config/regional_transit.json).

For each agency: download its official GTFS zip, check it, and write
  <out>/<agency>/index.json     agency, time zone, dates, stops, routes and service calendars
  <out>/<agency>/s/<stop>.json  every trip that stops there: [trip, route, headsign, service, arr, dep, seq, flags]
plus <out>/manifest.json listing every agency and its state.

The phone reads a stop's file for Nearby, and joins two stops' files on trip id for direct trips.
Times are seconds after the service day's noon minus 12 hours (GTFS), so 25:10 stays 25:10.
flags: 1 = no pickup there, 2 = no drop-off there.

If an agency's download or check fails, its previous files (from --previous) are kept and the manifest
says so. A schedule ending within 14 days is flagged; an ended one is marked expired (the app skips it).

Usage: tools/build_regional_transit.py --out site [--previous old-site] [--only id,id] [--today YYYY-MM-DD]
Standard library only.
"""
import argparse, csv, datetime as dt, hashlib, io, json, os, re, shutil, sys, tempfile, urllib.request, zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CONFIG = os.path.join(ROOT, "config", "regional_transit.json")
UA = "FreemanNav-schedules (+https://github.com/aidenprograms/freeman-nav)"
# Rough state boxes (lat, lon), to catch a feed pointing at the wrong place.
STATE_BOX = {"MA": (41.0, -73.6, 43.0, -69.8), "IL": (36.9, -91.6, 42.6, -87.0), "IN": (37.7, -88.2, 41.8, -84.7)}
REQUIRED = ["agency.txt", "stops.txt", "routes.txt", "trips.txt", "stop_times.txt"]
WARN_DAYS = 14


class FeedError(Exception):
    pass


def download(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=120) as r:
        data = r.read()
    if not data.startswith(b"PK"):
        raise FeedError(f"not a zip ({len(data)} bytes)")
    return data


def read_table(z: zipfile.ZipFile, name: str):
    # Some feeds put the files in a folder inside the zip.
    match = [n for n in z.namelist() if n == name or n.endswith("/" + name)]
    if not match:
        return None
    text = z.read(match[0]).decode("utf-8-sig", errors="replace")
    rows = list(csv.DictReader(io.StringIO(text), skipinitialspace=True))
    return [{(k or "").strip(): (v or "").strip() for k, v in r.items()} for r in rows]


def secs(t: str):
    if not t:
        return None
    m = re.fullmatch(r"(\d{1,3}):(\d{2}):(\d{2})", t)
    if not m:
        raise FeedError(f"bad time {t!r}")
    return int(m[1]) * 3600 + int(m[2]) * 60 + int(m[3])


def ymd(s: str) -> dt.date:
    return dt.date(int(s[:4]), int(s[4:6]), int(s[6:8]))


def stop_key(stop_id: str, used: set) -> str:
    k = stop_id if re.fullmatch(r"[A-Za-z0-9_.\-]{1,60}", stop_id) else "x" + hashlib.sha1(stop_id.encode()).hexdigest()[:12]
    while k in used:
        k = "x" + hashlib.sha1((k + "!").encode()).hexdigest()[:12]
    used.add(k)
    return k


def build_agency(a: dict, data: bytes, today: dt.date, out_dir: str) -> dict:
    z = zipfile.ZipFile(io.BytesIO(data))
    tables = {n: read_table(z, n) for n in REQUIRED + ["calendar.txt", "calendar_dates.txt", "feed_info.txt"]}
    missing = [n for n in REQUIRED if not tables[n]]
    if missing:
        raise FeedError("missing or empty: " + ", ".join(missing))
    if not tables["calendar.txt"] and not tables["calendar_dates.txt"]:
        raise FeedError("no calendar.txt or calendar_dates.txt")

    tz = next((r.get("agency_timezone") for r in tables["agency.txt"] if r.get("agency_timezone")), None)
    if not tz:
        raise FeedError("no agency_timezone")

    # Service calendars: [days "1111100", start, end, [added dates], [removed dates]]
    services = {}
    for r in tables["calendar.txt"] or []:
        days = "".join(r.get(d, "0") or "0" for d in ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"])
        services[r["service_id"]] = [days, r["start_date"], r["end_date"], [], []]
    for r in tables["calendar_dates.txt"] or []:
        s = services.setdefault(r["service_id"], ["0000000", r["date"], r["date"], [], []])
        if r.get("exception_type") == "1":
            s[3].append(r["date"])
        elif r.get("exception_type") == "2":
            s[4].append(r["date"])
    # Each service's real first and last day, including added dates.
    for s in services.values():
        dates = [s[1], s[2]] + s[3]
        s[1], s[2] = min(dates), max(dates)
        s[3].sort(); s[4].sort()
    if not services:
        raise FeedError("no services")
    start = min(s[1] for s in services.values())
    end = max(s[2] for s in services.values())

    routes = {}
    for r in tables["routes.txt"]:
        routes[r["route_id"]] = [r.get("route_short_name", ""), r.get("route_long_name", ""), r.get("route_color", ""),
                                 r.get("route_text_color", ""), int(r.get("route_type") or 3)]

    trips = {}
    for r in tables["trips.txt"]:
        if r["route_id"] not in routes:
            continue
        if r["service_id"] not in services:
            continue
        trips[r["trip_id"]] = (r["route_id"], r.get("trip_headsign", ""), r["service_id"])
    if not trips:
        raise FeedError("no trips with a known route and service")

    # stop_times by trip, with untimed stops filled in between timepoints.
    by_trip = {}
    for r in tables["stop_times.txt"]:
        if r["trip_id"] in trips:
            by_trip.setdefault(r["trip_id"], []).append(r)
    events = {}  # stop_id -> list
    for trip_id, rows in by_trip.items():
        rows.sort(key=lambda r: int(r["stop_sequence"]))
        arr = [secs(r.get("arrival_time", "")) for r in rows]
        dep = [secs(r.get("departure_time", "")) for r in rows]
        for i in range(len(rows)):
            if arr[i] is None: arr[i] = dep[i]
            if dep[i] is None: dep[i] = arr[i]
        known = [i for i in range(len(rows)) if dep[i] is not None]
        if not known or known[0] != 0 or known[-1] != len(rows) - 1:
            continue  # first and last stop must be timed (GTFS requires it); skip broken trips
        # Untimed stops: spread the time between timepoints by distance along the route when the feed gives
        # it (shape_dist_traveled), otherwise evenly by stop.
        def dist(r):
            try: return float(r.get("shape_dist_traveled") or "")
            except ValueError: return None
        for a_i, b_i in zip(known, known[1:]):
            da, db = dist(rows[a_i]), dist(rows[b_i])
            span = arr[b_i] - dep[a_i]
            for k in range(a_i + 1, b_i):
                dk = dist(rows[k])
                if da is not None and db is not None and dk is not None and db > da and da <= dk <= db:
                    t = dep[a_i] + round(span * (dk - da) / (db - da))
                else:
                    t = dep[a_i] + span * (k - a_i) // (b_i - a_i)
                arr[k] = dep[k] = t
        route_id, headsign, service = trips[trip_id]
        last = len(rows) - 1
        for i, r in enumerate(rows):
            flags = 0
            if r.get("pickup_type") == "1" or i == last: flags |= 1
            if r.get("drop_off_type") == "1" or i == 0: flags |= 2
            events.setdefault(r["stop_id"], []).append([trip_id, route_id, headsign or None, service, arr[i], dep[i], int(r["stop_sequence"]), flags])
    if not events:
        raise FeedError("no usable stop times")

    stops_all = {r["stop_id"]: r for r in tables["stops.txt"]}
    used, stops, missing_coords = set(), [], 0
    os.makedirs(os.path.join(out_dir, "s"), exist_ok=True)
    biggest = 0
    for stop_id in sorted(events):
        s = stops_all.get(stop_id)
        try:
            lat, lon = float(s["stop_lat"]), float(s["stop_lon"])
        except (TypeError, KeyError, ValueError):
            missing_coords += 1
            continue
        key = stop_key(stop_id, used)
        stops.append([key, s.get("stop_name") or stop_id, round(lat, 6), round(lon, 6), stop_id])
        ev = sorted(events[stop_id], key=lambda e: (e[5], e[0]))
        body = json.dumps({"d": ev}, separators=(",", ":"))
        biggest = max(biggest, len(body))
        with open(os.path.join(out_dir, "s", key + ".json"), "w") as f:
            f.write(body)
    if not stops:
        raise FeedError("no stops with coordinates")

    lats = [s[2] for s in stops]; lons = [s[3] for s in stops]
    box = STATE_BOX.get(a["state"])
    if box:
        inside = sum(box[0] <= s[2] <= box[2] and box[1] <= s[3] <= box[3] for s in stops)
        if inside < 0.8 * len(stops):
            raise FeedError(f"only {inside} of {len(stops)} stops are in {a['state']}")

    end_date = ymd(end)
    status = "ok"
    warning = None
    if end_date < today:
        status = "expired"; warning = f"schedule ended {end_date.isoformat()}"
    elif (end_date - today).days <= WARN_DAYS:
        warning = f"schedule ends {end_date.isoformat()}"

    index = {
        "v": 1, "id": a["id"], "name": a["name"], "short": a.get("short", a["name"]), "state": a["state"], "tz": tz,
        "credit": a.get("credit"), "live": a.get("live") if a.get("live_status") in ("live", "test") else None,
        "liveStatus": a.get("live_status", "none"), "built": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "start": start, "end": end,
        "bbox": [round(min(lats), 5), round(min(lons), 5), round(max(lats), 5), round(max(lons), 5)],
        "stops": stops, "routes": routes, "services": services,
    }
    with open(os.path.join(out_dir, "index.json"), "w") as f:
        json.dump(index, f, separators=(",", ":"))
    return {"status": status, "warning": warning, "stops": len(stops), "trips": len(by_trip),
            "skippedStops": missing_coords, "largestStopFile": biggest,
            **{k: index[k] for k in ("id", "name", "short", "state", "tz", "credit", "live", "liveStatus", "built", "start", "end", "bbox")}}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--previous")
    ap.add_argument("--only")
    ap.add_argument("--today")
    args = ap.parse_args()
    cfg = json.load(open(CONFIG))
    today = dt.date.fromisoformat(args.today) if args.today else dt.date.today()
    only = set(args.only.split(",")) if args.only else None
    os.makedirs(args.out, exist_ok=True)
    manifest = {"v": 1, "built": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "agencies": [], "heldBack": cfg.get("held_back", [])}
    prev_manifest = {}
    if args.previous and os.path.exists(os.path.join(args.previous, "manifest.json")):
        prev_manifest = {a["id"]: a for a in json.load(open(os.path.join(args.previous, "manifest.json")))["agencies"]}
    failures = 0
    for a in cfg["agencies"]:
        if only and a["id"] not in only:
            continue
        dest = os.path.join(args.out, a["id"])
        tmp = tempfile.mkdtemp(prefix=a["id"] + "-")
        try:
            info = build_agency(a, download(a["url"]), today, tmp)
            shutil.rmtree(dest, ignore_errors=True)
            shutil.move(tmp, dest)
            print(f"{a['id']:13} {info['status']:8} {info['stops']:5} stops {info['trips']:6} trips  ends {info['end']}"
                  f"  largest stop file {info['largestStopFile'] // 1024} KB" + (f"  WARNING {info['warning']}" if info["warning"] else ""))
            if info["warning"]:
                print(f"::warning title={a['short']} schedule::{info['warning']}")
        except Exception as e:  # keep the last good copy
            shutil.rmtree(tmp, ignore_errors=True)
            failures += 1
            old = os.path.join(args.previous, a["id"]) if args.previous else None
            if old and os.path.exists(os.path.join(old, "index.json")):
                if os.path.abspath(old) != os.path.abspath(dest):
                    shutil.rmtree(dest, ignore_errors=True)
                    shutil.copytree(old, dest)
                prev = prev_manifest.get(a["id"])
                if prev is None:  # rebuild the entry from the kept index
                    idx = json.load(open(os.path.join(dest, "index.json")))
                    prev = {k: idx.get(k) for k in ("id", "name", "short", "state", "tz", "credit", "live", "liveStatus", "built", "start", "end", "bbox")}
                    prev["stops"] = len(idx.get("stops", []))
                info = dict(prev, status="kept-previous", error=str(e)[:200])
                if info.get("end") and info["end"] < today.strftime("%Y%m%d"):
                    info["status"] = "expired"
                print(f"{a['id']:13} KEPT PREVIOUS: {e}")
            else:
                info = {"id": a["id"], "name": a["name"], "short": a.get("short"), "state": a["state"], "status": "failed", "error": str(e)[:200]}
                print(f"{a['id']:13} FAILED: {e}")
            print(f"::warning title={a.get('short', a['id'])} download::{str(e)[:200]}")
        manifest["agencies"].append(info)
    with open(os.path.join(args.out, "manifest.json"), "w") as f:
        json.dump(manifest, f, indent=1)
    ok = sum(a["status"] == "ok" for a in manifest["agencies"])
    print(f"{ok} ok, {failures} failed of {len(manifest['agencies'])}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
