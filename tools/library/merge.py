#!/usr/bin/env python3
"""Joins our checked stories (stories/dist) and the Wikipedia library (branch story-library) into what the app downloads.

  merge.py OUT DIST [LIBRARY]     copies the region files and writes one manifest.json

Every story is checked again here: a source, an attribution, no word that sounds like a direction, no id twice."""
import datetime, glob, json, os, re, shutil, sys

BAD = re.compile(r"\b(left|rights?|turn|turns|turned|turning|exit|exits|exited|exiting|merge|merges|merged|merging|mergers?|ahead)\b", re.I)


def check(region, seen):
    assert "CC BY-SA" in region["license"], region["region"]
    good = []
    for s in region["stories"]:
        lines = s["long"] + s["short"] + ([s["joke"]] if s.get("joke") else []) + list((s.get("links") or {}).values())
        why = None
        if s["id"] in seen: why = "id used twice"
        elif s["kind"] in ("story", "crossing") and not all(x.get("url", "").startswith("http") and x.get("license") for x in s["sources"] or [{}]): why = "no source"
        elif s["mode"] != "rail" and any(BAD.search(l) for l in lines): why = "direction word"
        elif not s["long"] or not s["short"]: why = "empty"
        if why:
            if not region["region"].startswith("lib-"): sys.exit(f"{s['id']}: {why}")
            print(f"dropped {s['id']}: {why}"); continue
        seen.add(s["id"]); good.append(s)
    region["stories"] = good
    return region


def main():
    out, dist = sys.argv[1:3]; library = sys.argv[3] if len(sys.argv) > 3 else None
    os.makedirs(out, exist_ok=True)
    regions, seen, n = [], set(), 0
    files = sorted(glob.glob(os.path.join(dist, "*.json"))) + (sorted(glob.glob(os.path.join(library, "lib-*.json"))) if library else [])
    for f in files:
        d = json.load(open(f, encoding="utf-8"))
        if "stories" not in d: continue
        assert re.fullmatch(r"[a-z0-9._-]{1,60}", d["region"]) and d["region"] + ".json" == os.path.basename(f), f
        d = check(d, seen)
        if not d["stories"]: continue
        json.dump(d, open(os.path.join(out, os.path.basename(f)), "w", encoding="utf-8"), separators=(",", ":"), ensure_ascii=False)
        regions.append({"id": d["region"], "name": d.get("name", d["region"]), "bbox": d["bbox"], "stories": len(d["stories"]), "built": d["built"]})
        n += len(d["stories"])
    known = json.load(open(os.path.join(dist, "manifest.json")))
    names = {r["id"]: r["name"] for r in known["regions"]}
    for r in regions: r["name"] = names.get(r["id"], r["name"])
    json.dump({"v": 1, "built": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "regions": regions},
              open(os.path.join(out, "manifest.json"), "w"), separators=(",", ":"))
    print(f"{len(regions)} regions, {n} stories")


if __name__ == "__main__":
    main()
