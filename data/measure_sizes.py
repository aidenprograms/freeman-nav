#!/usr/bin/env python3
"""Dry run: how big would per-state road packs and a combined highways-only base be, in today's format
and in a compact draft format?

Publishes nothing. Used by .github/workflows/measure-road-sizes.yml.

  measure_sizes.py state STATE input.osm.pbf OUTDIR   -> OUTDIR/STATE.json + OUTDIR/STATE-base.sqlite
  measure_sizes.py summary DIR STATE [STATE ...]      -> markdown size table on stdout
"""
from __future__ import annotations

import itertools
import json
import pathlib
import sqlite3
import sys
import zlib

import osmium

import build_roads

BASE_CLASSES = ("motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link")
IN = ",".join(f"'{c}'" for c in BASE_CLASSES)
COLS = ("way_id,seq,start_node,end_node,lat1,lon1,lat2,lon2,highway,oneway,name,ref,"
        "maxspeed_fwd_mph,maxspeed_bwd_mph,turn_lanes_fwd,turn_lanes_bwd")
LIMIT = 2 * 1024 ** 3   # GitHub: each release file must be under 2 GiB
MB = 1024 ** 2
FIRST_DOWNLOAD_CAP = 500 * MB
PIECE_SEGMENTS = 32   # long ways are cut up so one R-tree box never covers miles of road

# Draft compact format. Consecutive segments of a way become one "piece":
#   attrs   the combination of road type, name, ref and limits, stored once however many roads share it
#   shape   node ids, then lat, then lon (1e-7 degrees, OSM's own precision), as zigzag-delta varints
#   lanes   turn_lanes_fwd belongs to the piece's last segment, turn_lanes_bwd to its first
COMPACT_SCHEMA = """
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE attrs(id INTEGER PRIMARY KEY, highway TEXT, oneway INTEGER, name TEXT, ref TEXT,
                   maxspeed_fwd_mph REAL, maxspeed_bwd_mph REAL);
CREATE TABLE pieces(id INTEGER PRIMARY KEY, way_id INTEGER, attr_id INTEGER, shape BLOB,
                    turn_lanes_fwd TEXT, turn_lanes_bwd TEXT);
CREATE VIRTUAL TABLE pieces_rtree USING rtree(id, min_lat, max_lat, min_lon, max_lon);
"""
SEG_COLS = ("way_id,start_node,end_node,lat1,lon1,lat2,lon2,highway,oneway,name,ref,"
            "maxspeed_fwd_mph,maxspeed_bwd_mph,turn_lanes_fwd,turn_lanes_bwd")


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


def pack_ints(values: list[int], out: bytearray) -> None:
    prev = 0
    for v in values:
        d = v - prev
        prev = v
        z = d * 2 if d >= 0 else -d * 2 - 1
        while z > 127:
            out.append(z & 127 | 128)
            z >>= 7
        out.append(z)


def unpack_ints(blob: bytes) -> list[int]:
    """Undoes three equal-length pack_ints runs (deltas restart at zero for each run)."""
    raw, z, shift = [], 0, 0
    for b in blob:
        z |= (b & 127) << shift
        if b & 128:
            shift += 7
        else:
            raw.append(z >> 1 if z & 1 == 0 else -(z + 1 >> 1))
            z = shift = 0
    n = len(raw) // 3
    return [v for k in range(3) for v in itertools.accumulate(raw[k * n:(k + 1) * n])]


def compact(source: pathlib.Path, out: pathlib.Path, where: str = "1") -> int:
    """Write the segments of a today's-format database in the compact format; returns the file size."""
    out.unlink(missing_ok=True)
    src = sqlite3.connect(source)
    db = sqlite3.connect(out)
    db.executescript("PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF;" + COMPACT_SCHEMA)
    attrs: dict[tuple, int] = {}
    pieces, boxes, next_id = [], [], 1

    def flush() -> None:
        db.executemany("INSERT INTO pieces VALUES (?,?,?,?,?,?)", pieces)
        db.executemany("INSERT INTO pieces_rtree VALUES (?,?,?,?,?)", boxes)
        pieces.clear()
        boxes.clear()

    rows = src.execute(f"SELECT {SEG_COLS} FROM segments WHERE {where} ORDER BY id")
    for way_id, group in itertools.groupby(rows, key=lambda r: r[0]):
        segs = list(group)
        for i in range(0, len(segs), PIECE_SEGMENTS):
            part = segs[i:i + PIECE_SEGMENTS]
            nodes = [part[0][1]] + [r[2] for r in part]
            lats = [part[0][3]] + [r[5] for r in part]
            lons = [part[0][4]] + [r[6] for r in part]
            shape = bytearray()
            pack_ints(nodes, shape)
            pack_ints([round(v * 1e7) for v in lats], shape)
            pack_ints([round(v * 1e7) for v in lons], shape)
            attr = attrs.setdefault(part[0][7:13], len(attrs) + 1)
            pieces.append((next_id, way_id, attr, bytes(shape), part[-1][13], part[0][14]))
            boxes.append((next_id, min(lats), max(lats), min(lons), max(lons)))
            next_id += 1
        if len(pieces) >= 50_000:
            flush()
    flush()
    db.executemany("INSERT INTO attrs VALUES (?,?,?,?,?,?,?)", ((i, *a) for a, i in attrs.items()))
    finish(db)
    src.close()
    return out.stat().st_size


def compact_rows(path: pathlib.Path):
    """Decode a compact database back into SEG_COLS rows, in the original order."""
    db = sqlite3.connect(path)
    attrs = {r[0]: r[1:] for r in db.execute("SELECT * FROM attrs")}
    for way_id, attr, shape, fwd, bwd in db.execute(
            "SELECT way_id, attr_id, shape, turn_lanes_fwd, turn_lanes_bwd FROM pieces ORDER BY id"):
        v = unpack_ints(shape)
        n = len(v) // 3
        for i in range(n - 1):
            yield (way_id, v[i], v[i + 1], v[n + i] / 1e7, v[2 * n + i] / 1e7, v[n + i + 1] / 1e7, v[2 * n + i + 1] / 1e7,
                   *attrs[attr], fwd if i == n - 2 else None, bwd if i == 0 else None)
    db.close()


def verify_lossless(source: pathlib.Path, compacted: pathlib.Path, where: str = "1") -> None:
    src = sqlite3.connect(source)
    rows = src.execute(f"SELECT {SEG_COLS} FROM segments WHERE {where} ORDER BY id")
    for n, (a, b) in enumerate(itertools.zip_longest(rows, compact_rows(compacted)), 1):
        if a != b:
            raise SystemExit(f"compact format lost data at segment {n}: {a} != {b}")
    src.close()


def gzip_size(path: pathlib.Path) -> int:
    z, total = zlib.compressobj(6), 0
    with open(path, "rb") as f:
        while chunk := f.read(1 << 20):
            total += len(z.compress(chunk))
    return total + len(z.flush())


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

    small = out / f"{state}-compact.sqlite"
    compact_bytes = compact(pack, small)
    verify_lossless(pack, small)
    small.unlink()

    base = new_db(out / f"{state}-base.sqlite")
    base_segments = copy_highways(base, pack)
    finish(base)
    result = {"state": state, "pbf_bytes": pbf.stat().st_size, "pack_bytes": pack.stat().st_size,
              "pack_segments": h.seg_id, "compact_bytes": compact_bytes, "base_segments": base_segments,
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
    compact_rows_out = []
    for label, where in (("Base: motorway, trunk, primary", "1"),
                         ("Fallback: motorway and trunk only", "highway NOT LIKE 'primary%'")):
        small = folder / "combined-compact.sqlite"
        size = compact(path, small, where)
        verify_lossless(path, small, where)
        compact_rows_out.append(f"| {label} | {size / MB:,.0f} | {gzip_size(small) / MB:,.0f} "
                                f"| {'yes' if size <= FIRST_DOWNLOAD_CAP else '**NO**'} |")
    duplicates = sum(r["base_segments"] for r in found.values()) - total

    def fits(n: int) -> str:
        return "yes" if n < LIMIT else "**NO**"

    out = ["## Road data sizes (dry run, nothing published)", "",
           "| First download, compact format | Size (MB) | Gzipped (MB) | Within 500 MB cap |", "|---|---:|---:|---|",
           *compact_rows_out, "",
           "Every compact file was decoded again and matched today's data exactly.", "",
           "| File | Segments | Today's format (MB) | Compact (MB) | Under 2 GB |", "|---|---:|---:|---:|---|",
           f"| **Highways-only base, {len(found)} of {len(states)} areas** | {total:,} | {base_bytes / MB:,.0f} | see above | {fits(base_bytes)} |"]
    for r in sorted(found.values(), key=lambda r: -r["pack_bytes"]):
        out.append(f"| {r['state']} pack | {r['pack_segments']:,} | {r['pack_bytes'] / MB:,.0f} "
                   f"| {r['compact_bytes'] / MB:,.0f} | {fits(r['pack_bytes'])} |")
    out += [f"| All packs together | {sum(r['pack_segments'] for r in found.values()):,} "
            f"| {sum(r['pack_bytes'] for r in found.values()) / MB:,.0f} "
            f"| {sum(r['compact_bytes'] for r in found.values()) / MB:,.0f} | - |", "",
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
