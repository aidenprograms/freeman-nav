#!/usr/bin/env python3
"""Build roads.sqlite (speed limits + lane arrows per road segment) from OSM extracts.

Schema contract with the app (ios/App/Roads/SQLiteRoadSource.swift) — bump SCHEMA_VERSION on change:

  meta(key TEXT PRIMARY KEY, value TEXT)
  segments(id INTEGER PRIMARY KEY, way_id INTEGER, seq INTEGER,
           start_node INTEGER, end_node INTEGER,
           lat1 REAL, lon1 REAL, lat2 REAL, lon2 REAL,
           highway TEXT, oneway INTEGER, name TEXT, ref TEXT,
           maxspeed_fwd_mph REAL, maxspeed_bwd_mph REAL,
           turn_lanes_fwd TEXT, turn_lanes_bwd TEXT)
  segments_rtree USING rtree(id, min_lat, max_lat, min_lon, max_lon)

Conventions (NavCore.RoadSegment relies on these):
  * "forward" = travelling from (lat1,lon1) to (lat2,lon2).
  * oneway=-1 ways are reversed, so every oneway segment is forward-only.
  * turn_lanes_fwd is set only on the LAST segment of a way (lanes apply where the way ends);
    turn_lanes_bwd only on the FIRST segment (where the way ends when driven backward).
  * Speeds are mph; bare OSM numbers are km/h and are converted.

Usage: build_roads.py [--config config/regions.yaml] [--out data/out/roads.sqlite] input.osm.pbf ...
"""
from __future__ import annotations

import argparse
import datetime as dt
import math
import pathlib
import re
import sqlite3
import sys

import osmium
import yaml

SCHEMA_VERSION = 1
ROOT = pathlib.Path(__file__).resolve().parent.parent

DRIVABLE = {
    "motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link",
    "secondary", "secondary_link", "tertiary", "tertiary_link", "unclassified",
    "residential", "living_street", "road",
}
NAMED_ONLY = {"service"}
ONEWAY_YES = {"yes", "true", "1"}
ONEWAY_REV = {"-1", "reverse"}


def parse_mph(raw: str | None) -> float | None:
    """'35 mph' -> 35.0; '50' -> 31.07 (km/h); 'signals'/'none'/'' -> None."""
    if not raw:
        return None
    s = raw.strip().lower()
    m = re.match(r"^(\d+(?:\.\d+)?)\s*(mph|knots|km/h|kmh|kph)?", s)
    if not m:
        return None
    n = float(m.group(1))
    if n <= 0:
        return None
    unit = m.group(2)
    if unit == "mph":
        return n
    if unit == "knots":
        return round(n * 1.15078, 2)
    return round(n / 1.609344, 2)


def haversine_km(lat1, lon1, lat2, lon2) -> float:
    r = 6371.0088
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = p2 - p1, math.radians(lon2 - lon1)
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(min(1.0, math.sqrt(h)))


class RegionFilter:
    def __init__(self, cfg: dict):
        self.regions = [(r["lat"], r["lon"], r["radius_km"]) for r in cfg.get("regions", [])]
        self.statewide = set(cfg.get("statewide_classes", []))

    def keep(self, highway: str, lat: float, lon: float) -> bool:
        if highway in self.statewide or not self.regions:
            return True
        return any(haversine_km(lat, lon, a, b) <= r for a, b, r in self.regions)


def resolve_tags(tags: dict, oneway: bool, reversed_: bool) -> dict:
    """Per-direction speed (mph) and lane strings, in the STORED node order.

    OSM ':forward' / ':backward' refer to the ORIGINAL node order. On oneway roads a plain
    'turn:lanes' means "in the direction of travel". On two-way roads a plain 'turn:lanes' is
    ambiguous and ignored. 'reversed_' (oneway=-1) only happens on oneway roads.
    """
    plain = parse_mph(tags.get("maxspeed"))
    orig_fwd_speed = parse_mph(tags.get("maxspeed:forward")) or plain
    orig_bwd_speed = parse_mph(tags.get("maxspeed:backward")) or plain
    orig_fwd_lanes = tags.get("turn:lanes:forward")
    orig_bwd_lanes = tags.get("turn:lanes:backward")
    if oneway:
        travel_speed = orig_bwd_speed if reversed_ else orig_fwd_speed
        travel_lanes = tags.get("turn:lanes") or (orig_bwd_lanes if reversed_ else orig_fwd_lanes)
        return {"fwd": travel_speed, "bwd": None, "lanes_fwd": travel_lanes, "lanes_bwd": None}
    return {"fwd": orig_fwd_speed, "bwd": orig_bwd_speed, "lanes_fwd": orig_fwd_lanes, "lanes_bwd": orig_bwd_lanes}


class Handler(osmium.SimpleHandler):
    def __init__(self, db: sqlite3.Connection, region: RegionFilter):
        super().__init__()
        self.db = db
        self.region = region
        self.seg_id = 0
        self.ways = 0
        self.rows: list[tuple] = []
        self.rtree: list[tuple] = []

    def way(self, w):
        tags = {t.k: t.v for t in w.tags}
        hw = tags.get("highway")
        if hw not in DRIVABLE and not (hw in NAMED_ONLY and tags.get("name")):
            return
        if tags.get("access") in {"no", "private"} or tags.get("motor_vehicle") == "no":
            return
        try:
            coords = [(n.ref, n.location.lat, n.location.lon) for n in w.nodes if n.location.valid()]
        except osmium.InvalidLocationError:
            return
        if len(coords) < 2:
            return
        mid = coords[len(coords) // 2]
        if not self.region.keep(hw, mid[1], mid[2]):
            return

        ow = tags.get("oneway", "").lower()
        implied = hw in {"motorway", "motorway_link"} or tags.get("junction") in {"roundabout", "circular"}
        reversed_ = ow in ONEWAY_REV
        oneway = ow in ONEWAY_YES or reversed_ or (implied and ow != "no")
        if reversed_:
            coords.reverse()
        v = resolve_tags(tags, oneway, reversed_)

        n = len(coords) - 1
        for i in range(n):
            (na, lat1, lon1), (nb, lat2, lon2) = coords[i], coords[i + 1]
            self.seg_id += 1
            self.rows.append((
                self.seg_id, w.id, i, na, nb, lat1, lon1, lat2, lon2, hw, int(oneway),
                tags.get("name"), tags.get("ref"), v["fwd"], v["bwd"],
                v["lanes_fwd"] if i == n - 1 else None,
                v["lanes_bwd"] if i == 0 else None,
            ))
            self.rtree.append((self.seg_id, min(lat1, lat2), max(lat1, lat2), min(lon1, lon2), max(lon1, lon2)))
        self.ways += 1
        if len(self.rows) >= 50_000:
            self.flush()

    def flush(self):
        self.db.executemany("INSERT INTO segments VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", self.rows)
        self.db.executemany("INSERT INTO segments_rtree VALUES (?,?,?,?,?)", self.rtree)
        self.rows.clear()
        self.rtree.clear()


SCHEMA = """
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE segments(
  id INTEGER PRIMARY KEY, way_id INTEGER, seq INTEGER,
  start_node INTEGER, end_node INTEGER,
  lat1 REAL, lon1 REAL, lat2 REAL, lon2 REAL,
  highway TEXT, oneway INTEGER, name TEXT, ref TEXT,
  maxspeed_fwd_mph REAL, maxspeed_bwd_mph REAL,
  turn_lanes_fwd TEXT, turn_lanes_bwd TEXT);
CREATE VIRTUAL TABLE segments_rtree USING rtree(id, min_lat, max_lat, min_lon, max_lon);
"""


def build(inputs: list[pathlib.Path], out: pathlib.Path, cfg: dict) -> dict:
    out.parent.mkdir(parents=True, exist_ok=True)
    if out.exists():
        out.unlink()
    db = sqlite3.connect(out)
    db.executescript("PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF;" + SCHEMA)
    h = Handler(db, RegionFilter(cfg))
    for path in inputs:
        print(f"reading {path.name}", file=sys.stderr)
        h.apply_file(str(path), locations=True, idx="flex_mem")
    h.flush()
    db.executescript("CREATE INDEX seg_start ON segments(start_node); CREATE INDEX seg_end ON segments(end_node);")
    meta = {
        "schema_version": str(SCHEMA_VERSION),
        "built_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "sources": ",".join(p.name for p in inputs),
        "segments": str(h.seg_id),
        "ways": str(h.ways),
        "attribution": "© OpenStreetMap contributors, ODbL",
    }
    db.executemany("INSERT INTO meta VALUES (?,?)", meta.items())
    db.commit()
    db.execute("VACUUM")
    db.close()
    return meta


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("inputs", nargs="+", type=pathlib.Path)
    ap.add_argument("--config", type=pathlib.Path, default=ROOT / "config" / "regions.yaml")
    ap.add_argument("--out", type=pathlib.Path, default=ROOT / "data" / "out" / "roads.sqlite")
    a = ap.parse_args()
    meta = build(a.inputs, a.out, yaml.safe_load(a.config.read_text()))
    print(f"wrote {a.out}: {meta['segments']} segments from {meta['ways']} ways "
          f"({a.out.stat().st_size / 1e6:.1f} MB)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
