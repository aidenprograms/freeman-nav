#!/usr/bin/env python3
"""Write the two recording lists, both with the columns key,text,file (file = WAV name to record it as).

voice/phrases_priority.csv: every fixed phrase in NavCore's PhraseBank.

voice/streets.csv: every street name and road ref inside the config/regions.yaml
circles, most important roads first (motorway, trunk, primary, secondary, tertiary, then the rest) and,
within a class, nearest to a region center first.

Also refreshes the expected text of the fixed phrases inside voice/qa.html.

Needs swiftc, PyYAML and data/out/roads.sqlite:
  gh release download roads-latest -p roads.sqlite -D data/out
"""
import csv
import json
import math
import pathlib
import re
import sqlite3
import subprocess
import sys
import tempfile

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
CLASSES = ["motorway", "trunk", "primary", "secondary", "tertiary"]


def distance_km(lat1, lon1, lat2, lon2):
    p1, p2 = math.radians(lat1), math.radians(lat2)
    h = math.sin((p2 - p1) / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(math.radians(lon2 - lon1) / 2) ** 2
    return 2 * 6371.0088 * math.asin(min(1.0, math.sqrt(h)))


def priority(highway: str) -> int:
    base = highway.removesuffix("_link")
    return CLASSES.index(base) + 1 if base in CLASSES else len(CLASSES) + 1


def roads_in_regions(db: sqlite3.Connection, regions: list[dict]) -> dict[str, tuple[int, float]]:
    """Raw name or ref -> its best (priority, km to the nearest region center)."""
    best: dict[str, tuple[int, float]] = {}
    for g in regions:
        dlat = g["radius_km"] / 111.195
        dlon = dlat / math.cos(math.radians(g["lat"]))
        rows = db.execute(
            """SELECT s.name, s.ref, s.highway, (s.lat1 + s.lat2) / 2, (s.lon1 + s.lon2) / 2
               FROM segments_rtree r JOIN segments s ON s.id = r.id
               WHERE r.max_lat >= ? AND r.min_lat <= ? AND r.max_lon >= ? AND r.min_lon <= ?
                 AND (s.name IS NOT NULL OR s.ref IS NOT NULL)""",
            (g["lat"] - dlat, g["lat"] + dlat, g["lon"] - dlon, g["lon"] + dlon))
        for name, ref, highway, lat, lon in rows:
            km = distance_km(g["lat"], g["lon"], lat, lon)
            if km > g["radius_km"]:
                continue
            rank = (priority(highway), km)
            for raw in [name, *(ref or "").split(";")]:
                raw = " ".join((raw or "").split())
                if raw and rank < best.get(raw, (99, 0.0)):
                    best[raw] = rank
    return best


def street_rows(best: dict[str, tuple[int, float]], normalize) -> list[tuple[str, str, int]]:
    """Merge raw names that share a key ("Mass Ave", "Massachusetts Avenue") and sort by importance."""
    raws = list(best)
    merged: dict[str, tuple[tuple[int, float], str]] = {}
    for raw, result in zip(raws, normalize(raws), strict=True):
        if result and (result[0] not in merged or best[raw] < merged[result[0]][0]):
            merged[result[0]] = (best[raw], result[1])
    ordered = sorted(merged.items(), key=lambda kv: (kv[1][0], kv[0]))
    return [(key, text, rank[0]) for key, (rank, text) in ordered]


def with_directions(rows: list[tuple[str, str, int]]) -> list[tuple[str, str, int]]:
    """Add "Interstate 93 North" and so on after each route number: Apple's directions include the
    direction, OSM's route numbers don't. One- and two-digit Interstates and US routes run north/south
    if odd and east/west if even; other routes don't follow that rule, so they get all four."""
    out: dict[str, tuple[str, str, int]] = {}
    for key, text, rank in rows:
        out.setdefault(key, (key, text, rank))
        m = re.fullmatch(r"street:(interstate|u\.s\.|route) (\d+)([a-z]?)", key)
        if not m:
            continue
        directions = ["north", "south", "east", "west"]
        if m[1] != "route" and len(m[2]) <= 2:
            directions = directions[:2] if int(m[2]) % 2 else directions[2:]
        for d in directions:
            out.setdefault(f"{key} {d}", (f"{key} {d}", f"{text} {d.capitalize()}", rank))
    return list(out.values())


def phrase_wav(key: str) -> str:
    return re.sub(r"[^A-Za-z0-9._]", "_", key) + ".wav"


def wav_names(rows: list[tuple[str, str, int]]) -> list[tuple[str, str, str]]:
    """Names come from the street, not its position, so they survive a re-export."""
    used: set[str] = set()
    out = []
    for key, text, _ in rows:
        slug = re.sub(r"[^a-z0-9]+", "_", key.removeprefix("street:")).strip("_") or "name"
        name, n = f"street_{slug}.wav", 2
        while name in used:
            name, n = f"street_{slug}_{n}.wav", n + 1
        used.add(name)
        out.append((key, text, name))
    return out


def update_qa(page: pathlib.Path, fixed: list[tuple[str, str]]) -> None:
    html = page.read_text()
    new, n = re.subn(r"(/\*PHRASES\*/).*?(/\*END\*/)", lambda m: m[1] + json.dumps(dict(fixed)) + m[2], html, flags=re.S)
    if n != 1:
        raise SystemExit("voice/qa.html has no phrase block")
    page.write_text(new)


def main() -> None:
    regions = yaml.safe_load((ROOT / "config" / "regions.yaml").read_text())["regions"]
    with tempfile.TemporaryDirectory() as tmp:
        tool = pathlib.Path(tmp) / "phrase_tool"
        sources = [ROOT / "scripts" / "phrase_tool" / "main.swift", *sorted((ROOT / "NavCore" / "Sources").rglob("*.swift"))]
        subprocess.run(["swiftc", "-O", "-o", str(tool), *map(str, sources)], check=True)

        def run(mode: str, lines: list[str] = ()) -> list[list[str]]:
            r = subprocess.run([str(tool), mode], input="".join(f"{x}\n" for x in lines), capture_output=True, text=True, check=True)
            return [x.split("\t") if x else [] for x in r.stdout.split("\n")[:-1]]

        fixed = [(k, t) for k, t in run("fixed")]
        db = sqlite3.connect(f"file:{ROOT / 'data' / 'out' / 'roads.sqlite'}?mode=ro", uri=True)
        streets = with_directions(street_rows(roads_in_regions(db, regions), lambda raws: run("streets", raws)))

    for name, rows in (("phrases_priority.csv", [(k, t, phrase_wav(k)) for k, t in fixed]), ("streets.csv", wav_names(streets))):
        with open(ROOT / "voice" / name, "w", newline="") as f:
            w = csv.writer(f, lineterminator="\n")
            w.writerow(["key", "text", "file"])
            w.writerows(rows)
    update_qa(ROOT / "voice" / "qa.html", fixed)
    counts = [sum(1 for s in streets if s[2] == p) for p in range(1, 7)]
    print(f"{len(fixed)} fixed phrases; {len(streets)} streets and refs; motorway, trunk, primary, secondary, tertiary, rest: {counts}")


if __name__ == "__main__":
    sys.exit(main())
