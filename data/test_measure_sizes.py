"""Tests for the size dry run. Run: python -m pytest data/"""
import sqlite3

import pytest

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


def test_compact_format_is_lossless(tmp_path):
    src = tmp_path / "in.osm"
    src.write_text(OSM)
    ref, small = tmp_path / "ref.sqlite", tmp_path / "small.sqlite"
    build_roads.build([src], ref, {})
    # A way longer than one piece, heading south-west, with lanes at both ends.
    db = sqlite3.connect(ref)
    first = db.execute("SELECT MAX(id) FROM segments").fetchone()[0] + 1
    n = measure_sizes.PIECE_SEGMENTS * 2 + 5
    for i in range(n):
        db.execute("INSERT INTO segments VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", (
            first + i, 999, i, 10**10 - i * 7, 10**10 - (i + 1) * 7,
            (400000000 - i * 1234) / 1e7, (-870000000 - i * 987) / 1e7,
            (400000000 - (i + 1) * 1234) / 1e7, (-870000000 - (i + 1) * 987) / 1e7,
            "primary", 0, "Long Road", None, 45.0, 31.07,
            "left|through" if i == n - 1 else None, "through|right" if i == 0 else None))
    db.commit()
    measure_sizes.compact(ref, small)
    measure_sizes.verify_lossless(ref, small)
    c = sqlite3.connect(small)
    assert c.execute("SELECT COUNT(*) FROM pieces WHERE way_id = 999").fetchone() == (3,)
    assert c.execute("SELECT COUNT(*) FROM pieces").fetchone() == c.execute("SELECT COUNT(*) FROM pieces_rtree").fetchone()

    # The check really does catch a left/right lane change.
    c.execute("UPDATE pieces SET turn_lanes_fwd = 'right|through' WHERE turn_lanes_fwd = 'left|through'")
    c.commit()
    with pytest.raises(SystemExit):
        measure_sizes.verify_lossless(ref, small)
