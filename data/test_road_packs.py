"""Tests for the road-data release. Run: python -m pytest data/"""
import hashlib
import json
import sqlite3

import pytest

import build_roads
import road_packs as rp
from test_build_roads import OSM

# NavCore/Tests/NavCoreTests/CompactRoadsTests.swift decodes this same string, so Python and Swift agree.
VECTOR = ([10_000_000_000, 10_000_000_007, 42, 9_000_000_001], [42.3736, 42.3737001, -12.5, 0.0], [-71.1097, -71.1096, 179.9999999, -180.0])
VECTOR_HEX = "8090dfc04a0eb98fdfc04aaee788874380cb8d9403d20fd1bfa88b0480e59a77cfea93a605d00ffea2e2da12fd8f9de91a"


@pytest.fixture
def osm(tmp_path):
    src = tmp_path / "in.osm"
    src.write_text(OSM)
    return src


def test_shape_vector_shared_with_swift():
    blob = rp.pack_shape(*VECTOR)
    assert blob.hex() == VECTOR_HEX
    nodes, lats, lons = VECTOR
    assert rp.unpack_ints(blob) == nodes + [round(v * 1e7) for v in lats + lons]


def test_release_counts_border_ways_once_and_indexes_every_file(osm, tmp_path):
    build_roads.build([osm], tmp_path / "ref.sqlite", {})
    ref = sqlite3.connect(tmp_path / "ref.sqlite")
    total = ref.execute("SELECT COUNT(*) FROM segments").fetchone()[0]
    highways = ref.execute(f"SELECT COUNT(*) FROM segments WHERE highway IN ({rp.IN})").fetchone()[0]
    assert 0 < highways < total
    # The same roads in two "states" stand in for ways that cross a state line.
    for s in ("a", "b"):
        rp.build_state(s, osm, tmp_path / "in")
    index = rp.build_release(tmp_path / "in", tmp_path / "out", {"a": "State A", "b": "State B"})
    assert [(f["id"], f["segments"]) for f in index["files"]] == [("base", highways), ("a", total), ("b", total)]
    assert json.loads((tmp_path / "out" / "roads-index.json").read_text()) == index
    for f in index["files"]:
        data = (tmp_path / "out" / f["file"]).read_bytes()
        assert len(data) == f["bytes"] and hashlib.sha256(data).hexdigest() == f["sha256"]
    with pytest.raises(SystemExit, match="Missing states: c"):
        rp.build_release(tmp_path / "in", tmp_path / "out", {"c": "State C"})


def test_app_query_finds_the_same_roads_as_the_old_format(osm, tmp_path):
    build_roads.build([osm], tmp_path / "ref.sqlite", {})
    rp.compact(tmp_path / "ref.sqlite", tmp_path / "small.sqlite")
    box = (42.3699, 42.3721, -71.1101, -71.1079)
    old = sqlite3.connect(tmp_path / "ref.sqlite").execute(
        f"""SELECT {','.join('s.' + c for c in rp.SEG_COLS.split(','))} FROM segments_rtree r JOIN segments s ON s.id = r.id
            WHERE r.max_lat >= ? AND r.min_lat <= ? AND r.max_lon >= ? AND r.min_lon <= ?""", box).fetchall()
    new = list(rp.decode(sqlite3.connect(tmp_path / "small.sqlite").execute(rp.NEARBY_SQL, box)))
    assert len(old) > 3 and sorted(new, key=str) == sorted(old, key=str)


def test_compact_format_is_lossless(osm, tmp_path):
    ref, small = tmp_path / "ref.sqlite", tmp_path / "small.sqlite"
    build_roads.build([osm], ref, {})
    # A way longer than one piece, heading south-west, with lanes at both ends.
    db = sqlite3.connect(ref)
    first = db.execute("SELECT MAX(id) FROM segments").fetchone()[0] + 1
    n = rp.PIECE_SEGMENTS * 2 + 5
    for i in range(n):
        db.execute("INSERT INTO segments VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", (
            first + i, 999, i, 10**10 - i * 7, 10**10 - (i + 1) * 7,
            (400000000 - i * 1234) / 1e7, (-870000000 - i * 987) / 1e7,
            (400000000 - (i + 1) * 1234) / 1e7, (-870000000 - (i + 1) * 987) / 1e7,
            "primary", 0, "Long Road", None, 45.0, 31.07,
            "left|through" if i == n - 1 else None, "through|right" if i == 0 else None))
    db.commit()
    rp.compact(ref, small)
    rp.verify_lossless(ref, small)
    c = sqlite3.connect(small)
    assert c.execute("SELECT seq FROM pieces WHERE way_id = 999 ORDER BY id").fetchall() == [(0,), (32,), (64,)]

    # The check really does catch a left/right lane change.
    c.execute("UPDATE pieces SET turn_lanes_fwd = 'right|through' WHERE turn_lanes_fwd = 'left|through'")
    c.commit()
    with pytest.raises(SystemExit):
        rp.verify_lossless(ref, small)
