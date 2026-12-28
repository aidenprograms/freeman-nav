"""Checks on rail/dist/rail-lines.json. Run with pytest or plain python3."""

import json
import math
import os

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DIST = os.path.join(REPO, "rail", "dist", "rail-lines.json")
MAX_BYTES = 600_000
MAX_STOP_OFFSET_M = 400
M_PER_DEG = 111195.0

with open(DIST, encoding="utf-8") as f:
    DATA = json.load(f)
LINES = DATA["lines"]


def decode(text):
    """Google encoded polyline, precision 5 -> [(lat, lon)]."""
    numbers, value, shift = [], 0, 0
    for char in text:
        bits = ord(char) - 63
        assert 0 <= bits < 64, "bad polyline character"
        value |= (bits & 0x1F) << shift
        shift += 5
        if bits < 0x20:
            numbers.append(~(value >> 1) if value & 1 else value >> 1)
            value = shift = 0
    assert shift == 0 and len(numbers) % 2 == 0, "truncated polyline"
    points, lat, lon = [], 0, 0
    for dlat, dlon in zip(numbers[::2], numbers[1::2]):
        lat, lon = lat + dlat, lon + dlon
        points.append((lat / 1e5, lon / 1e5))
    return points


def offsets(points, stop):
    """For each path segment: (metres along the path, metres from the stop) at its nearest point."""
    out, along = [], 0.0
    for a, b in zip(points, points[1:]):
        k = math.cos(math.radians(a[0]))
        dx, dy = (b[1] - a[1]) * k * M_PER_DEG, (b[0] - a[0]) * M_PER_DEG
        px, py = (stop["lon"] - a[1]) * k * M_PER_DEG, (stop["lat"] - a[0]) * M_PER_DEG
        length = math.hypot(dx, dy)
        t = max(0.0, min(1.0, (px * dx + py * dy) / length ** 2)) if length else 0.0
        out.append((along + t * length, math.hypot(px - t * dx, py - t * dy)))
        along += length
    return out


def place_stops(line):
    """Position of each stop along the path, strictly increasing and within reach of it.

    A path can pass a place twice, so this picks the closest set of positions that
    is in order, instead of trusting each stop's nearest point on its own.
    """
    points = decode(line["path"])
    states = [(0.0, -1.0, [])]  # (total offset, position, positions so far)
    for stop in line["stops"]:
        near = [(at, off) for at, off in offsets(points, stop) if off <= MAX_STOP_OFFSET_M]
        assert near, f"{line['id']}: {stop['name']} is more than {MAX_STOP_OFFSET_M} m from the path"
        following = []
        for at, off in near:
            before = [s for s in states if s[1] < at]
            if before:
                best = min(before, key=lambda s: s[0])
                following.append((best[0] + off, at, best[2] + [at]))
        assert following, f"{line['id']}: {stop['name']} is out of order along the path"
        states = following
    return min(states, key=lambda s: s[0])[2]


def names(line):
    return [stop["name"] for stop in line["stops"]]


def test_decoder_on_googles_published_example():
    assert decode("_p~iF~ps|U_ulLnnqC_mqNvxq`@") == [(38.5, -120.2), (40.7, -120.95), (43.252, -126.453)]


def test_file_size_and_header():
    assert os.path.getsize(DIST) < MAX_BYTES
    assert DATA["v"] == 1 and DATA["credits"] and len(DATA["built"]) == 10
    assert any("MassDOT" in credit for credit in DATA["credits"])


def test_lines_are_well_formed():
    ids = [line["id"] for line in LINES]
    assert len(ids) == len(set(ids))
    for line in LINES:
        assert set(line) == {"id", "name", "system", "kind", "path", "stops"}
        assert line["kind"] in {"subway", "tram", "commuter", "intercity"}
        assert len(line["stops"]) >= 2, line["id"]
        assert len(decode(line["path"])) >= 2, line["id"]


def test_stops_are_on_the_path_and_in_order():
    for line in LINES:
        place_stops(line)


def test_red_line():
    want = ["Harvard", "Central", "Kendall/MIT", "Charles/MGH", "Park Street", "Downtown Crossing", "South Station"]
    red = [line for line in LINES if line["name"] == "Red Line"]
    assert len(red) == 2
    for line in red:
        start = names(line).index("Harvard")
        assert names(line)[start:start + len(want)] == want
        at = place_stops(line)
        assert 5000 < at[start + len(want) - 1] - at[start] < 7000


def test_every_mbta_route_is_present():
    have = {line["name"] for line in LINES if line["system"] == "MBTA"}
    for word in ("Red", "Mattapan", "Orange", "Blue", "Green Line B", "Green Line C", "Green Line D",
                 "Green Line E", "Fairmount", "New Bedford", "Fitchburg", "Worcester", "Franklin", "Greenbush",
                 "Haverhill", "Kingston", "Lowell", "Needham", "Newburyport", "Providence"):
        assert any(word in name for name in have), word


def test_framingham_worcester_line():
    assert any("Worcester" in line["name"]
               and {"South Station", "Back Bay", "Wellesley Square"} <= set(names(line)) for line in LINES)


def test_only_licensed_sources_ship():
    # Amtrak publishes no licence for its feed, so its shapes stay out of the app.
    assert {line["system"] for line in LINES} == {"MBTA"}


if __name__ == "__main__":
    for name, test in list(globals().items()):
        if name.startswith("test_"):
            test()
            print("ok", name)
