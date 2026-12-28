"""Fetches real road geometry for the Stories drive simulations (phase 7) from the public OSRM demo
server (OpenStreetMap data, ODbL) and writes small route fixtures with Apple-style instruction text.
Run rarely: a handful of requests. Responses are cached in tools/stories/.cache.

    python3 tools/stories/fetch_drives.py
"""
import hashlib, json, math, os, pathlib, time, urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[2]
OUT = ROOT / "NavCore" / "Tests" / "NavCoreTests" / "Fixtures" / "drives"
CACHE = pathlib.Path(__file__).resolve().parent / ".cache"
UA = "CorpseGPS-stories/1.0 (+https://github.com/aidenprograms/freeman-nav)"

# name: [(lat, lon), ...] waypoints. Each is driven both ways by the tests.
DRIVES = {
    "cambridge-wellesley-pike": [(42.3736, -71.1190), (42.3550, -71.1650), (42.2964, -71.2929)],
    "cambridge-wellesley-commave": [(42.3736, -71.1190), (42.3370, -71.1675), (42.3330, -71.2100), (42.2964, -71.2929)],
    "boston-loop": [(42.3500, -71.0770), (42.3647, -71.0542), (42.3378, -71.0124), (42.3467, -71.0972), (42.3505, -71.0760)],
    "mtcarmel-princeton": [(38.4106, -87.7614), (38.3553, -87.5676)],
    "mtcarmel-evansville": [(38.4106, -87.7614), (38.3553, -87.5676), (37.9747, -87.5558)],
    "mtcarmel-evansville-il1": [(38.4106, -87.7614), (38.2500, -87.9960), (37.9747, -87.5558)],
    "boston-worcester-pike": [(42.3500, -71.0770), (42.2626, -71.8023)],
    "rural-illinois": [(40.4164, -91.1363), (40.4592, -90.6718)],   # Carthage to Macomb: outside every story region
    "evansville-city": [(37.9747, -87.5711), (37.9928, -87.5622), (37.9910, -87.5050), (37.9737, -87.5679)],
}

def get(url):
    CACHE.mkdir(exist_ok=True)
    f = CACHE / ("osrm-" + hashlib.sha1(url.encode()).hexdigest() + ".json")
    if f.exists():
        return json.loads(f.read_text())
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as r:
        d = json.loads(r.read())
    f.write_text(json.dumps(d))
    time.sleep(1.5)   # be gentle with the demo server
    return d

COMPASS = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
ORD = {1: "1st", 2: "2nd", 3: "3rd"}

def road(step):
    name, ref = step.get("name") or "", step.get("ref") or ""
    if ref and (not name or name.replace(" ", "") == ref.replace(" ", "")):
        name = ref.split(";")[0]
    return name.replace("I 9", "I-9").replace("I 6", "I-6").replace("I 2", "I-2").replace("US 4", "US-4").strip()

def side(mod):
    return "left" if "left" in mod else "right" if "right" in mod else ""

def text(step, first, last):
    m = step["maneuver"]; typ = m["type"]; mod = m.get("modifier", ""); name = road(step)
    onto = f" onto {name}" if name else ""
    if first or typ == "depart":
        return f"Head {COMPASS[int(((m.get('bearing_after', 0) + 22.5) % 360) // 45)]}" + (f" on {name}" if name else "")
    if last or typ == "arrive":
        s = side(mod)
        return f"The destination is on your {s}" if s else "Arrive at the destination"
    if typ == "off ramp":
        exits = step.get("exits")
        toward = step.get("destinations", "")
        tw = f" toward {toward.split(':')[-1].split(',')[0].strip()}" if toward else ""
        return f"Take exit {exits.split(';')[0]}{tw}" if exits else f"Take the {side(mod) or 'right'} exit{tw}"
    if typ == "on ramp":
        s = side(mod)
        return f"Take the ramp on the {s}{onto}" if s else f"Take the ramp{onto}"
    if typ == "merge":
        return f"Merge{onto}" if name else "Merge"
    if typ == "fork":
        s = side(mod)
        return f"Keep {s} at the fork" if s else f"Continue{onto}"
    if typ in ("roundabout", "rotary", "roundabout turn", "exit roundabout", "exit rotary"):
        n = m.get("exit", 1)
        return f"At the roundabout, take the {ORD.get(n, f'{n}th')} exit{onto}"
    if "uturn" in mod:
        return "Make a U-turn"
    if mod.startswith("slight"):
        return f"Bear {side(mod)}{onto}"
    if mod.startswith("sharp"):
        return f"Make a sharp {side(mod)}{onto}"
    if mod in ("left", "right") and typ != "new name":
        return f"Turn {mod}{onto}"
    if typ in ("continue", "new name") and mod in ("left", "right"):
        return f"Turn {mod}{onto}"
    return f"Continue{onto}" if name else "Continue"

def main():
    OUT.mkdir(parents=True, exist_ok=True)
    both = {}
    for name, pts in DRIVES.items():
        both[name] = pts
        if name not in ("boston-loop", "evansville-city"):
            both[name + "-back"] = list(reversed(pts))
        else:
            both[name + "-back"] = [pts[0]] + list(reversed(pts[1:-1])) + [pts[-1]]
    for name, pts in both.items():
        coords = ";".join(f"{lon},{lat}" for lat, lon in pts)
        d = get(f"https://router.project-osrm.org/route/v1/driving/{coords}?overview=false&geometries=geojson&steps=true")
        if d.get("code") != "Ok":
            raise SystemExit(f"{name}: {d.get('code')} {d.get('message')}")
        r = d["routes"][0]
        steps = [s for leg in r["legs"] for s in leg["steps"]]
        # Waypoints in the middle make extra arrive/depart pairs: drop them, keeping the geometry.
        merged = []
        for i, s in enumerate(steps):
            mid = 0 < i < len(steps) - 1
            if mid and s["maneuver"]["type"] in ("arrive", "depart"):
                if merged:
                    merged[-1]["geometry"]["coordinates"] += s["geometry"]["coordinates"][1:]
                continue
            merged.append(s)
        out = []
        for i, s in enumerate(merged):
            out.append({"text": text(s, i == 0, i == len(merged) - 1),
                        "coords": [[round(c[1], 6), round(c[0], 6)] for c in s["geometry"]["coordinates"]]})
        doc = {"name": name, "source": "Route geometry © OpenStreetMap contributors (ODbL), routed by OSRM",
               "seconds": round(r["duration"]), "meters": round(r["distance"]), "steps": out}
        (OUT / f"{name}.json").write_text(json.dumps(doc, separators=(",", ":")))
        print(f"{name}: {r['distance']/1000:.1f} km, {r['duration']/60:.0f} min, {len(out)} steps")

if __name__ == "__main__":
    main()
