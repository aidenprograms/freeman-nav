"""One-time: US state outlines for finding the trip's state on the phone (never online).

Source: US Census Bureau cartographic boundary file cb_2024_us_state_500k (public domain).
Usage: python3 tools/gas/states.py <dir with cb_2024_us_state_500k.shp> gas/dist/us-states.bin

Binary, little endian, so the phone reads it in milliseconds:
  "USST", u16 version (1), u16 state count; per state: 2 ASCII letters, i32 x4 bbox (minLon, minLat, maxLon,
  maxLat), u16 ring count; per ring: u32 point count, then i32 lon, i32 lat pairs. Coordinates are degrees x 10^4.
Rings are simplified (Douglas-Peucker, ~150 m); islands under ~2 km² are dropped and rounded to 4 decimals (~10 m).
"""
import struct, sys
import shapefile  # pyshp

TOL = 0.0015
# Islands smaller than this (square degrees, about 2 km²) are left out; borders are kept at full simplified detail.
MIN_AREA = 0.0002
# Alaska's coast is most of the file and it has no state neighbours: coarser there.
COARSE = {"AK": (0.01, 0.01)}

def area(r):
    return abs(sum(x1 * y2 - x2 * y1 for (x1, y1), (x2, y2) in zip(r, r[1:] + r[:1]))) / 2


def simplify(pts, tol):
    if len(pts) < 4:
        return pts
    keep = [False] * len(pts); keep[0] = keep[-1] = True
    stack = [(0, len(pts) - 1)]
    while stack:
        a, b = stack.pop()
        (x1, y1), (x2, y2) = pts[a], pts[b]
        dx, dy = x2 - x1, y2 - y1
        n = (dx * dx + dy * dy) ** 0.5
        best, idx = 0.0, None
        for i in range(a + 1, b):
            x, y = pts[i]
            d = abs(dy * x - dx * y + x2 * y1 - y2 * x1) / n if n else ((x - x1) ** 2 + (y - y1) ** 2) ** 0.5
            if d > best:
                best, idx = d, i
        if idx is not None and best > tol:
            keep[idx] = True
            stack += [(a, idx), (idx, b)]
    return [p for p, k in zip(pts, keep) if k]

def main(src, out_path):
    r = shapefile.Reader(f"{src}/cb_2024_us_state_500k")
    fields = [f[0] for f in r.fields[1:]]
    states = []
    for rec, shp in zip(r.records(), r.shapes()):
        d = dict(zip(fields, rec))
        code = d["STUSPS"]
        if code in ("PR", "VI", "GU", "AS", "MP"):
            continue
        parts = list(shp.parts) + [len(shp.points)]
        rings = []
        for a, b in zip(parts, parts[1:]):
            tol, min_area = COARSE.get(code, (TOL, MIN_AREA))
            if area(shp.points[a:b]) < min_area:
                continue
            ring = simplify(shp.points[a:b], tol)
            if len(ring) >= 4:
                rings.append([[round(x, 4), round(y, 4)] for x, y in ring])
        states.append({"code": code, "bbox": [round(v, 4) for v in shp.bbox], "rings": rings})
    out = bytearray(b"USST") + struct.pack("<HH", 1, len(states))
    q = lambda v: int(round(v * 10_000))
    for st in states:
        out += st["code"].encode("ascii") + struct.pack("<4i", *(q(v) for v in st["bbox"])) + struct.pack("<H", len(st["rings"]))
        for ring in st["rings"]:
            out += struct.pack("<I", len(ring))
            for x, y in ring:
                out += struct.pack("<2i", q(x), q(y))
    open(out_path, "wb").write(out)
    print(len(states), "states")

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
