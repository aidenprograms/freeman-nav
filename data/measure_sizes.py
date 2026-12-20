#!/usr/bin/env python3
"""Dry run: how big would per-state road packs and a combined highways-only base be?

Publishes nothing. Used by .github/workflows/measure-road-sizes.yml.

  measure_sizes.py state STATE input.osm.pbf OUTDIR   -> OUTDIR/STATE.json + OUTDIR/STATE-base.sqlite
  measure_sizes.py summary DIR STATE [STATE ...]      -> markdown size table on stdout
"""
from __future__ import annotations

import json
import pathlib
import sqlite3
import sys

import osmium

import build_roads

BASE_CLASSES = ("motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link")
IN = ",".join(f"'{c}'" for c in BASE_CLASSES)
COLS = ("way_id,seq,start_node,end_node,lat1,lon1,lat2,lon2,highway,oneway,name,ref,"
        "maxspeed_fwd_mph,maxspeed_bwd_mph,turn_lanes_fwd,turn_lanes_bwd")
LIMIT = 2 * 1024 ** 3   # GitHub: each release file must be under 2 GiB
MB = 1024 ** 2


def new_db(path: pathlib.Path) -> sqlite3.Connection:
    path.unlink(missing_ok=True)
    db = sqlite3.connect(path)
    db.executescript("PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF;" + build_roads.SCHEMA)
    db.execute("INSERT INTO meta VALUES ('schema_version', ?)", (str(build_roads.SCHEMA_VERSION),))
    return db


def copy_highways(db: sqlite3.Connection, source: pathlib.Path) -> int:
    """Append highway-class segments from another database, adding each OSM way only once
    (ways that cross a state line are in both states' extracts)."""
    db.execute("CREATE TEMP TABLE IF NOT EXISTS seen(way_id INTEGER PRIMARY KEY)")
    db.commit()
    db.execute("ATTACH ? AS src", (str(source),))
    last = db.execute("SELECT COALESCE(MAX(id), 0) FROM main.segments").fetchone()[0]
    added = db.execute(
        f"""INSERT INTO main.segments({COLS}) SELECT {COLS} FROM src.segments
            WHERE highway IN ({IN}) AND way_id NOT IN (SELECT way_id FROM seen) ORDER BY id""").rowcount
    db.execute("""INSERT INTO main.segments_rtree SELECT id, min(lat1,lat2), max(lat1,lat2), min(lon1,lon2), max(lon1,lon2)
                  FROM main.segments WHERE id > ?""", (last,))
    db.execute("INSERT OR IGNORE INTO seen SELECT DISTINCT way_id FROM main.segments WHERE id > ?", (last,))
    db.commit()
    db.execute("DETACH src")
    return added


def finish(db: sqlite3.Connection) -> None:
    db.commit()
    db.execute("VACUUM")
    db.close()


def measure_state(state: str, pbf: pathlib.Path, out: pathlib.Path) -> dict:
    out.mkdir(parents=True, exist_ok=True)
    pack = out / f"{state}-pack.sqlite"
    db = new_db(pack)
    # The production handler with no regions, i.e. every drivable road. Filtering in C++ only adds speed.
    h = build_roads.Handler(db, build_roads.RegionFilter({}))
    ways = (osmium.FileProcessor(str(pbf), osmium.osm.NODE | osmium.osm.WAY).with_locations("flex_mem")
            .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
            .with_filter(osmium.filter.KeyFilter("highway")))
    for w in ways:
        h.way(w)
    h.flush()
    finish(db)

    base = new_db(out / f"{state}-base.sqlite")
    base_segments = copy_highways(base, pack)
    finish(base)
    result = {"state": state, "pbf_bytes": pbf.stat().st_size, "pack_bytes": pack.stat().st_size,
              "pack_segments": h.seg_id, "base_segments": base_segments,
              "base_bytes": (out / f"{state}-base.sqlite").stat().st_size}
    (out / f"{state}.json").write_text(json.dumps(result))
    pack.unlink()
    return result


def summary(folder: pathlib.Path, states: list[str]) -> tuple[str, bool]:
    """Returns the markdown report and whether everything was measured and fits."""
    found = {s: json.loads((folder / f"{s}.json").read_text()) for s in states if (folder / f"{s}.json").exists()}
    missing = [s for s in states if s not in found]
    path = folder / "combined-base.sqlite"
    db = new_db(path)
    for s in found:
        copy_highways(db, folder / f"{s}-base.sqlite")
    classes = db.execute("SELECT highway, COUNT(*) FROM segments GROUP BY highway ORDER BY 2 DESC").fetchall()
    total = sum(n for _, n in classes)
    finish(db)
    base_bytes = path.stat().st_size
    duplicates = sum(r["base_segments"] for r in found.values()) - total

    def fits(n: int) -> str:
        return "yes" if n < LIMIT else "**NO**"

    out = ["## Road data sizes (dry run, nothing published)", "",
           "| File | Segments | Size (MB) | Under 2 GB |", "|---|---:|---:|---|",
           f"| **Highways-only base, {len(found)} of {len(states)} areas** | {total:,} | {base_bytes / MB:,.0f} | {fits(base_bytes)} |"]
    for r in sorted(found.values(), key=lambda r: -r["pack_bytes"]):
        out.append(f"| {r['state']} pack | {r['pack_segments']:,} | {r['pack_bytes'] / MB:,.0f} | {fits(r['pack_bytes'])} |")
    out += [f"| All packs together | {sum(r['pack_segments'] for r in found.values()):,} "
            f"| {sum(r['pack_bytes'] for r in found.values()) / MB:,.0f} | - |", "",
            "| State | Share of base before removing duplicates (MB) |", "|---|---:|"]
    out += [f"| {r['state']} | {r['base_bytes'] / MB:,.0f} |" for r in sorted(found.values(), key=lambda r: -r["base_bytes"])]
    out += ["", f"State-line duplicate segments removed from the base: {duplicates:,}", "",
            "Base segments by class: " + ", ".join(f"{c} {n:,}" for c, n in classes)]
    if missing:
        out += ["", f"**MISSING, so the base size above is too low:** {', '.join(missing)}"]
    ok = not missing and base_bytes < LIMIT and all(r["pack_bytes"] < LIMIT for r in found.values())
    return "\n".join(out), ok


def main() -> int:
    if len(sys.argv) == 5 and sys.argv[1] == "state":
        print(measure_state(sys.argv[2], pathlib.Path(sys.argv[3]), pathlib.Path(sys.argv[4])))
        return 0
    if len(sys.argv) >= 4 and sys.argv[1] == "summary":
        text, ok = summary(pathlib.Path(sys.argv[2]), sys.argv[3:])
        print(text)
        return 0 if ok else 1
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
