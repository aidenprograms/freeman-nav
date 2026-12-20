"""Tests for the OSM road pipeline. Run: python -m pytest data/"""
import pathlib
import sqlite3
import sys

sys.path.insert(0, str(pathlib.Path(__file__).parent))
import build_roads  # noqa: E402

OSM = """<?xml version='1.0' encoding='UTF-8'?>
<osm version="0.6" generator="test">
  <node id="1" lat="42.3700" lon="-71.1100" version="1"/>
  <node id="2" lat="42.3710" lon="-71.1100" version="1"/>
  <node id="3" lat="42.3720" lon="-71.1100" version="1"/>
  <node id="4" lat="42.3700" lon="-71.1090" version="1"/>
  <node id="5" lat="42.3710" lon="-71.1090" version="1"/>
  <node id="6" lat="42.9000" lon="-70.9000" version="1"/>
  <node id="7" lat="42.9100" lon="-70.9000" version="1"/>
  <node id="8" lat="42.9000" lon="-70.9100" version="1"/>
  <node id="9" lat="42.9100" lon="-70.9100" version="1"/>
  <node id="10" lat="42.3700" lon="-71.1080" version="1"/>
  <node id="11" lat="42.3710" lon="-71.1080" version="1"/>
  <way id="100" version="1">
    <nd ref="1"/><nd ref="2"/><nd ref="3"/>
    <tag k="highway" v="secondary"/><tag k="name" v="Main Street"/>
    <tag k="maxspeed" v="30 mph"/><tag k="maxspeed:backward" v="35 mph"/>
    <tag k="turn:lanes:forward" v="left|through;right"/>
  </way>
  <way id="101" version="1">
    <nd ref="4"/><nd ref="5"/>
    <tag k="highway" v="tertiary"/><tag k="name" v="Back Street"/><tag k="oneway" v="-1"/>
    <tag k="maxspeed" v="25 mph"/><tag k="turn:lanes" v="left|right"/>
  </way>
  <way id="102" version="1">
    <nd ref="6"/><nd ref="7"/>
    <tag k="highway" v="motorway"/><tag k="ref" v="I 93"/><tag k="maxspeed" v="65 mph"/>
  </way>
  <way id="103" version="1">
    <nd ref="8"/><nd ref="9"/>
    <tag k="highway" v="residential"/><tag k="name" v="Far Lane"/>
  </way>
  <way id="104" version="1">
    <nd ref="10"/><nd ref="11"/>
    <tag k="highway" v="service"/>
  </way>
  <way id="105" version="1">
    <nd ref="10"/><nd ref="11"/>
    <tag k="highway" v="residential"/><tag k="name" v="Private Way"/><tag k="access" v="private"/>
  </way>
  <way id="106" version="1">
    <nd ref="10"/><nd ref="11"/>
    <tag k="highway" v="footway"/><tag k="name" v="Path"/>
  </way>
  <way id="107" version="1">
    <nd ref="10"/><nd ref="11"/>
    <tag k="highway" v="primary"/><tag k="name" v="Metric Road"/><tag k="maxspeed" v="50"/>
  </way>
</osm>
"""

CFG = {
    "regions": [{"name": "Test", "lat": 42.371, "lon": -71.109, "radius_km": 5}],
    "statewide_classes": ["motorway", "motorway_link", "trunk", "primary"],
}


def build(tmp_path):
    src = tmp_path / "t.osm"
    src.write_text(OSM)
    out = tmp_path / "roads.sqlite"
    meta = build_roads.build([src], out, CFG)
    return sqlite3.connect(out), meta


def rows(db, way_id):
    db.row_factory = sqlite3.Row
    return db.execute("SELECT * FROM segments WHERE way_id=? ORDER BY seq", (way_id,)).fetchall()


def test_filters_and_meta(tmp_path):
    db, meta = build(tmp_path)
    ways = {r[0] for r in db.execute("SELECT DISTINCT way_id FROM segments")}
    assert ways == {100, 101, 102, 107}          # far residential, unnamed service, private, footway dropped
    assert meta["schema_version"] == "1"
    assert dict(db.execute("SELECT key, value FROM meta"))["attribution"].startswith("©")


def test_two_way_speeds_and_lanes_on_last_segment(tmp_path):
    db, _ = build(tmp_path)
    r = rows(db, 100)
    assert len(r) == 2
    assert r[0]["maxspeed_fwd_mph"] == 30 and r[0]["maxspeed_bwd_mph"] == 35
    assert r[0]["turn_lanes_fwd"] is None and r[1]["turn_lanes_fwd"] == "left|through;right"
    assert r[0]["oneway"] == 0


def test_oneway_reverse_is_flipped(tmp_path):
    db, _ = build(tmp_path)
    (r,) = rows(db, 101)
    # Stored south-bound (node 5 -> 4), forward-only, travel-direction lanes.
    assert (r["start_node"], r["end_node"]) == (5, 4)
    assert r["lat1"] > r["lat2"]
    assert r["oneway"] == 1
    assert r["maxspeed_fwd_mph"] == 25 and r["maxspeed_bwd_mph"] is None
    assert r["turn_lanes_fwd"] == "left|right" and r["turn_lanes_bwd"] is None


def test_motorway_implied_oneway_and_kmh_conversion(tmp_path):
    db, _ = build(tmp_path)
    (m,) = rows(db, 102)
    assert m["oneway"] == 1 and m["maxspeed_fwd_mph"] == 65
    (k,) = rows(db, 107)
    assert abs(k["maxspeed_fwd_mph"] - 31.07) < 0.01


def test_rtree_query_used_by_app(tmp_path):
    """The exact nearby query in ios/App/Roads/SQLiteRoadSource.swift."""
    db, _ = build(tmp_path)
    lat, lon, d = 42.3705, -71.1100, 0.0003
    found = db.execute(
        "SELECT s.id, s.way_id FROM segments_rtree r JOIN segments s ON s.id = r.id "
        "WHERE r.max_lat >= ? AND r.min_lat <= ? AND r.max_lon >= ? AND r.min_lon <= ?",
        (lat - d, lat + d, lon - d, lon + d)).fetchall()
    assert {w for _, w in found} == {100}


def test_parse_mph():
    assert build_roads.parse_mph("35 mph") == 35
    assert build_roads.parse_mph("35mph") == 35
    assert build_roads.parse_mph("signals") is None
    assert build_roads.parse_mph("none") is None
    assert abs(build_roads.parse_mph("80") - 49.71) < 0.01
