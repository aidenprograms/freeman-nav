"""Known-road lookups against the real data/out/roads.sqlite (Phase 2 exit check).

Not named test_* on purpose: the Tests workflow has no real database. build-roads.yml runs this
after every rebuild, before publishing. Run: python -m pytest data/check_real_db.py
"""
import math
import pathlib
import sqlite3

import pytest

DB = pathlib.Path(__file__).resolve().parent / "out" / "roads.sqlite"
MAX_MB = 300


@pytest.fixture(scope="module")
def db():
    con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
    yield con
    con.close()


def nearest_way(db, lat, lon, name):
    """Highway class and forward limit of the closest segment called `name` (R-tree query, ~500 m box)."""
    rows = db.execute(
        """SELECT s.highway, s.maxspeed_fwd_mph, s.lat1, s.lon1
           FROM segments_rtree r JOIN segments s ON s.id = r.id
           WHERE r.max_lat >= ? AND r.min_lat <= ? AND r.max_lon >= ? AND r.min_lon <= ? AND s.name = ?""",
        (lat - 0.005, lat + 0.005, lon - 0.005, lon + 0.005, name)).fetchall()
    assert rows, f"{name} not found"
    return min(rows, key=lambda r: math.hypot(r[2] - lat, r[3] - lon))[:2]


def has_motorway(db, ref, mph, lat_range, lon_range):
    return db.execute(
        """SELECT COUNT(*) FROM segments WHERE ref = ? AND highway = 'motorway' AND maxspeed_fwd_mph = ?
           AND oneway = 1 AND lat1 BETWEEN ? AND ? AND lon1 BETWEEN ? AND ?""",
        (ref, mph, *lat_range, *lon_range)).fetchone()[0] > 0


def test_opens_with_supported_schema(db):
    assert db.execute("SELECT value FROM meta WHERE key = 'schema_version'").fetchone() == ("1",)
    assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)


def test_small_enough_to_download():
    assert DB.stat().st_size / 1048576 <= MAX_MB


def test_massachusetts_highway(db):
    assert has_motorway(db, "I 93", 65, (42.0, 42.8), (-71.4, -70.9))


def test_illinois_highway(db):
    assert has_motorway(db, "I 57", 70, (37.0, 41.0), (-89.5, -87.5))


def test_cambridge_nearest(db):
    assert nearest_way(db, 42.3736, -71.1097, "Broadway") == ("secondary", 25.0)


def test_mount_carmel_nearest(db):
    assert nearest_way(db, 38.4106, -87.7614, "North Market Street")[0] == "tertiary"


def test_oneway_segments_have_no_backward_data(db):
    assert db.execute("""SELECT COUNT(*) FROM segments WHERE oneway = 1
                         AND (maxspeed_bwd_mph IS NOT NULL OR turn_lanes_bwd IS NOT NULL)""").fetchone() == (0,)
