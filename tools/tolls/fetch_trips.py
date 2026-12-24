"""Real road geometry for the Trip cost checks (NavCore/Tests/NavCoreTests/TollTripTests.swift).

Fetches each trip once from the public OSRM demo server (OpenStreetMap data, ODbL), simplifies the line to within
2 m and writes NavCore/Tests/NavCoreTests/Fixtures/tolls/<trip>.json. Responses are cached in tools/tolls/.cache.
Run rarely: one request per trip.

    python3 tools/tolls/fetch_trips.py
"""
import hashlib, json, math, pathlib, time, urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[2]
OUT = ROOT / "NavCore" / "Tests" / "NavCoreTests" / "Fixtures" / "tolls"
CACHE = pathlib.Path(__file__).resolve().parent / ".cache"
UA = "FreemanNav-tolls/1.0 (+https://github.com/aidenprograms/freeman-nav)"

HARVARD, WELLESLEY, COPLEY = (42.3736, -71.1190), (42.2964, -71.2929), (42.3496, -71.0779)
SPRINGFIELD, WORCESTER = (42.1015, -72.5898), (42.2626, -71.8023)
SOUTH_STATION, LOGAN = (42.3523, -71.0552), (42.3656, -71.0096)
MT_CARMEL, EVANSVILLE, LOOP = (38.4106, -87.7614), (37.9747, -87.5558), (41.8781, -87.6298)
ROCKFORD, OHARE, NAPERVILLE = (42.2711, -89.0940), (41.9786, -87.9048), (41.7508, -88.1535)
TIMES_SQ, PORTLAND = (40.7580, -73.9855), (43.6591, -70.2568)

# name: waypoints. A waypoint on a road makes the route use it.
TRIPS = {
    "cambridge-wellesley-pike": [HARVARD, (42.3510, -71.1840), WELLESLEY],
    "wellesley-cambridge-pike": [WELLESLEY, (42.3512, -71.1838), HARVARD],
    "cambridge-wellesley-local": [HARVARD, (42.3370, -71.1675), (42.3330, -71.2100), WELLESLEY],
    "boston-springfield": [COPLEY, SPRINGFIELD],
    "springfield-boston": [SPRINGFIELD, COPLEY],
    "boston-worcester": [COPLEY, WORCESTER],
    "worcester-boston": [WORCESTER, COPLEY],
    "downtown-logan": [SOUTH_STATION, LOGAN],
    "logan-downtown": [LOGAN, SOUTH_STATION],
    "tobin-southbound": [(42.3918, -71.0328), (42.3800, -71.0470), (42.3720, -71.0640)],
    "tobin-northbound": [(42.3720, -71.0640), (42.3803, -71.0465), (42.3918, -71.0328)],
    "pike-crossing-128": [(42.3180, -71.2530), (42.3290, -71.2530), (42.3700, -71.2520), (42.3800, -71.2480)],
    "mtcarmel-evansville": [MT_CARMEL, EVANSVILLE],
    "mtcarmel-chicago": [MT_CARMEL, LOOP],
    "chicago-rockford": [LOOP, ROCKFORD],
    "rockford-chicago": [ROCKFORD, LOOP],
    "ohare-naperville": [OHARE, NAPERVILLE],
    "naperville-ohare": [NAPERVILLE, OHARE],
    "chicago-indiana-skyway": [LOOP, (41.7055, -87.5420), (41.6800, -87.4900)],
    "indiana-chicago-skyway": [(41.6800, -87.4900), (41.7057, -87.5418), LOOP],
    "boston-nyc": [COPLEY, TIMES_SQ],
    "nyc-boston": [TIMES_SQ, COPLEY],
    "boston-portland": [COPLEY, PORTLAND],
    "portland-boston": [PORTLAND, COPLEY],
    "boston-manchester-nh": [COPLEY, (42.9956, -71.4548)],
    "boston-concord-nh": [COPLEY, (43.2081, -71.5376)],
    "gwb-into-nyc": [(40.8510, -73.9701), (40.8500, -73.9350)],
    "gwb-out-of-nyc": [(40.8500, -73.9350), (40.8510, -73.9701)],
    "statenisland-brooklyn": [(40.6060, -74.0800), (40.6262, -74.0300)],
    "brooklyn-statenisland": [(40.6262, -74.0300), (40.6060, -74.0800)],
    "stfrancisville-cannonball": [(38.5911, -87.6467), (38.5967, -87.6455), (38.6030, -87.6250)],
}


def get(url):
    CACHE.mkdir(exist_ok=True)
    f = CACHE / ("osrm-" + hashlib.sha1(url.encode()).hexdigest() + ".json")
    if f.exists():
        return json.loads(f.read_text())
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=90) as r:
        d = json.loads(r.read())
    f.write_text(json.dumps(d))
    time.sleep(1.5)
    return d


def perp(p, a, b):
    """Distance in meters from p to segment ab (equirectangular, fine at this scale)."""
    k = math.cos(math.radians(p[0]))
    ax, ay, bx, by, px, py = a[1] * k, a[0], b[1] * k, b[0], p[1] * k, p[0]
    dx, dy = bx - ax, by - ay
    t = 0 if dx == dy == 0 else max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy)))
    return math.hypot(px - (ax + t * dx), py - (ay + t * dy)) * 111_320


def simplify(pts, tol=2.0):
    keep = [False] * len(pts)
    keep[0] = keep[-1] = True
    stack = [(0, len(pts) - 1)]
    while stack:
        i, j = stack.pop()
        best, idx = 0, None
        for k in range(i + 1, j):
            d = perp(pts[k], pts[i], pts[j])
            if d > best:
                best, idx = d, k
        if idx is not None and best > tol:
            keep[idx] = True
            stack += [(i, idx), (idx, j)]
    return [p for p, k in zip(pts, keep) if k]


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for name, wps in TRIPS.items():
        coords = ";".join(f"{lon},{lat}" for lat, lon in wps)
        d = get(f"https://router.project-osrm.org/route/v1/driving/{coords}?overview=full&geometries=geojson&steps=true")
        r = d["routes"][0]
        pts = [(round(lat, 6), round(lon, 6)) for lon, lat in r["geometry"]["coordinates"]]
        roads = []
        for leg in r["legs"]:
            for s in leg["steps"]:
                n = (s.get("ref") or s.get("name") or "").strip()
                if n and (not roads or roads[-1] != n):
                    roads.append(n)
        small = simplify(pts)
        (OUT / f"{name}.json").write_text(json.dumps({
            "source": "OSRM demo server, OpenStreetMap data (ODbL)", "seconds": round(r["duration"]),
            "meters": round(r["distance"]), "roads": roads, "points": [[a, b] for a, b in small]}, separators=(",", ":")))
        print(f"{name}: {r['distance'] / 1609.344:.0f} mi, {len(pts)} -> {len(small)} points; {' > '.join(roads[:14])}")


if __name__ == "__main__":
    main()
