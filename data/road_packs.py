#!/usr/bin/env python3
"""Build the road-data release: a highways-only base for every state plus one full-detail pack per state.

  road_packs.py state STATE input.osm.pbf OUTDIR   -> OUTDIR/STATE.sqlite (the pack) + OUTDIR/STATE-base.sqlite
  road_packs.py release INDIR OUTDIR               -> OUTDIR/<id>-<sha>.sqlite for every file + roads-index.json

Compact format, schema_version 2 (read by ios/App/Roads/CompactRoadSource.swift; bump on change):

  meta(key, value)
  attrs(id, highway, oneway, name, ref, maxspeed_fwd_mph, maxspeed_bwd_mph)   each combination once
  pieces(id, way_id, seq, attr_id, shape, turn_lanes_fwd, turn_lanes_bwd)
  pieces_rtree USING rtree(id, min_lat, max_lat, min_lon, max_lon)

A piece is up to 32 consecutive segments of one OSM way; `seq` is its first segment's number in the way.
`shape` holds the piece's node ids, then latitudes, then longitudes (1e-7 degrees), each run as
zigzag-delta LEB128 varints starting from zero. turn_lanes_fwd applies to the piece's last segment and
turn_lanes_bwd to its first. Everything else means what it does in build_roads.py: forward = node order,
oneway roads are forward-only, speeds are mph.

The app identifies a segment by (way_id, seq), so the same road in two files is recognizably the same.
"""
from __future__ import annotations

import datetime as dt
import hashlib
import itertools
import json
import pathlib
import shutil
import sqlite3
import sys

import osmium
import yaml

import build_roads

ROOT = pathlib.Path(__file__).resolve().parent.parent
CONFIG = yaml.safe_load((ROOT / "config" / "road_packs.yaml").read_text())
STATES: dict[str, str] = CONFIG["states"]
IN = ",".join(f"'{c}'" for c in CONFIG["base_classes"])
SCHEMA_VERSION = 2
MB = 1024 ** 2
FILE_LIMIT = 2 * 1024 ** 3   # GitHub: each release file must be under 2 GiB
PIECE_SEGMENTS = 32   # long ways are cut up so one R-tree box never covers miles of road

COMPACT_SCHEMA = """
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE attrs(id INTEGER PRIMARY KEY, highway TEXT, oneway INTEGER, name TEXT, ref TEXT,
                   maxspeed_fwd_mph REAL, maxspeed_bwd_mph REAL);
CREATE TABLE pieces(id INTEGER PRIMARY KEY, way_id INTEGER, seq INTEGER, attr_id INTEGER, shape BLOB,
                    turn_lanes_fwd TEXT, turn_lanes_bwd TEXT);
CREATE VIRTUAL TABLE pieces_rtree USING rtree(id, min_lat, max_lat, min_lon, max_lon);
"""
# One segment, in build_roads.py's columns (without its row id).
SEG_COLS = ("way_id,seq,start_node,end_node,lat1,lon1,lat2,lon2,highway,oneway,name,ref,"
            "maxspeed_fwd_mph,maxspeed_bwd_mph,turn_lanes_fwd,turn_lanes_bwd")


# MARK: the plain format, used while building

def new_plain(path: pathlib.Path) -> sqlite3.Connection:
    path.unlink(missing_ok=True)
    db = sqlite3.connect(path)
    db.executescript("PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF;" + build_roads.SCHEMA)
    return db


def finish(db: sqlite3.Connection) -> None:
    db.commit()
    db.execute("VACUUM")
    db.close()


def read_state(pbf: pathlib.Path, out: pathlib.Path) -> None:
    """Every drivable road, through the production handler. Filtering in C++ only adds speed."""
    db = new_plain(out)
    h = build_roads.Handler(db, build_roads.RegionFilter({}))
    ways = (osmium.FileProcessor(str(pbf), osmium.osm.NODE | osmium.osm.WAY).with_locations("flex_mem")
            .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
            .with_filter(osmium.filter.KeyFilter("highway")))
    for w in ways:
        h.way(w)
    h.flush()
    finish(db)


def copy_highways(db: sqlite3.Connection, source: pathlib.Path) -> int:
    """Append base-class segments from another plain database, adding each OSM way only once
    (ways that cross a state line are in both states' extracts)."""
    db.execute("CREATE TEMP TABLE IF NOT EXISTS seen(way_id INTEGER PRIMARY KEY)")
    db.commit()
    db.execute("ATTACH ? AS src", (str(source),))
    last = db.execute("SELECT COALESCE(MAX(id), 0) FROM main.segments").fetchone()[0]
    added = db.execute(
        f"""INSERT INTO main.segments({SEG_COLS}) SELECT {SEG_COLS} FROM src.segments
            WHERE highway IN ({IN}) AND way_id NOT IN (SELECT way_id FROM seen) ORDER BY id""").rowcount
    db.execute("INSERT OR IGNORE INTO seen SELECT DISTINCT way_id FROM main.segments WHERE id > ?", (last,))
    db.commit()
    db.execute("DETACH src")
    return added


# MARK: the compact format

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


def pack_shape(nodes: list[int], lats: list[float], lons: list[float]) -> bytes:
    out = bytearray()
    for run in (nodes, [round(v * 1e7) for v in lats], [round(v * 1e7) for v in lons]):
        pack_ints(run, out)
    return bytes(out)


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


def compact(source: pathlib.Path, out: pathlib.Path) -> None:
    out.unlink(missing_ok=True)
    src = sqlite3.connect(source)
    db = sqlite3.connect(out)
    db.executescript("PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF;" + COMPACT_SCHEMA)
    attrs: dict[tuple, int] = {}
    pieces, boxes, next_id, total = [], [], 1, 0

    def flush() -> None:
        db.executemany("INSERT INTO pieces VALUES (?,?,?,?,?,?,?)", pieces)
        db.executemany("INSERT INTO pieces_rtree VALUES (?,?,?,?,?)", boxes)
        pieces.clear()
        boxes.clear()

    rows = src.execute(f"SELECT {SEG_COLS} FROM segments ORDER BY id")
    for way_id, group in itertools.groupby(rows, key=lambda r: r[0]):
        segs = list(group)
        total += len(segs)
        for i in range(0, len(segs), PIECE_SEGMENTS):
            part = segs[i:i + PIECE_SEGMENTS]
            nodes = [part[0][2]] + [r[3] for r in part]
            lats = [part[0][4]] + [r[6] for r in part]
            lons = [part[0][5]] + [r[7] for r in part]
            attr = attrs.setdefault(part[0][8:14], len(attrs) + 1)
            pieces.append((next_id, way_id, part[0][1], attr, pack_shape(nodes, lats, lons), part[-1][14], part[0][15]))
            boxes.append((next_id, min(lats), max(lats), min(lons), max(lons)))
            next_id += 1
        if len(pieces) >= 50_000:
            flush()
    flush()
    db.executemany("INSERT INTO attrs VALUES (?,?,?,?,?,?,?)", ((i, *a) for a, i in attrs.items()))
    db.executemany("INSERT INTO meta VALUES (?,?)", {
        "schema_version": str(SCHEMA_VERSION), "segments": str(total),
        "built_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "attribution": "© OpenStreetMap contributors, ODbL"}.items())
    finish(db)
    src.close()


def decode(rows):
    """Segments (SEG_COLS) from rows of way_id, seq, shape, the attrs columns, turn_lanes_fwd, turn_lanes_bwd."""
    for way_id, seq, shape, *attrs, fwd, bwd in rows:
        v = unpack_ints(shape)
        n = len(v) // 3
        for i in range(n - 1):
            yield (way_id, seq + i, v[i], v[i + 1], v[n + i] / 1e7, v[2 * n + i] / 1e7, v[n + i + 1] / 1e7, v[2 * n + i + 1] / 1e7,
                   *attrs, fwd if i == n - 2 else None, bwd if i == 0 else None)


PIECE_COLS = ("p.way_id, p.seq, p.shape, a.highway, a.oneway, a.name, a.ref, a.maxspeed_fwd_mph, a.maxspeed_bwd_mph, "
              "p.turn_lanes_fwd, p.turn_lanes_bwd")
# The app's query (CompactRoadSource.swift); parameters: south, north, west, east.
NEARBY_SQL = f"""SELECT {PIECE_COLS} FROM pieces_rtree r JOIN pieces p ON p.id = r.id JOIN attrs a ON a.id = p.attr_id
                 WHERE r.max_lat >= ? AND r.min_lat <= ? AND r.max_lon >= ? AND r.min_lon <= ?"""


def verify_lossless(source: pathlib.Path, compacted: pathlib.Path) -> None:
    src, small = sqlite3.connect(source), sqlite3.connect(compacted)
    rows = src.execute(f"SELECT {SEG_COLS} FROM segments ORDER BY id")
    pieces = small.execute(f"SELECT {PIECE_COLS} FROM pieces p JOIN attrs a ON a.id = p.attr_id ORDER BY p.id")
    for n, (a, b) in enumerate(itertools.zip_longest(rows, decode(pieces)), 1):
        if a != b:
            raise SystemExit(f"compact format lost data at segment {n}: {a} != {b}")
    if small.execute("SELECT (SELECT COUNT(*) FROM pieces) = (SELECT COUNT(*) FROM pieces_rtree)").fetchone() != (1,):
        raise SystemExit("compact format lost index entries")
    src.close()
    small.close()


# MARK: commands

def build_state(state: str, pbf: pathlib.Path, out: pathlib.Path) -> None:
    out.mkdir(parents=True, exist_ok=True)
    plain = out / "plain.tmp"
    read_state(pbf, plain)
    compact(plain, out / f"{state}.sqlite")
    verify_lossless(plain, out / f"{state}.sqlite")
    base = new_plain(out / f"{state}-base.sqlite")
    copy_highways(base, plain)
    finish(base)
    plain.unlink()


def build_release(folder: pathlib.Path, out: pathlib.Path, states: dict[str, str] = STATES) -> dict:
    """Combine the base, check the sizes, and name every file by its content so the index can switch
    phones to a new set all at once. The index is the only file whose name stays the same."""
    missing = [s for s in states if not (folder / f"{s}.sqlite").exists() or not (folder / f"{s}-base.sqlite").exists()]
    if missing:
        raise SystemExit("Missing states: " + ", ".join(missing))
    out.mkdir(parents=True, exist_ok=True)
    plain = folder / "base-plain.tmp"
    db = new_plain(plain)
    for s in states:
        copy_highways(db, folder / f"{s}-base.sqlite")
    finish(db)
    compact(plain, folder / "base.sqlite")
    verify_lossless(plain, folder / "base.sqlite")
    plain.unlink()

    files = []
    for key, name in {"base": "Highways, all states", **states}.items():
        src = folder / f"{key}.sqlite"
        size = src.stat().st_size
        if size >= FILE_LIMIT or (key == "base" and size > CONFIG["max_base_mb"] * MB):
            raise SystemExit(f"{key} is too big: {size / MB:,.0f} MB")
        with open(src, "rb") as f:
            sha = hashlib.file_digest(f, "sha256").hexdigest()
        con = sqlite3.connect(src)
        meta = dict(con.execute("SELECT key, value FROM meta"))
        con.close()
        file = f"{key}-{sha[:12]}.sqlite"
        shutil.move(src, out / file)
        files.append({"id": key, "name": name, "file": file, "bytes": size, "sha256": sha,
                      "built_at": meta["built_at"], "segments": int(meta["segments"])})
    index = {"schema_version": SCHEMA_VERSION, "files": files}
    (out / "roads-index.json").write_text(json.dumps(index, indent=1) + "\n")
    return index


def main() -> int:
    if len(sys.argv) == 5 and sys.argv[1] == "state" and sys.argv[2] in STATES:
        build_state(sys.argv[2], pathlib.Path(sys.argv[3]), pathlib.Path(sys.argv[4]))
        return 0
    if len(sys.argv) == 4 and sys.argv[1] == "release":
        index = build_release(pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]))
        print("| File | Segments | MB |\n|---|---:|---:|")
        for f in index["files"]:
            print(f"| {f['name']} | {f['segments']:,} | {f['bytes'] / MB:,.1f} |")
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
