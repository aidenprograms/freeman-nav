"""Tests for the size dry run. Run: python -m pytest data/"""
import sqlite3

import build_roads
import measure_sizes
from test_build_roads import OSM


def test_pack_matches_pipeline_and_base_counts_border_ways_once(tmp_path):
    src = tmp_path / "in.osm"
    src.write_text(OSM)
    build_roads.build([src], tmp_path / "ref.sqlite", {})
    ref = sqlite3.connect(tmp_path / "ref.sqlite")
    total = ref.execute("SELECT COUNT(*) FROM segments").fetchone()[0]
    highways = ref.execute(f"SELECT COUNT(*) FROM segments WHERE highway IN ({measure_sizes.IN})").fetchone()[0]
    assert highways > 0

    # The same roads in two "states" stand in for ways that cross a state line.
    for s in ("a", "b"):
        r = measure_sizes.measure_state(s, src, tmp_path / "out")
        assert (r["pack_segments"], r["base_segments"]) == (total, highways)
    text, ok = measure_sizes.summary(tmp_path / "out", ["a", "b"])
    assert ok
    assert f"2 of 2 areas** | {highways:,} |" in text
    assert f"removed from the base: {highways}" in text
    db = sqlite3.connect(tmp_path / "out" / "combined-base.sqlite")
    assert db.execute("SELECT COUNT(*) FROM segments_rtree").fetchone()[0] == highways


def test_summary_reports_missing_states(tmp_path):
    src = tmp_path / "in.osm"
    src.write_text(OSM)
    measure_sizes.measure_state("a", src, tmp_path / "out")
    text, ok = measure_sizes.summary(tmp_path / "out", ["a", "b"])
    assert not ok and "MISSING" in text and text.rstrip().endswith("b")
