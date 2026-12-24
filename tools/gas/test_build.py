"""Tests for tools/gas/build.py with small in-memory sheets (run: python3 -m unittest tools/gas/test_build.py)."""
import os, sys, unittest
sys.path.insert(0, os.path.dirname(__file__))
import build as b


class Sheet:
    def __init__(self, name, rows):
        self.name, self.rows = name, rows
        self.nrows, self.ncols = len(rows), max(len(r) for r in rows)

    def cell_value(self, r, c):
        row = self.rows[r]
        return row[c] if c < len(row) else ""

    def row_values(self, r):
        return self.rows[r]


def title(area, grade="Regular"):
    return f"Weekly {area} {grade} All Formulations Retail Gasoline Prices  (Dollars per Gallon)"


D1, D2 = 46370.0, 46377.0   # 2026-12-14, 2026-12-21


def regular_sheet(cols):
    """cols: {area title: [v1, v2]} (blank = "")."""
    names = list(cols)
    rows = [["Back to Contents", "Data 3: Regular All Areas All Formulations"], ["Sourcekey"] + names,
            ["Date"] + [title(n) for n in names]]
    rows.append([D1] + [cols[n][0] for n in names])
    rows.append([D2] + [cols[n][1] for n in names])
    return Sheet("Data 3", rows)


FULL = {"New England (PADD 1A)": [3.3, 3.32], "Central Atlantic (PADD 1B)": [3.5, 3.51], "Lower Atlantic (PADD 1C)": [3.1, 3.12],
        "Midwest": [3.0, 3.02], "Gulf Coast": [2.9, 2.92], "Rocky Mountain": [2.9, 2.97], "West Coast": [4.4, 4.43],
        "Massachusetts": [3.2, 3.26], "Boston, MA": [3.3, 3.30], "Chicago": [3.6, 3.68], "U.S.": [3.3, 3.32]}
DIESEL = {"New England (PADD 1A)": [5.4, 5.4], "Central Atlantic (PADD 1B)": [5.4, 5.46], "Lower Atlantic (PADD 1C)": [4.7, 4.71],
          "Midwest": [4.6, 4.6], "Gulf Coast": [4.4, 4.43], "Rocky Mountain": [4.6, 4.69], "West Coast": [5.6, 5.68],
          "California": [6.2, 6.29], "West Coast (PADD 5) Except California": [5.1, 5.15]}


def diesel_series():
    out = {}
    for k, (a, c) in DIESEL.items():
        out[k] = [(b.excel_date(D1), a), (b.excel_date(D2), c)]
    return out


def grades(cols):
    s = b.series(regular_sheet(cols), r"Weekly (.+?) Regular All Formulations Retail Gasoline Prices")
    return {"regular": s, "diesel": diesel_series()}


class BuildTests(unittest.TestCase):
    def test_columns_matched_by_title_not_position(self):
        a = dict(FULL); b2 = dict(reversed(list(FULL.items())))
        w1, x = b.build_prices(grades(a), None)
        w2, y = b.build_prices(grades(b2), None)
        self.assertEqual(x, y)
        self.assertEqual(w1, "2026-12-21")
        boston = next(i for i in x if i["id"] == "city:boston")
        self.assertEqual(boston["prices"]["regular"], {"price": 3.3, "week": "2026-12-21"})

    def test_blank_cell_keeps_last_non_blank_week(self):
        cols = dict(FULL); cols["Massachusetts"] = [3.2, ""]
        _, areas = b.build_prices(grades(cols), None)
        ma = next(i for i in areas if i["id"] == "state:MA")
        self.assertEqual(ma["prices"]["regular"], {"price": 3.2, "week": "2026-12-14"})

    def test_missing_column_fails(self):
        cols = dict(FULL); del cols["Chicago"]
        with self.assertRaisesRegex(b.BuildError, "city:chicago"):
            b.build_prices(grades(cols), None)

    def test_impossible_price_fails(self):
        cols = dict(FULL); cols["Midwest"] = [3.0, 32.9]
        with self.assertRaisesRegex(b.BuildError, "impossible"):
            b.build_prices(grades(cols), None)

    def test_jump_from_previous_file_fails(self):
        prev = {"areas": [{"id": "region:2", "prices": {"regular": {"price": 1.5}}}]}
        with self.assertRaisesRegex(b.BuildError, "jumped"):
            b.build_prices(grades(FULL), prev)

    def test_unknown_area_fails(self):
        cols = dict(FULL); cols["Atlantis"] = [3, 3]
        with self.assertRaisesRegex(b.BuildError, "unknown area"):
            b.build_prices(grades(cols), None)

    def test_diesel_has_no_west_coast_with_california(self):
        _, areas = b.build_prices(grades(FULL), None)
        five = next(i for i in areas if i["id"] == "region:5")
        self.assertNotIn("diesel", five["prices"])
        xca = next(i for i in areas if i["id"] == "region:5xCA")
        self.assertEqual(xca["states"], ["AK", "AZ", "HI", "NV", "OR", "WA"])

    def test_region_tax_is_weighted_by_fuel_sold(self):
        taxes = {f: {s: 0.3 for s in b.STATES.values()} for f in ("gasoline", "diesel")}
        weights = {f: {s: 1.0 for s in b.STATES.values()} for f in ("gasoline", "diesel")}
        taxes["gasoline"]["IL"] = 0.7; weights["gasoline"]["IL"] = 14.0   # 15 Midwest states, IL = 14 of 28
        r = b.region_taxes(taxes, weights)
        self.assertAlmostEqual(r["gasoline"]["2"], (0.7 * 14 + 0.3 * 14) / 28)
        self.assertNotIn("5", r["diesel"]); self.assertIn("5xCA", r["diesel"])


if __name__ == "__main__":
    unittest.main()
