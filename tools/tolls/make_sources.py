"""Write tolls/src/<agency>.json: official prices + OpenStreetMap locations, one file per agency.

Prices come only from the agencies' own pages and documents (URLs in each file, checked on CHECKED). Where an
official price could not be read for sure, the price is null ("price unknown") — never a guess. Locations are
OpenStreetMap toll nodes (tools/tolls/osm_points.py) with the bearing of the road through them, so a toll only
counts when a route passes the node in the charged direction.

  python3 tools/tolls/make_sources.py          # rewrites tolls/src/*.json
"""
import json, math, os, re, sys

sys.path.insert(0, os.path.dirname(__file__))
import osm_points as osm  # noqa: E402

ROOT = os.path.join(os.path.dirname(__file__), "..", "..")
SRC = os.path.join(ROOT, "tolls", "src")
CHECKED = "2026-12-23"
PAY = ("ezpass_ma", "ipass", "ezpass_other", "none")


def km(a, b, c, d):
    return 6371 * 2 * math.asin(math.sqrt(math.sin(math.radians(c - a) / 2) ** 2 + math.cos(math.radians(a)) * math.cos(math.radians(c)) * math.sin(math.radians(d - b) / 2) ** 2))


def rates(ezpass_ma, ipass, ezpass_other, none):
    return {"ezpass_ma": ezpass_ma, "ipass": ipass, "ezpass_other": ezpass_other, "none": none}


UNKNOWN = rates(None, None, None, None)


def node_point(p, agency, group, name, road=None, kind="gantry", price=None, bearing=None, tolerance=60, **extra):
    """One OSM node as a toll point. bearing: the charged travel direction (defaults to the road's own direction)."""
    w = p["ways"][0] if p["ways"] else {}
    out = {"id": f"{agency}.{group}.{p['osm']}", "agency": agency, "group": f"{agency}.{group}", "name": name,
           "road": road or w.get("name") or w.get("ref") or "", "lat": round(p["lat"], 6), "lon": round(p["lon"], 6),
           "bearing": round(bearing if bearing is not None else w.get("bearing", 0), 1), "tolerance": tolerance,
           "kind": kind, "price": price, "osm": p["osm"]}
    out.update(extra)
    return out


def write(agency, doc):
    os.makedirs(SRC, exist_ok=True)
    doc["points"].sort(key=lambda p: p["id"])
    with open(os.path.join(SRC, agency + ".json"), "w") as f:
        json.dump(doc, f, indent=1, sort_keys=False)
        f.write("\n")
    print(f"{agency}: {len(doc['points'])} points, {len(doc.get('prices', {}))} prices")


# ---------------------------------------------------------------- MassDOT
def massdot():
    # From MassDOT's EZDriveMA toll calculator (tools/tolls/ma_calculator.py): neighbouring-interchange trips,
    # identical in both directions; the sum over gantries matches the calculator's whole-trip totals.
    pike = {  # zone (mile marker): (name, lat, lon of the zone, E-ZPass MA, out-of-state E-ZPass, Pay By Plate)
        10: ("Lee", 42.2975, -73.2444, 0.25, 0.30, 0.60), 26: ("Blandford", 42.2257, -72.9705, 1.00, 1.15, 1.45),
        40: ("Westfield", 42.1437, -72.7278, 0.30, 0.35, 0.65), 57: ("Ludlow", 42.1600, -72.4191, 0.45, 0.50, 0.80),
        69: ("Warren", 42.1804, -72.2052, 0.55, 0.65, 0.95), 83: ("Charlton", 42.1532, -71.9759, 0.50, 0.60, 0.90),
        104: ("Hopkinton", 42.2496, -71.5866, 0.45, 0.50, 0.80), 109: ("Southborough", 42.2798, -71.5182, 0.25, 0.30, 0.60),
        113: ("Framingham", 42.3098, -71.4353, 0.25, 0.30, 0.60), 120: ("Weston", 42.3313, -71.3231, 0.25, 0.30, 0.60),
        126: ("Newton", 42.3506, -71.2115, 0.35, 0.70, 1.00), 130: ("Brighton", 42.3573, -71.1376, 1.00, 1.25, 1.55),
        131: ("Allston", 42.3514, -71.1125, 0.35, 0.70, 1.00),
    }
    tw = ("Ted Williams Tunnel", 42.3482, -71.0360, 1.50, 1.75, 2.05)
    unknown = {"tobin": ("Tobin Bridge", 42.3712, -71.0635, 0.25), "sumner-callahan": ("Sumner and Callahan Tunnels", 42.3732, -71.0384, 0.1)}
    prices, points = {}, []
    for p in osm.points("ma"):
        if p["tags"].get("highway") != "toll_gantry":
            continue
        zone = min(pike, key=lambda z: km(pike[z][1], pike[z][2], p["lat"], p["lon"]))
        if km(pike[zone][1], pike[zone][2], p["lat"], p["lon"]) < 0.5:
            n, *_, a, b, c = pike[zone]
            key = f"massdot.pike.{zone}"
            prices[key] = [{"from": "2016-10-28", "to": None, "rates": rates(a, b, b, c)}]
            points.append(node_point(p, "massdot", f"pike{zone}", f"Mass Pike, {n} (mile {zone})", "I-90 Mass Pike", price=key, tolerance=45))
            continue
        if km(tw[1], tw[2], p["lat"], p["lon"]) < 0.6:
            key = "massdot.tedwilliams"
            prices[key] = [{"from": "2016-10-28", "to": None, "rates": rates(tw[3], tw[4], tw[4], tw[5])}]
            points.append(node_point(p, "massdot", "tedwilliams", tw[0], "I-90 Ted Williams Tunnel", price=key, tolerance=45))
            continue
        for g, (n, la, lo, r) in unknown.items():
            if km(la, lo, p["lat"], p["lon"]) < r + 0.2:
                points.append(node_point(p, "massdot", g, n, price=None, tolerance=45))
                break
    write("massdot", {
        "agency": {"id": "massdot", "name": "MassDOT (EZDriveMA)", "timeZone": "America/New_York", "checked": CHECKED,
                   "status": "partial",
                   "sources": ["https://www.ezdrivema.com/TollCalculator", "https://www.ezdrivema.com/About-EZDriveMA/TollZoneLocations"],
                   "noTransponder": "Pay By Plate MA price; MassDOT may add fees to an unpaid invoice.",
                   "notes": ["Mass Pike and Ted Williams Tunnel prices from MassDOT's own toll calculator, same in both directions.",
                             "Tobin Bridge, Sumner and Callahan Tunnels: MassDOT publishes no current rate table, so their price is unknown."]},
        "prices": prices, "points": points})


# ---------------------------------------------------------------- Illinois Tollway
def illinois(rates_2026, rates_2027):
    def table(path):
        by = {}
        for t in json.load(open(path))["tollways"]:
            for pl in t["plazas"]:
                by.setdefault(pl["number"], []).append((t["name"], pl["name"], pl["autoRates"], pl["isRamp"]))
        return by
    y26, y27 = table(rates_2026), table(rates_2027)

    def one(variants, field):
        vals = {v[2].get(field) for v in variants}
        return float(vals.pop()) if len(vals) == 1 and None not in vals else None  # variants disagree: unknown

    prices, points, missing = {}, [], set()
    for p in osm.points("il"):
        t = p["tags"]
        if not (t.get("operator", "").startswith("Illinois") or "Toll Plaza" in t.get("name", "")):
            continue
        num = t.get("ref")
        if num not in y26 and num not in y27:
            missing.add(num)
            continue
        key = f"illinois.{num}"
        if key not in prices:
            periods = []
            if num in y26:
                ip, po = one(y26[num], "ipass"), one(y26[num], "payOnline")
                periods.append({"from": "2012-01-01", "to": "2026-12-31", "rates": rates(ip, ip, ip, po)})
            if num in y27:
                ip, po = one(y27[num], "ipass"), one(y27[num], "payOnline")
                periods.append({"from": "2027-01-01", "to": None, "rates": rates(ip, ip, ip, po)})
            prices[key] = periods
        names = {v[1] for v in (y27.get(num) or y26.get(num))}
        tollway = (y27.get(num) or y26.get(num))[0][0]
        name = names.pop() if len(names) == 1 else t.get("name") or f"Plaza {num}"
        ramp = all(v[3] for v in (y27.get(num) or y26.get(num)))
        # A ramp booth counts only when the route is on the ramp: mainline traffic often passes 15-25 m away.
        extra = {"radius": 10} if ramp else {}
        points.append(node_point(p, "illinois", f"plaza{num}", name, tollway, price=key, tolerance=45, plaza=num, **extra))
    # OpenStreetMap maps these two mainline plazas on one carriageway only, but the Tollway charges both directions
    # there. Each added point sits on the other carriageway's OSM way, level with the mapped gantries.
    for num, lat, lon, bearing, way in [("5", 42.233359, -88.853098, 89.6, 72851227), ("7", 42.167982, -88.589947, 294.0, 89908528)]:
        name = {v[1] for v in y27[num]}.pop()
        points.append({"id": f"illinois.plaza{num}.way{way}", "agency": "illinois", "group": f"illinois.plaza{num}", "name": name,
                       "road": "Jane Addams Memorial Tollway", "lat": lat, "lon": lon, "bearing": bearing, "tolerance": 45,
                       "kind": "gantry", "price": f"illinois.{num}", "osm": None, "plaza": num,
                       "note": f"Other direction of the same plaza; OSM way {way} (no gantry node mapped there)."})
    write("illinois", {
        "agency": {"id": "illinois", "name": "Illinois Tollway", "timeZone": "America/Chicago", "checked": CHECKED, "status": "verified",
                   "sources": ["https://agency.illinoistollway.com/toll-rates",
                               "https://agency.illinoistollway.com/documents/d/guest/2027-auto-truck-rates_web_1126"],
                   "noTransponder": "Pay By Plate price (pay online within 14 days); an unpaid toll becomes an invoice at a higher price.",
                   "notes": ["E-ZPass from any state pays the I-PASS price.",
                             "New prices start 2027-01-01; each plaza is priced by the date and time it is passed.",
                             "Where one plaza number has two ramps at different prices, that ramp's price is unknown."]},
        "prices": prices, "points": points})
    return missing


# ---------------------------------------------------------------- Chicago Skyway
def skyway():
    key = "skyway.mainline"
    prices = {key: [{"from": "2026-01-01", "to": "2026-12-31", "rates": rates(8.10, 8.10, 8.10, 8.10)},
                    {"from": "2027-01-01", "to": None, "rates": rates(8.50, 8.50, 8.50, 8.50)}]}
    points = [node_point(p, "skyway", "plaza", "Chicago Skyway", "I-90 Chicago Skyway", price=key, tolerance=45)
              for p in osm.points("il") if p["tags"].get("operator", "").startswith("Skyway")]
    write("skyway", {
        "agency": {"id": "skyway", "name": "Chicago Skyway", "timeZone": "America/Chicago", "checked": CHECKED, "status": "verified",
                   "sources": ["https://www.chicagoskyway.org/toll-information"],
                   "noTransponder": "Cash and credit cards are taken at the plaza at the same price.",
                   "notes": ["Two-axle price is the same at all hours."]},
        "prices": prices, "points": points})


# ---------------------------------------------------------------- New York City: MTA, Port Authority, congestion zone, Thruway
MTA = {  # crossing: (name, [osm ids], price key, charged bearing or None for both directions)
    "whitestone": ("Bronx-Whitestone Bridge", [5621394552, 5625268284], "major", None),
    "throgs": ("Throgs Neck Bridge", [471826001, 9930617555], "major", None),
    "rfk": ("Robert F. Kennedy Bridge", [13703746579, 5676585296, 5676585297, 471244278, 5676585293], "major", None),
    "qmt": ("Queens Midtown Tunnel", [588166448, 11942111775, 11942111841, 6166413695, 6166413696], "major", None),
    "carey": ("Hugh L. Carey Tunnel", [2012177083, 4149947889, 4916899612], "major", None),
    "verrazzano": ("Verrazzano-Narrows Bridge", [1934649422, 5037335662, 5621353068, 5995466184, 10566120938, 10566120939, 10566120940], "major", 284),
    "henryhudson": ("Henry Hudson Bridge", [60915162, 6057046159], "henryhudson", None),
    "crossbay": ("Cross Bay Veterans Memorial Bridge", [42855699, 278209325], "rockaway", None),
    "marinepkwy": ("Marine Parkway-Gil Hodges Memorial Bridge", [8422084018, 8422084019], "rockaway", None),
}
PANYNJ = {  # all charged entering New York only
    "gwb": ("George Washington Bridge", [7921992357, 9928488632, 14119432859]),
    "lincoln": ("Lincoln Tunnel", [103856544]),
    "holland": ("Holland Tunnel", [599062332, 10853963159, 10853963168]),
    "goethals": ("Goethals Bridge", [11751864992, 14180288457]),
    "bayonne": ("Bayonne Bridge", [9198067008, 9198067009]),
    "outerbridge": ("Outerbridge Crossing", [5621430456, 10675935105]),
}


def new_york():
    nodes = {p["osm"]: p for k in ("ny", "nj") for p in osm.points(k)}
    # MTA: E-ZPass price is for New York CSC tags only; every other tag pays the Tolls by Mail price.
    mta_prices = {"mta.major": (7.46, 12.03), "mta.henryhudson": (3.42, 8.87), "mta.rockaway": (2.80, 6.02)}
    prices = {k: [{"from": "2026-01-04", "to": None, "rates": rates(m, m, m, m), "nyRate": e}] for k, (e, m) in mta_prices.items()}
    points, used = [], set()
    for g, (name, ids, pk, charged) in MTA.items():
        for i in ids:
            p = nodes[i]
            points.append(node_point(p, "mta", g, name, price="mta." + pk, bearing=charged, tolerance=60 if charged else 45))
            used.add(i)
    # Congestion Relief Zone entry gantries: MTA nodes in Manhattan below 61st St that aren't crossings.
    for i, p in nodes.items():
        op = p["tags"].get("operator", "")
        if i in used or "Metropolitan Trans" not in op:
            continue
        if 40.69 < p["lat"] < 40.775 and -74.03 < p["lon"] < -73.955:
            points.append(node_point(p, "mta", "crz", "Manhattan congestion zone", kind="zone", price=None, tolerance=60))
    write("mta", {
        "agency": {"id": "mta", "name": "MTA Bridges and Tunnels", "timeZone": "America/New_York", "checked": CHECKED, "status": "verified",
                   "sources": ["https://www.mta.info/fares-and-tolls/bridges-and-tunnels/tolls-by-vehicles"],
                   "noTransponder": "Tolls by Mail price.",
                   "notes": ["The lower E-ZPass price is for New York E-ZPass accounts only; E-ZPass MA, I-PASS and other tags pay the Tolls by Mail price.",
                             "The Verrazzano-Narrows Bridge charges westbound (into Staten Island) only.",
                             "Manhattan's congestion zone charge is not included: the trip shows that it enters the zone."]},
        "prices": prices, "points": points})

    pa = "panynj.crossing"
    peak = [{"days": [1, 2, 3, 4, 5], "start": "06:00", "end": "10:00"}, {"days": [1, 2, 3, 4, 5], "start": "16:00", "end": "20:00"},
            {"days": [6, 7], "start": "11:00", "end": "21:00"}]
    pa_prices = {pa: [{"from": "2026-01-04", "to": None, "rates": rates(16.79, 16.79, 16.79, 23.30), "peakHours": peak,
                       "nyNjRates": {"offPeak": 14.79, "peak": 16.79}}]}
    pa_points = []
    for g, (name, ids) in PANYNJ.items():
        for i in ids:
            p = nodes[i]
            pa_points.append(node_point(p, "panynj", g, name, price=pa, tolerance=60))
    write("panynj", {
        "agency": {"id": "panynj", "name": "Port Authority of NY & NJ", "timeZone": "America/New_York", "checked": CHECKED, "status": "verified",
                   "sources": ["https://www.panynj.gov/bridges-tunnels/en/tolls.html"],
                   "noTransponder": "Tolls by Mail price.",
                   "notes": ["Charged entering New York only.",
                             "E-ZPass discounts are for New York and New Jersey accounts only, so E-ZPass MA, I-PASS and other tags pay the peak E-ZPass price at all hours."]},
        "prices": pa_prices, "points": pa_points})

    thruway = [node_point(p, "thruway", "newrochelle" if km(40.9289, -73.7664, p["lat"], p["lon"]) < 0.3 else "thruway",
                          "New Rochelle toll (New England Thruway)" if km(40.9289, -73.7664, p["lat"], p["lon"]) < 0.3 else "New York State Thruway",
                          price=None, tolerance=45)
               for p in nodes.values() if p["tags"].get("operator", "").startswith("New York State Thruway")]
    write("thruway", {
        "agency": {"id": "thruway", "name": "New York State Thruway", "timeZone": "America/New_York", "checked": CHECKED, "status": "unknown",
                   "sources": ["https://www.thruway.ny.gov/travelers/tolls/schedules/ezpassbarrier.html"],
                   "noTransponder": "Tolls by Mail price.",
                   "notes": ["The Thruway's published schedules give New York E-ZPass discounts; standard prices for other E-ZPass tags and Tolls by Mail could not be read from an official document, so Thruway prices are unknown."]},
        "prices": {}, "points": thruway})


# ---------------------------------------------------------------- Maine Turnpike
MAINE_EXITS = ["7", "19", "25", "32", "35", "36", "42", "44", "45", "46", "47", "48", "52", "53", "63", "67", "75", "80", "86", "102"]
# Class 1 chart, row "York (7)": cash then Maine Turnpike E-ZPass account price, for each exit from Wells (19) to
# West Gardiner (102) in order (York itself is not a column). E-ZPass prices rise with distance and 67/75/80/86 share
# one price, as the chart's note says (paid at New Gloucester): the structure checks out.
MAINE_YORK_ROW = ("4.00 0.95 4.00 1.45 4.00 1.95 4.00 2.20 4.00 2.25 4.00 2.80 5.00 2.95 4.00 3.00 4.00 3.10 4.00 3.20 "
                  "4.00 3.30 5.00 3.55 4.00 3.60 4.00 4.00 6.25 5.40 6.25 5.40 6.25 5.40 6.25 5.40 8.00 6.70")


def maine():
    nums = [float(x) for x in MAINE_YORK_ROW.split()]
    pairs = list(zip(nums[0::2], nums[1::2]))
    exits = MAINE_EXITS[1:]
    assert len(pairs) == len(exits) == 19, len(pairs)
    assert all(pairs[i][1] <= pairs[i + 1][1] for i in range(len(pairs) - 1)), "E-ZPass prices should rise with distance"
    assert len({pairs[exits.index(c)] for c in ("67", "75", "80", "86")}) == 1, "exits paid at New Gloucester share one price"
    row = dict(zip(exits, pairs))
    matrix = {"7": {code: {"rates": rates(c, c, c, c), "maineAccount": e} for code, (c, e) in row.items()}}
    q = 'area["ISO3166-2"="US-ME"]->.a;way["highway"="motorway"]["ref"~"I 95"](area.a)->.m;node(w.m)["highway"="motorway_junction"];out body;'
    junctions = [(e["tags"]["ref"], e["lat"], e["lon"]) for e in osm._query("[out:json][timeout:120];" + q)["elements"] if e["tags"].get("ref") in MAINE_EXITS]
    barriers = {"7": (43.1803, -70.6487, "York"), "67": (43.9358, -70.3349, "New Gloucester"), "102": (44.1904, -69.8498, "West Gardiner")}
    points = []
    for p in osm.points("me"):
        if not p["ways"] or p["ways"][0]["highway"] not in ("motorway", "motorway_link"):
            continue
        code = next((c for c, (la, lo, _) in barriers.items() if km(la, lo, p["lat"], p["lon"]) < 0.4), None)
        if code:
            name = f"{barriers[code][2]} toll"
        else:
            j = min(junctions, key=lambda j: km(j[1], j[2], p["lat"], p["lon"]))
            # 1.5 km: exit 44's gantries sit on the I-295 connector about 1.1 km from the junction node.
            w = p["ways"][0]
            off_mainline = w["highway"] == "motorway_link" or "I 95" not in (w.get("ref") or "")
            if km(j[1], j[2], p["lat"], p["lon"]) > 1.5 or not off_mainline:
                continue
            code = "44" if j[0] in ("44", "45") and (w.get("ref") or "").startswith("I 295") else j[0]   # the I-295 connector in Scarborough is exit 44
            name = f"Exit {code} toll"
        ramp = {} if code in barriers else {"radius": 10}   # exit booths are on ramps beside the mainline
        points.append(node_point(p, "maine", f"exit{code}", name, "I-95 Maine Turnpike", kind="ticket", price=None,
                                 tolerance=45, system="maine", code=code, **ramp))
    write("maine", {
        "agency": {"id": "maine", "name": "Maine Turnpike", "timeZone": "America/New_York", "checked": CHECKED, "status": "partial",
                   "sources": ["https://maineturnpike.com/Traveler-Services/Tolls",
                               "https://maineturnpike.com/getattachment/46204781-2f7f-45e2-a267-bb905aee820d/AllClassesCashE-ZPassComparison-2025_Part1.pdf"],
                   "noTransponder": "Cash at the plaza; the Turnpike does not send bills.",
                   "notes": ["Priced for trips entering at York (from New Hampshire or York); other Maine trips show price unknown.",
                             "The lower E-ZPass price is for Maine Turnpike accounts only; other E-ZPass tags pay the cash price."]},
        "systems": {"maine": [{"from": "2021-11-01", "to": None, "matrix": matrix}]},
        "prices": {}, "points": points})


# ---------------------------------------------------------------- Unknown-price agencies (located only)
def located_only():
    nh = [node_point(p, "nh", "turnpike", p["tags"].get("name") or "New Hampshire Turnpike toll", price=None, tolerance=45)
          for p in osm.points("nh") if p["ways"] and p["ways"][0]["highway"] in ("motorway", "motorway_link", "trunk", "primary")]
    write("nh", {"agency": {"id": "nh", "name": "New Hampshire Turnpikes", "timeZone": "America/New_York", "checked": CHECKED, "status": "unknown",
                            "sources": ["https://www.dot.nh.gov/navigating-nh/highways-and-toll-roads/turnpike-systems"],
                            "notes": ["NHDOT's rate page refuses automated readers, so New Hampshire prices are unknown."]},
                 "prices": {}, "points": nh})
    itr = [node_point(p, "itr", "tollroad", "Indiana Toll Road", price=None, tolerance=45)
           for p in osm.points("in") if p["lat"] > 41.45 and p["ways"] and p["ways"][0]["highway"] in ("motorway", "motorway_link")]
    write("itr", {"agency": {"id": "itr", "name": "Indiana Toll Road", "timeZone": "America/Chicago", "checked": CHECKED, "status": "unknown",
                             "sources": ["https://www.indianatollroad.org/toll-calculator/rates/"],
                             "notes": ["The Indiana Toll Road's rate page refuses automated readers, so its prices are unknown."]},
                  "prices": {}, "points": itr})
    cannonball = [node_point(p, "cannonball", "bridge", "Wabash Cannonball Bridge (St. Francisville)", price=None, tolerance=180)
                  for p in osm.points("il") if km(38.5967, -87.6455, p["lat"], p["lon"]) < 2]
    write("cannonball", {"agency": {"id": "cannonball", "name": "Wabash Cannonball Bridge", "timeZone": "America/Chicago", "checked": CHECKED,
                                    "status": "unknown", "sources": ["https://www.openstreetmap.org/node/%d" % cannonball[0]["osm"]] if cannonball else [],
                                    "notes": ["A privately run toll bridge between St. Francisville, Illinois and Indiana, about 14 miles from Mount Carmel. No official price list was found."]},
                         "prices": {}, "points": cannonball})


if __name__ == "__main__":
    scratch = sys.argv[1] if len(sys.argv) > 1 else "/private/tmp/claude-501/s/886879821423/scratchpad/toll"
    massdot()
    print("Illinois plaza numbers in OSM with no official price:", illinois(os.path.join(scratch, "il_rates_118613.json"), os.path.join(scratch, "il_rates_220355.json")))
    skyway()
    new_york()
    maine()
    located_only()
