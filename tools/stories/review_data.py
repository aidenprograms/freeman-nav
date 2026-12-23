"""Writes the data files for the story review page: stories.json (every published story with both
versions, sources and how often it played in the simulated drives) and roads.json (the drive routes,
thinned, to draw under each area's map). Usage: python3 tools/stories/review_data.py OUT_DIR"""
import json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
DIST = ROOT / "stories" / "dist"
DRIVES = ROOT / "NavCore" / "Tests" / "NavCoreTests" / "Fixtures" / "drives"
out = pathlib.Path(sys.argv[1]); out.mkdir(parents=True, exist_ok=True)

played = {}
report = (ROOT / "stories" / "drive-report.md").read_text()
for line in report.split("## What played")[1].splitlines():
    if line.startswith("- **"):
        for sid in set(re.findall(r"([a-z0-9-]+) \((?:long|short)\)", line)):
            played[sid] = played.get(sid, 0) + 1

man = json.loads((DIST / "manifest.json").read_text())
areas, stories = [], []
for r in man["regions"]:
    areas.append({"id": r["id"], "name": r["name"]})
    for s in json.loads((DIST / f"{r['id']}.json").read_text())["stories"]:
        stories.append({"id": s["id"], "region": r["id"], "kind": s["kind"], "title": s["title"], "lat": s["lat"], "lon": s["lon"],
                        "radius": s["radius"], "category": s["category"], "long": " ".join(s["long"]), "short": " ".join(s["short"]),
                        "sources": [{"t": x["title"], "u": x["url"], "l": x["license"]} for x in s["sources"]],
                        "quality": s.get("quality", 0.5), "visible": s.get("visible", False), "months": s.get("months"),
                        "links": s.get("links"), "mode": s.get("mode", "any"), "review": s["review"],
                        "played": played.get(s["id"], 0)})

def thin(pts, step):
    keep = pts[::step]
    if keep[-1] != pts[-1]: keep.append(pts[-1])
    return [[round(a, 4), round(b, 4)] for a, b in keep]

roads = []
for f in sorted(DRIVES.glob("*.json")):
    if f.stem.endswith("-back"): continue
    d = json.loads(f.read_text())
    pts = [c for st in d["steps"] for c in st["coords"]]
    roads.append({"name": f.stem, "pts": thin(pts, max(1, len(pts) // 400))})

(out / "stories.json").write_text(json.dumps({"areas": areas, "stories": stories}, separators=(",", ":")))
(out / "roads.json").write_text(json.dumps(roads, separators=(",", ":")))
print(len(stories), "stories,", len(roads), "roads,", sum(1 for s in stories if s["played"]), "played in a drive")
