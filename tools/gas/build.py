"""Builds gas/dist/gas-prices.json from EIA's public weekly spreadsheets (no key).

  python3 tools/gas/build.py --gas pswrgvwall.xls --diesel psw18vwall.xls --taxes fueltaxes.xlsx \
      --use seds_use_all_phy.csv --previous previous.json --out gas/dist/gas-prices.json

- Prices: "All Formulations" weekly retail prices (regular, midgrade, premium) and "W Diesel Prices - All Types".
  Sheets are found by their description on the Contents sheet and columns by their titles, never by position.
  Blank cells are skipped: each area keeps its latest non-blank week, with that week's date.
- Taxes: EIA "Federal and state motor fuels taxes" (fueltaxes.xlsx), the newest sheet, "Total State" columns
  (state excise plus other state taxes and fees; local taxes not included).
- Weights: EIA State Energy Data System, motor gasoline (MGACP) and distillate (DFACP) used for transportation,
  latest year, thousand barrels. Used only to average the tax over a region's states.
- Anything wrong (a sheet or column missing, an impossible price, older data than the last good file) stops the
  build with a message; the workflow then keeps the last good file and opens an issue. If only the tax or weight
  file fails, the previous file's tax section is reused and the problem is still reported.
"""
import argparse, csv, datetime as dt, json, re, sys

FORMAT = 1
GAS_URL = "https://www.eia.gov/petroleum/gasdiesel/xls/pswrgvwall.xls"
DIESEL_URL = "https://www.eia.gov/petroleum/gasdiesel/xls/psw18vwall.xls"
TAX_URL = "https://www.eia.gov/petroleum/marketing/monthly/xls/fueltaxes.xlsx"
USE_URL = "https://www.eia.gov/state/seds/sep_use/total/csv/use_all_phy.csv"

GAS_SHEETS = {  # grade -> description on the Contents sheet
    "regular": "Regular All Areas All Formulations",
    "midgrade": "Midgrade All Areas All Formulations",
    "premium": "Premium All Areas All Formulations",
}
DIESEL_SHEET = "W Diesel Prices - All Types"

# PADD regions (EIA). East Coast is split into its three sub-regions, which all have their own prices.
REGIONS = {
    "1A": ("New England", "CT ME MA NH RI VT"),
    "1B": ("Central Atlantic", "DE DC MD NJ NY PA"),
    "1C": ("Lower Atlantic", "FL GA NC SC VA WV"),
    "2": ("Midwest", "IL IN IA KS KY MI MN MO NE ND SD OH OK TN WI"),
    "3": ("Gulf Coast", "AL AR LA MS NM TX"),
    "4": ("Rocky Mountain", "CO ID MT UT WY"),
    "5": ("West Coast", "AK AZ CA HI NV OR WA"),
}
REGION_TITLES = {
    "New England (PADD 1A)": "1A", "Central Atlantic (PADD 1B)": "1B", "Lower Atlantic (PADD 1C)": "1C",
    "Midwest": "2", "Gulf Coast": "3", "Rocky Mountain": "4", "West Coast": "5",
    "West Coast (PADD 5) Except California": "5xCA",
}
SKIP_TITLES = {"U.S.", "East Coast"}
STATES = {
    "Alabama": "AL", "Alaska": "AK", "Arizona": "AZ", "Arkansas": "AR", "California": "CA", "Colorado": "CO",
    "Connecticut": "CT", "Delaware": "DE", "District of Columbia": "DC", "Florida": "FL", "Georgia": "GA",
    "Hawaii": "HI", "Idaho": "ID", "Illinois": "IL", "Indiana": "IN", "Iowa": "IA", "Kansas": "KS",
    "Kentucky": "KY", "Louisiana": "LA", "Maine": "ME", "Maryland": "MD", "Massachusetts": "MA",
    "Michigan": "MI", "Minnesota": "MN", "Mississippi": "MS", "Missouri": "MO", "Montana": "MT",
    "Nebraska": "NE", "Nevada": "NV", "New Hampshire": "NH", "New Jersey": "NJ", "New Mexico": "NM",
    "New York": "NY", "North Carolina": "NC", "North Dakota": "ND", "Ohio": "OH", "Oklahoma": "OK",
    "Oregon": "OR", "Pennsylvania": "PA", "Rhode Island": "RI", "South Carolina": "SC", "South Dakota": "SD",
    "Tennessee": "TN", "Texas": "TX", "Utah": "UT", "Vermont": "VT", "Virginia": "VA", "Washington": "WA",
    "West Virginia": "WV", "Wisconsin": "WI", "Wyoming": "WY",
}
# EIA city series: (id, shown name, state, lat, lon). A trip starting within CITY_RADIUS_KM of the centre, in the
# same state, uses the city price.
CITIES = {
    "Boston, MA": ("boston", "Boston", "MA", 42.3601, -71.0589),
    "Chicago": ("chicago", "Chicago", "IL", 41.8781, -87.6298),
    "Cleveland, OH": ("cleveland", "Cleveland", "OH", 41.4993, -81.6944),
    "Denver": ("denver", "Denver", "CO", 39.7392, -104.9903),
    "Houston": ("houston", "Houston", "TX", 29.7604, -95.3698),
    "Los Angeles": ("losangeles", "Los Angeles", "CA", 34.0522, -118.2437),
    "Miami, FL": ("miami", "Miami", "FL", 25.7617, -80.1918),
    "New York City": ("nyc", "New York City", "NY", 40.7128, -74.0060),
    "San Francisco": ("sanfrancisco", "San Francisco", "CA", 37.7749, -122.4194),
    "Seattle, WA": ("seattle", "Seattle", "WA", 47.6062, -122.3321),
}
CITY_RADIUS_KM = 40
# Every published file must have these (a missing one means EIA changed the spreadsheet).
REQUIRED = {
    "regular": {"region:1A", "region:1B", "region:1C", "region:2", "region:3", "region:4", "region:5", "state:MA", "city:boston", "city:chicago"},
    "diesel": {"region:1A", "region:1B", "region:1C", "region:2", "region:3", "region:4", "region:5xCA", "state:CA"},
}
LOW, HIGH = 1.0, 10.0      # $/gal; anything outside is impossible
MAX_WEEKLY_JUMP = 0.35     # 35% in one week for the same area is treated as a bad value
MAX_AGE_WEEKS = 8          # an area whose latest value is older than this is left out


class BuildError(Exception):
    pass


def excel_date(v):
    return (dt.date(1899, 12, 30) + dt.timedelta(days=int(v))).isoformat()


def contents_map(book):
    """Description -> sheet name, from the Contents sheet."""
    c = book.sheet_by_name("Contents")
    out = {}
    for r in range(c.nrows):
        row = [str(x).strip() for x in c.row_values(r) if str(x).strip()]
        if len(row) > 1 and re.fullmatch(r"Data \d+", row[0]):
            out[row[1]] = row[0]
    return out


def series(sheet, pattern):
    """{area title: [(week, price), ...]} for every column whose title matches `pattern` (group 1 = area)."""
    header_row = None
    for r in range(min(sheet.nrows, 10)):
        if str(sheet.cell_value(r, 0)).strip() == "Date":
            header_row = r
            break
    if header_row is None:
        raise BuildError(f"{sheet.name}: no Date header row")
    out = {}
    for c in range(1, sheet.ncols):
        title = re.sub(r"\s+", " ", str(sheet.cell_value(header_row, c))).strip()
        m = re.match(pattern, title)
        if not m:
            continue
        values = []
        for r in range(header_row + 1, sheet.nrows):
            d, v = sheet.cell_value(r, 0), sheet.cell_value(r, c)
            if d in ("", None) or v in ("", None):
                continue  # blank cell
            try:
                values.append((excel_date(d), float(v)))
            except (TypeError, ValueError):
                continue
        out[m.group(1).strip()] = values
    return out


def area_id(title):
    if title in SKIP_TITLES:
        return None
    if title in REGION_TITLES:
        return "region:" + REGION_TITLES[title]
    if title in STATES:
        return "state:" + STATES[title]
    if title in CITIES:
        return "city:" + CITIES[title][0]
    raise BuildError(f"unknown area in EIA column title: {title!r}")


def latest(values, newest_week):
    """Latest non-blank (week, price), or None if it's too old."""
    if not values:
        return None
    week, price = values[-1]
    age = (dt.date.fromisoformat(newest_week) - dt.date.fromisoformat(week)).days
    return None if age > MAX_AGE_WEEKS * 7 else (week, price, values[-2][1] if len(values) > 1 else None)


def read_prices(gas_path, diesel_path):
    import xlrd
    by_grade = {}
    gas = xlrd.open_workbook(gas_path)
    names = contents_map(gas)
    for grade, desc in GAS_SHEETS.items():
        if desc not in names:
            raise BuildError(f"gas spreadsheet: no sheet described as {desc!r}")
        title = desc.split(" All Areas")[0]   # "Regular"
        by_grade[grade] = series(gas.sheet_by_name(names[desc]), rf"Weekly (.+?) {title} All Formulations Retail Gasoline Prices")
    diesel = xlrd.open_workbook(diesel_path)
    names = contents_map(diesel)
    if DIESEL_SHEET not in names:
        raise BuildError(f"diesel spreadsheet: no sheet described as {DIESEL_SHEET!r}")
    by_grade["diesel"] = series(diesel.sheet_by_name(names[DIESEL_SHEET]), r"Weekly (.+?) No 2 Diesel Retail Prices")
    return by_grade


def build_prices(by_grade, previous):
    newest = max(v[-1][0] for g in by_grade.values() for v in g.values() if v)
    prev = {}
    for a in (previous or {}).get("areas", []):
        for grade, p in a.get("prices", {}).items():
            prev[(a["id"], grade)] = p["price"]
    areas = {}
    for grade, cols in by_grade.items():
        for title, values in cols.items():
            aid = area_id(title)
            if aid is None or (grade == "diesel" and aid == "region:5"):
                continue  # diesel: California and "West Coast except California" are used instead
            got = latest(values, newest)
            if got is None:
                continue
            week, price, before = got
            if not (LOW <= price <= HIGH):
                raise BuildError(f"impossible {grade} price for {title}: {price}")
            for ref in (before, prev.get((aid, grade))):
                if ref and abs(price - ref) / ref > MAX_WEEKLY_JUMP:
                    raise BuildError(f"{grade} price for {title} jumped from {ref} to {price}")
            a = areas.setdefault(aid, {"id": aid})
            a["prices"] = {**a.get("prices", {}), grade: {"price": round(price, 3), "week": week}}
    for grade, need in REQUIRED.items():
        missing = sorted(i for i in need if grade not in areas.get(i, {}).get("prices", {}))
        if missing:
            raise BuildError(f"missing {grade} prices for {', '.join(missing)}")
    for aid, a in areas.items():
        kind, key = aid.split(":")
        a["kind"] = kind
        if kind == "region":
            name, states = REGIONS[key.replace("xCA", "")]
            st = states.split()
            if key == "5xCA":
                name, st = "West Coast except California", [s for s in st if s != "CA"]
            a["name"], a["states"] = name, st
        elif kind == "state":
            a["name"] = next(n for n, c in STATES.items() if c == key)
            a["state"] = key
        else:
            title = next(t for t, v in CITIES.items() if v[0] == key)
            _, name, state, lat, lon = CITIES[title]
            a.update(name=name, state=state, lat=lat, lon=lon, radiusKm=CITY_RADIUS_KM)
    order = {"city": 0, "state": 1, "region": 2}
    return newest, sorted(areas.values(), key=lambda a: (order[a["kind"]], a["id"]))


def read_taxes(path):
    """{"gasoline": {state: $/gal}, "diesel": {...}}, sheet title, from the newest sheet."""
    import openpyxl
    book = openpyxl.load_workbook(path, data_only=True, read_only=True)
    months = {m: i for i, m in enumerate(["January", "February", "March", "April", "May", "June", "July",
                                          "August", "September", "October", "November", "December"], 1)}
    dated = []
    for ws in book.worksheets:
        m = re.match(r"\s*(\w+)\s+(\d{4})", ws.title)
        if m and m.group(1) in months:
            dated.append(((int(m.group(2)), months[m.group(1)]), ws))
    if not dated:
        raise BuildError("tax file: no sheet named like 'July 2026'")
    (year, month), ws = max(dated, key=lambda x: x[0])
    rows = [list(r) for r in ws.iter_rows(values_only=True)]
    cols = None
    for r in rows:
        idx = [i for i, v in enumerate(r) if isinstance(v, str) and v.strip().startswith("Total State")]
        if len(idx) >= 2:
            cols = idx[:2]
            break
    if not cols:
        raise BuildError("tax file: no 'Total State' columns")
    out = {"gasoline": {}, "diesel": {}}
    for r in rows:
        if not isinstance(r[0], str):
            continue
        name = re.sub(r"\[\d+\]", "", r[0]).strip()
        code = STATES.get(name)
        if not code:
            continue
        for fuel, c in zip(("gasoline", "diesel"), cols):
            v = r[c]
            if not isinstance(v, (int, float)) or not (0 <= v <= 1.5):
                raise BuildError(f"tax file: impossible {fuel} tax for {name}: {v!r}")
            out[fuel][code] = round(float(v), 5)
    for fuel in out:
        if len(out[fuel]) != 51:
            raise BuildError(f"tax file: {len(out[fuel])} states for {fuel}, expected 51")
    return out, f"{year}-{month:02d}-01", ws.title.strip()


def read_weights(path):
    """{"gasoline": {state: thousand barrels}, "diesel": {...}}, year."""
    rows = list(csv.DictReader(open(path, newline="", encoding="utf-8-sig")))
    years = [k for k in rows[0] if k.isdigit()]
    out = {"gasoline": {}, "diesel": {}}
    year = None
    for r in rows:
        fuel = {"MGACP": "gasoline", "DFACP": "diesel"}.get(r["MSN"])
        if not fuel or r["State"] not in STATES.values():
            continue
        for y in sorted(years, reverse=True):
            v = (r.get(y) or "").strip()
            if v:
                try:
                    out[fuel][r["State"]] = float(v)
                    year = max(year or y, y)
                    break
                except ValueError:
                    continue
    for fuel in out:
        if len(out[fuel]) < 51 or sum(out[fuel].values()) <= 0:
            raise BuildError(f"fuel use file: only {len(out[fuel])} states for {fuel}")
    return out, year


def region_taxes(taxes, weights):
    """Fuel-sold-weighted average state tax for each region and fuel."""
    out = {"gasoline": {}, "diesel": {}}
    for key, (_, states) in REGIONS.items():
        st = states.split()
        for fuel in out:
            sets = [(key, st)]
            if key == "5" and fuel == "diesel":
                sets = [("5xCA", [s for s in st if s != "CA"])]
            for k, members in sets:
                w = sum(weights[fuel][s] for s in members)
                out[fuel][k] = round(sum(taxes[fuel][s] * weights[fuel][s] for s in members) / w, 5)
    return out


def build(args):
    problems = []
    previous = None
    if args.previous:
        try:
            previous = json.load(open(args.previous))
        except Exception:
            previous = None
    week, areas = build_prices(read_prices(args.gas, args.diesel), previous)
    if previous and previous.get("week", "") > week:
        raise BuildError(f"EIA data ({week}) is older than the published file ({previous['week']})")
    try:
        taxes, as_of, sheet = read_taxes(args.taxes)
        weights, year = read_weights(args.use)
        tax = {
            "asOf": as_of, "sheet": sheet, "source": TAX_URL,
            "what": "Total state taxes and fees per gallon (excise and other state taxes; local taxes not included)",
            "weightsSource": USE_URL, "weightsYear": year,
            "weights": "Transportation use of motor gasoline (MGACP) and distillate fuel (DFACP)",
            "state": taxes, "region": region_taxes(taxes, weights),
            "names": {c: n for n, c in STATES.items()},
        }
    except Exception as e:  # keep the last good tax section
        if not previous or "tax" not in previous:
            raise BuildError(f"tax data: {e}")
        problems.append(f"Tax or fuel-use data could not be read ({e}); the previous tax figures ({previous['tax']['asOf']}) were kept.")
        tax = previous["tax"]
    out = {
        "format": FORMAT,
        "week": week,
        "built": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "sources": {"gasoline": GAS_URL, "diesel": DIESEL_URL,
                    "note": "U.S. Energy Information Administration, weekly retail prices (All Formulations)."},
        "areas": areas,
        "tax": tax,
    }
    return out, problems


def main():
    p = argparse.ArgumentParser()
    for a in ("gas", "diesel", "taxes", "use", "out"):
        p.add_argument("--" + a, required=True)
    p.add_argument("--previous")
    p.add_argument("--problems", default="problems.md")
    args = p.parse_args()
    try:
        out, problems = build(args)
    except BuildError as e:
        open(args.problems, "w").write(f"The gas price file was not updated; the last good one is still published.\n\n- {e}\n")
        print("FAILED:", e)
        sys.exit(1)
    json.dump(out, open(args.out, "w"), indent=1)
    if problems:
        open(args.problems, "w").write("".join(f"- {x}\n" for x in problems))
    n = sum(len(a["prices"]) for a in out["areas"])
    print(f"week {out['week']}: {len(out['areas'])} areas, {n} prices, taxes as of {out['tax']['asOf']}")


if __name__ == "__main__":
    main()
