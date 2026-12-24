"""Fetch toll points from OpenStreetMap with the direction of the road they sit on.

For each area: every highway=toll_gantry / barrier=toll_booth node, plus the highway way(s) through it, so each
point knows which way traffic flows past it (bearing of the way at the node, and whether the way is one-way).
Cached in tools/tolls/.cache (gitignored). Used to write tolls/src/*.json; the app never calls OpenStreetMap.

  python3 tools/tolls/osm_points.py            # refresh every area
"""
import hashlib, json, math, os, sys, time, urllib.error, urllib.parse, urllib.request

UA = "FreemanNav-tolls/1.0 (+https://github.com/aidenprograms/freeman-nav)"
CACHE = os.path.join(os.path.dirname(__file__), ".cache")
OVERPASS = "https://overpass-api.de/api/interpreter"

AREAS = {
    "ma": 'area["ISO3166-2"="US-MA"]->.a;',
    "il": 'area["ISO3166-2"="US-IL"]->.a;',
    "in": 'area["ISO3166-2"="US-IN"]->.a;',
    "nh": 'area["ISO3166-2"="US-NH"]->.a;',
    "me": 'area["ISO3166-2"="US-ME"]->.a;',
    "ny": 'area["ISO3166-2"="US-NY"]->.a;',
    "nj": 'area["ISO3166-2"="US-NJ"]->.a;',
}


def _query(q):
    os.makedirs(CACHE, exist_ok=True)
    path = os.path.join(CACHE, hashlib.sha1(q.encode()).hexdigest() + ".json")
    if os.path.exists(path):
        return json.load(open(path))
    for attempt in range(4):
        req = urllib.request.Request(OVERPASS, data=urllib.parse.urlencode({"data": q}).encode(), headers={"User-Agent": UA})
        try:
            with urllib.request.urlopen(req, timeout=300) as r:
                data = json.load(r)
            break
        except urllib.error.HTTPError as e:   # 429 / 502 / 504: the public server is busy; wait and try again
            if attempt == 3 or e.code not in (429, 502, 503, 504):
                raise
            time.sleep(60 * (attempt + 1))
    json.dump(data, open(path, "w"))
    time.sleep(5)
    return data


def bearing(a, b):
    la1, lo1, la2, lo2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    y = math.sin(lo2 - lo1) * math.cos(la2)
    x = math.cos(la1) * math.sin(la2) - math.sin(la1) * math.cos(la2) * math.cos(lo2 - lo1)
    return (math.degrees(math.atan2(y, x)) + 360) % 360


def points(area_key=None, query_area=None):
    """Toll nodes in an area: [{osm, lat, lon, tags, ways:[{bearing, oneway, highway, name, ref}]}]."""
    area = query_area or AREAS[area_key]
    q = f"""[out:json][timeout:280];{area}
(node["highway"="toll_gantry"](area.a);node["barrier"="toll_booth"](area.a);)->.t;
.t out body;
way(bn.t)["highway"]->.w;
.w out body geom;"""
    data = _query(q)
    nodes = {e["id"]: e for e in data["elements"] if e["type"] == "node"}
    out = {i: {"osm": i, "lat": n["lat"], "lon": n["lon"], "tags": n.get("tags", {}), "ways": []} for i, n in nodes.items()}
    for w in (e for e in data["elements"] if e["type"] == "way"):
        geom = [(g["lat"], g["lon"]) for g in w.get("geometry", [])]
        tags = w.get("tags", {})
        oneway = tags.get("oneway") in ("yes", "1", "-1") or tags.get("junction") == "roundabout" or tags.get("highway") in ("motorway", "motorway_link")
        reverse = tags.get("oneway") == "-1"
        for k, nid in enumerate(w["nodes"]):
            if nid not in out or not geom:
                continue
            a = geom[max(0, k - 1)]
            b = geom[min(len(geom) - 1, k + 1)]
            if a == b:
                continue
            br = bearing(a, b)
            if reverse:
                br = (br + 180) % 360
            out[nid]["ways"].append({"bearing": round(br, 1), "oneway": oneway, "highway": tags.get("highway"),
                                     "name": tags.get("name"), "ref": tags.get("ref"), "way": w["id"]})
    return list(out.values())


if __name__ == "__main__":
    for k in (sys.argv[1:] or AREAS):
        pts = points(k)
        print(k, len(pts), "points,", sum(1 for p in pts if not p["ways"]), "without a road")
