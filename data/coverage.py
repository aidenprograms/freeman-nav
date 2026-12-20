#!/usr/bin/env python3
"""Report how much of each home region has speed limits and lane arrows in roads.sqlite.

Writes data/coverage.md. Run after build_roads.py.
"""
from __future__ import annotations

import argparse
import collections
import math
import pathlib
import sqlite3
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAJOR = {"motorway", "trunk", "primary", "secondary"}
CLASS_ORDER = ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential"]


def seg_km(r) -> float:
    lat1, lon1, lat2, lon2 = r
    k = math.cos(math.radians((lat1 + lat2) / 2))
    return math.hypot((lat2 - lat1) * 111.195, (lon2 - lon1) * 111.195 * k)


def region_report(db: sqlite3.Connection, name: str, lat: float, lon: float, radius_km: float) -> str:
    dlat = radius_km / 111.195
    dlon = radius_km / (111.195 * math.cos(math.radians(lat)))
    rows = db.execute(
        """SELECT s.highway, s.lat1, s.lon1, s.lat2, s.lon2, s.maxspeed_fwd_mph, s.maxspeed_bwd_mph, s.oneway,
                  s.start_node, s.end_node, s.turn_lanes_fwd, s.turn_lanes_bwd
           FROM segments_rtree r JOIN segments s ON s.id = r.id
           WHERE r.min_lat >= ? AND r.max_lat <= ? AND r.min_lon >= ? AND r.max_lon <= ?""",
        (lat - dlat, lat + dlat, lon - dlon, lon + dlon)).fetchall()

    km = collections.Counter()
    km_speed = collections.Counter()
    node_major = collections.Counter()
    approach_with_lanes: set[int] = set()
    for hw, a1, o1, a2, o2, sf, sb, ow, sn, en, lf, lb in rows:
        base = hw.removesuffix("_link")
        length = seg_km((a1, o1, a2, o2))
        km[base] += length
        if sf or sb:
            km_speed[base] += length
        if base in MAJOR:
            node_major[sn] += 1
            node_major[en] += 1
            if lf:
                approach_with_lanes.add(en)
            if lb:
                approach_with_lanes.add(sn)

    # An "intersection" here = a node where 3+ major-road segment ends meet.
    intersections = {n for n, c in node_major.items() if c >= 3}
    with_lanes = len(intersections & approach_with_lanes)

    out = [f"## {name} ({radius_km:g} km radius)", "", "| Road class | km | % with speed limit |", "|---|---:|---:|"]
    for c in CLASS_ORDER:
        if km[c] > 0:
            out.append(f"| {c} | {km[c]:,.0f} | {100 * km_speed[c] / km[c]:.0f}% |")
    total = sum(km.values())
    total_s = sum(km_speed.values())
    if total:
        out.append(f"| **all** | {total:,.0f} | {100 * total_s / total:.0f}% |")
    pct = 100 * with_lanes / len(intersections) if intersections else 0
    out += ["", f"Major-road intersections: {len(intersections):,}; with lane arrows on at least one approach: "
                f"{with_lanes:,} ({pct:.0f}%).", ""]
    return "\n".join(out)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", type=pathlib.Path, default=ROOT / "data" / "out" / "roads.sqlite")
    ap.add_argument("--config", type=pathlib.Path, default=ROOT / "config" / "regions.yaml")
    ap.add_argument("--out", type=pathlib.Path, default=ROOT / "data" / "coverage.md")
    a = ap.parse_args()
    cfg = yaml.safe_load(a.config.read_text())
    db = sqlite3.connect(a.db)
    meta = dict(db.execute("SELECT key, value FROM meta"))
    parts = ["# Road data coverage", "",
             f"Built {meta.get('built_at')} from {meta.get('sources')} ({meta.get('segments')} segments). "
             "Speed limits and lane arrows come from OpenStreetMap; gaps can be fixed at openstreetmap.org "
             "and are picked up by the monthly rebuild.", ""]
    for r in cfg.get("regions", []):
        parts.append(region_report(db, r["name"], r["lat"], r["lon"], r["radius_km"]))
    a.out.write_text("\n".join(parts))
    print(f"wrote {a.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
