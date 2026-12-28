#!/usr/bin/env python3
"""Build rail/dist/rail-lines.json: simplified rail line shapes and their stops.

    python3 -I tools/rail/build.py --cache SOME_EMPTY_FOLDER_OUTSIDE_THE_REPO

Reads the public MBTA and Amtrak GTFS zips (downloading any that are not in the
cache folder) and streams only the tables it needs, so nothing is unzipped.
Each output line is one physical branch in one direction, with stops in order.

Metra and the South Shore Line are left out on purpose: when this was written we
could not confirm terms allowing redistribution. Check that before adding them.
"""

import argparse
import collections
import csv
import datetime
import io
import json
import math
import os
import re
import urllib.request
import zipfile

USER_AGENT = "CorpseGPS-rail/1.0 (+https://github.com/aidenprograms/freeman-nav)"
REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUTPUT = os.path.join(REPO, "rail", "dist", "rail-lines.json")

FEEDS = {
    "mbta": "https://cdn.mbta.com/MBTA_GTFS.zip",
    "amtrak": "https://content.amtrak.com/content/gtfs/GTFS.zip",
}
CREDITS = [
    "MBTA GTFS, provided by MassDOT (Massachusetts Department of Transportation)",
    "Amtrak GTFS, published by Amtrak",
]

# Amtrak routes with a station in Illinois, Indiana or Massachusetts.
AMTRAK_ROUTES = {
    # Illinois / Indiana
    "Blue Water", "Borealis", "California Zephyr", "Capitol Limited", "Cardinal",
    "Carl Sandburg", "City of New Orleans", "Empire Builder", "Floridian",
    "Hiawatha Service", "Illini", "Illinois Zephyr", "Lake Shore Limited",
    "Lincoln Service", "Lincoln Service Missouri River Runner", "Pere Marquette",
    "Saluki", "Southwest Chief", "Texas Eagle", "Wolverine",
    # Massachusetts (Lake Shore Limited is above)
    "Acela", "Amtrak Hartford Line", "Downeaster", "Northeast Regional",
    "Valley Flyer", "Vermonter",
}

# The Amtrak feed gives some stations unclear or badly capitalised names.
AMTRAK_NAMES = {
    "BOS": "Boston South Station", "BBY": "Boston Back Bay", "BON": "Boston North Station",
    "NYP": "New York Moynihan Train Hall at Penn Station", "STS": "New Haven State Street",
    "BWI": "BWI Thurgood Marshall Airport Station", "MCG": "McGregor", "LEE": "Lee's Summit",
}
# The feed puts this stop at the airport terminals, 1 km from the platforms.
AMTRAK_PLACES = {"EWR": (40.7045, -74.1907)}

TOLERANCE_M = {"subway": 8, "tram": 8, "commuter": 8, "intercity": 15}
STOP_REACH_M = 400          # a stop farther than this from its shape means a bad shape
SAME_TRACK_M = 150          # closer than this counts as the same track
# A branch must add at least this many metres of new track. Amtrak is higher so a
# short terminal approach (such as south of Washington) is not called a branch.
NEW_BRANCH_M = {"subway": 1500, "tram": 1500, "commuter": 1500, "intercity": 3000}
M_PER_DEG = 111195.0


# ---- reading GTFS -----------------------------------------------------------

def fetch(name, cache):
    path = os.path.join(cache, name + ".zip")
    if not os.path.exists(path):
        request = urllib.request.Request(FEEDS[name], headers={"User-Agent": USER_AGENT})
        with urllib.request.urlopen(request, timeout=120) as reply, open(path + ".part", "wb") as out:
            while chunk := reply.read(1 << 20):
                out.write(chunk)
        os.replace(path + ".part", path)
    return zipfile.ZipFile(path)


def rows(feed, table):
    with feed.open(table + ".txt") as raw:
        yield from csv.DictReader(io.TextIOWrapper(raw, "utf-8-sig"), skipinitialspace=True)


# ---- geometry ---------------------------------------------------------------

def metres(points):
    """Project lat/lon to local x/y metres (good enough for nearby comparisons)."""
    k = math.cos(math.radians(points[0][0]))
    return [(lon * M_PER_DEG * k, lat * M_PER_DEG) for lat, lon in points]


def distance(a, b):
    k = math.cos(math.radians((a[0] + b[0]) / 2))
    return math.hypot((a[0] - b[0]) * M_PER_DEG, (a[1] - b[1]) * M_PER_DEG * k)


def path_length(points):
    return sum(distance(a, b) for a, b in zip(points, points[1:]))


def simplify(points, tolerance):
    """Douglas-Peucker, iterative so long Amtrak shapes do not hit recursion limits."""
    keep = {0, len(points) - 1}
    stack = [(0, len(points) - 1)]
    while stack:
        first, last = stack.pop()
        if last - first < 2:
            continue
        xy = metres(points[first:last + 1])
        (ax, ay), (bx, by) = xy[0], xy[-1]
        dx, dy = bx - ax, by - ay
        square = dx * dx + dy * dy
        worst, index = -1.0, first
        for i, (x, y) in enumerate(xy[1:-1], first + 1):
            t = max(0.0, min(1.0, ((x - ax) * dx + (y - ay) * dy) / square)) if square else 0.0
            off = math.hypot(x - ax - t * dx, y - ay - t * dy)
            if off > worst:
                worst, index = off, i
        if worst > tolerance:
            keep.add(index)
            stack += [(first, index), (index, last)]
    return [points[i] for i in sorted(keep)]


def samples(points, step=75.0):
    """Points every `step` metres along a path."""
    out = [points[0]]
    for a, b in zip(points, points[1:]):
        n = max(1, math.ceil(distance(a, b) / step))
        out += [(a[0] + (b[0] - a[0]) * i / n, a[1] + (b[1] - a[1]) * i / n) for i in range(1, n + 1)]
    return out


def new_track(points, existing):
    """Metres of `points` that are not close to the path `existing`."""
    cell = 0.0025  # degrees: over SAME_TRACK_M in both directions at US latitudes
    grid = collections.defaultdict(list)
    for p in samples(existing):
        grid[int(p[0] // cell), int(p[1] // cell)].append(p)
    total, walk = 0.0, samples(points)
    for a, b in zip(walk, walk[1:]):
        r, c = int(b[0] // cell), int(b[1] // cell)
        near = (q for i in (-1, 0, 1) for j in (-1, 0, 1) for q in grid.get((r + i, c + j), ()))
        if not any(distance(b, q) <= SAME_TRACK_M for q in near):
            total += distance(a, b)
    return total


def nearest(points, stop):
    """(metres along the path, metres away) at the path's closest point to a stop."""
    best, along = (0.0, math.inf), 0.0
    for a, b in zip(points, points[1:]):
        (ax, ay), (bx, by), (px, py) = metres([a, b, (stop["lat"], stop["lon"])])
        dx, dy = bx - ax, by - ay
        length = math.hypot(dx, dy)
        t = max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / length ** 2)) if length else 0.0
        away = math.hypot(px - ax - t * dx, py - ay - t * dy)
        if away < best[1]:
            best = (along + t * length, away)
        along += length
    return best


def fits(line):
    return all(nearest(line["points"], s)[1] <= STOP_REACH_M for s in line["stops"])


def encode(points):
    """Google encoded polyline, precision 5."""
    out, previous = [], (0, 0)
    for lat, lon in points:
        current = (round(lat * 1e5), round(lon * 1e5))
        for value, before in zip(current, previous):
            delta = value - before
            delta = ~(delta << 1) if delta < 0 else delta << 1
            while delta >= 0x20:
                out.append(chr((0x20 | (delta & 0x1F)) + 63))
                delta >>= 5
            out.append(chr(delta + 63))
        previous = current
    return "".join(out)


# ---- choosing lines ---------------------------------------------------------

def slug(text):
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")


def mbta_routes(feed):
    """{route_id: (name, kind)} for subway, light rail and commuter rail."""
    kinds = {"0": "tram", "1": "subway", "2": "commuter"}
    return {r["route_id"]: (r["route_long_name"], kinds[r["route_type"]])
            for r in rows(feed, "routes")
            if r["route_type"] in kinds and r["agency_id"] == "1"}


def amtrak_routes(feed):
    found = {r["route_id"]: (r["route_long_name"], "intercity") for r in rows(feed, "routes")
             if r["route_type"] == "2" and r["route_long_name"] in AMTRAK_ROUTES}
    missing = AMTRAK_ROUTES - {name for name, _ in found.values()}
    if missing:
        print("warning: not in the Amtrak feed any more:", ", ".join(sorted(missing)))
    return found


def read_lines(feed, system, routes):
    """All distinct branches of the given routes, unsimplified."""
    trips = {}
    for t in rows(feed, "trips"):
        # trip_route_type 3 marks buses replacing trains on a rail route
        if t["route_id"] in routes and t.get("trip_route_type") != "3":
            trips[t["trip_id"]] = (t["route_id"], t["shape_id"], t["direction_id"])

    calls = collections.defaultdict(list)
    for s in rows(feed, "stop_times"):
        if s["trip_id"] in trips:
            calls[s["trip_id"]].append((int(s["stop_sequence"]), s["stop_id"]))
    shape_ids = {shape for _, shape, _ in trips.values()}
    shapes = collections.defaultdict(list)
    for p in rows(feed, "shapes"):
        if p["shape_id"] in shape_ids:
            shapes[p["shape_id"]].append((int(p["shape_pt_sequence"]),
                                          float(p["shape_pt_lat"]), float(p["shape_pt_lon"])))
    shapes = {k: [(lat, lon) for _, lat, lon in sorted(v)] for k, v in shapes.items()}
    stops = {s["stop_id"]: s for s in rows(feed, "stops")}

    def station(stop_id):
        s = stops[stop_id]
        s = stops.get(s.get("parent_station") or "", s)
        name, place = s["stop_name"], (float(s["stop_lat"]), float(s["stop_lon"]))
        if system == "Amtrak":
            name = AMTRAK_NAMES.get(stop_id) or re.sub(r"\s+Amtrak( Station)?$", "", name)
            place = AMTRAK_PLACES.get(stop_id, place)
        return {"name": name, "lat": round(place[0], 5), "lon": round(place[1], 5)}

    # For every route and shape, keep the trip that calls at the most stations.
    fullest = {}
    for trip, key in trips.items():
        if trip in calls and len(calls[trip]) > len(calls.get(fullest.get(key), ())):
            fullest[key] = trip

    def make_line(route, shape, trip):
        name, kind = routes[route]
        ids = [stop for _, stop in sorted(calls[trip])]
        line = {"route": route, "name": name, "system": system, "kind": kind, "shape": shape,
                "calls": frozenset(ids), "points": shapes.get(shape), "stops": [station(i) for i in ids]}
        # A few Amtrak shapes are drawn against the direction of travel.
        if line["points"] and nearest(line["points"], line["stops"][0]) > nearest(line["points"], line["stops"][-1]):
            line["points"] = line["points"][::-1]
        return line

    lines, no_shape = [], []
    for route, (name, kind) in routes.items():
        both = {"0": [], "1": []}
        for (r, shape, direction), trip in fullest.items():
            if r == route:
                both[direction].append(make_line(route, shape, trip))
        # One direction is enough. The MBTA marks its standard shapes "canonical-";
        # prefer those, then the longest.
        options = sorted(both["0"], key=lambda o: (not o["shape"].startswith("canonical-"),
                                                   -path_length(o["points"] or [])))
        chosen = []
        for line in options:
            if not line["points"]:
                no_shape.append(line)
                continue
            if kind in ("subway", "tram") and not line["shape"].startswith("canonical-"):
                continue  # a few early/late trips run onto other branches; not a branch of their own
            if not all(new_track(line["points"], other["points"]) >= NEW_BRANCH_M[kind] for other in chosen):
                continue
            if not fits(line):  # use the opposite direction's shape if that one is sound
                ends = {line["stops"][0]["name"], line["stops"][-1]["name"]}
                spare = [o for o in both["1"] if o["points"] and fits(o)
                         and {o["stops"][0]["name"], o["stops"][-1]["name"]} == ends]
                if spare:
                    line = spare[0]
                    line["points"] = line["points"][::-1]
                    line["stops"] = line["stops"][::-1]
                else:
                    print("warning: a stop is off the shape of", name)
            chosen.append(line)
        lines += chosen

    # Join routes that are the same train under two names (Illini/Saluki).
    merged = {}
    for line in lines + no_shape:
        key = line["calls"]
        if key not in merged:
            if line["points"]:
                merged[key] = line
            elif line["name"] not in {other["name"] for other in lines}:
                print("warning: no usable shape for", line["name"])
        elif system == "Amtrak" and line["name"] not in merged[key]["name"].split(" / "):
            merged[key]["name"] += " / " + line["name"]
    return list(merged.values())


def name_ids(lines):
    """Give each line a stable readable id such as mbta-red-ashmont."""
    groups = collections.defaultdict(list)
    for line in lines:
        base = line["route"].removeprefix("CR-") if line["system"] == "MBTA" else line["name"]
        base = slug(line["system"] + " " + base.removeprefix("Amtrak "))
        groups[base].append(line)
    used = set()
    for base, group in groups.items():
        lasts = [line["stops"][-1]["name"] for line in group]
        firsts = [line["stops"][0]["name"] for line in group]
        ends = lasts if len(set(lasts)) >= len(set(firsts)) else firsts
        for i, line in enumerate(group):
            end = slug(re.sub(r" ((Union|South|North) Station|Moynihan .*)$", "", ends[i]))
            name = base if len(group) == 1 or base.endswith("-" + end) else base + "-" + end
            if name in used:  # same ends, different way round: name it after a stop only it has
                twin = next(other for other in group if other.get("id") == name)
                known = {s["name"] for s in twin["stops"]}
                via = [s["name"] for s in line["stops"] if s["name"] not in known]
                name += "-via-" + slug(via[0]) if via else "-alternate"
            if name in used:
                raise SystemExit("two lines would share the id " + name)
            used.add(name)
            line["id"] = name


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--cache", required=True, help="folder for the downloaded zips (keep it outside the repo)")
    parser.add_argument("--amtrak", action="store_true",
                        help="also build Amtrak. Not for shipping: Amtrak publishes no licence for its feed")
    args = parser.parse_args()
    cache = os.path.abspath(args.cache)
    if os.path.commonpath([cache, REPO]) == REPO:
        parser.error("--cache must be outside the repo")
    os.makedirs(cache, exist_ok=True)

    lines = []
    feeds = [("mbta", "MBTA", mbta_routes)] + ([("amtrak", "Amtrak", amtrak_routes)] if args.amtrak else [])
    for name, system, pick in feeds:
        with fetch(name, cache) as feed:
            lines += read_lines(feed, system, pick(feed))
    name_ids(lines)

    result = {"v": 1, "built": datetime.date.today().isoformat(), "credits": CREDITS if args.amtrak else CREDITS[:1], "lines": [
        {"id": line["id"], "name": line["name"], "system": line["system"], "kind": line["kind"],
         "path": encode(simplify(line["points"], TOLERANCE_M[line["kind"]])), "stops": line["stops"]}
        for line in lines]}
    os.makedirs(os.path.dirname(OUTPUT), exist_ok=True)
    with open(OUTPUT, "w", encoding="utf-8") as out:
        json.dump(result, out, ensure_ascii=False, separators=(",", ":"))
        out.write("\n")
    print(f"{len(lines)} lines, {os.path.getsize(OUTPUT) / 1000:.0f} KB -> {OUTPUT}")


if __name__ == "__main__":
    main()
