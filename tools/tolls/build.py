"""Check tolls/src/*.json and write the one file the app bundles and downloads: tolls/dist/tolls.json.

Refuses to build when a file is damaged, a price is impossible (negative, over $100 for a car, or more than 3
decimals), dates overlap or run backwards, a point names a price that doesn't exist, an id repeats, or an agency
that was in the last build has gone missing. The app applies the same checks to a downloaded file (TollData.validate).

  python3 tools/tolls/build.py                 # writes tolls/dist/tolls.json
"""
import datetime, json, os, sys

ROOT = os.path.join(os.path.dirname(__file__), "..", "..")
SRC, DIST = os.path.join(ROOT, "tolls", "src"), os.path.join(ROOT, "tolls", "dist")
AGENCIES = ["massdot", "illinois", "skyway", "mta", "panynj", "thruway", "maine", "nh", "itr", "cannonball"]
PAY = ("ezpass_ma", "ipass", "ezpass_other", "none")


def fail(msg):
    sys.exit("tolls: " + msg)


def check_rates(where, r):
    if set(r) != set(PAY):
        fail(f"{where}: payment types {sorted(r)}")
    for k, v in r.items():
        if v is None:
            continue
        if not isinstance(v, (int, float)) or v < 0 or v > 100 or round(v, 2) != v:
            fail(f"{where}: impossible price {k}={v}")


def check_periods(where, periods):
    last_to = None
    for p in periods:
        f = datetime.date.fromisoformat(p["from"])
        t = datetime.date.fromisoformat(p["to"]) if p.get("to") else None
        if t and t < f:
            fail(f"{where}: ends before it starts")
        if last_to and f <= last_to:
            fail(f"{where}: periods overlap")
        last_to = t or datetime.date.max
        if "rates" in p:
            check_rates(where, p["rates"])
        for code_from, row in p.get("matrix", {}).items():
            for code_to, cell in row.items():
                check_rates(f"{where} {code_from}->{code_to}", cell["rates"])


def build():
    out = {"schema": 1, "version": datetime.date.today().isoformat(), "agencies": [], "prices": {}, "systems": {}, "points": []}
    ids = set()
    for a in AGENCIES:
        path = os.path.join(SRC, a + ".json")
        if not os.path.exists(path):
            fail(f"agency {a} is missing")
        try:
            doc = json.load(open(path))
        except ValueError as e:
            fail(f"{a}: damaged file ({e})")
        ag = doc["agency"]
        if ag["id"] != a or ag["status"] not in ("verified", "partial", "unknown"):
            fail(f"{a}: bad agency header")
        datetime.date.fromisoformat(ag["checked"])
        out["agencies"].append(ag)
        for key, periods in doc.get("prices", {}).items():
            check_periods(key, periods)
            out["prices"][key] = periods
        for key, periods in doc.get("systems", {}).items():
            check_periods(key, periods)
            out["systems"][key] = periods
        for p in doc["points"]:
            if p["id"] in ids:
                fail(f"duplicate point {p['id']}")
            ids.add(p["id"])
            if p["price"] is not None and p["price"] not in out["prices"]:
                fail(f"{p['id']}: no price {p['price']}")
            if p.get("system") and p["system"] not in out["systems"]:
                fail(f"{p['id']}: no system {p['system']}")
            if not (-90 <= p["lat"] <= 90 and -180 <= p["lon"] <= 180 and 0 <= p["bearing"] < 360.01 and 0 < p["tolerance"] <= 180):
                fail(f"{p['id']}: bad location or direction")
            if p["price"] is None and p["kind"] == "gantry":
                p = p | {"bothWays": True}   # unknown price, unconfirmed direction: count it either way
            out["points"].append({k: v for k, v in p.items() if k != "osm"} | {"osm": p["osm"]})
    old = os.path.join(DIST, "tolls.json")
    if os.path.exists(old):
        before = {a["id"] for a in json.load(open(old))["agencies"]}
        gone = before - {a["id"] for a in out["agencies"]}
        if gone:
            fail(f"agencies dropped since the last build: {sorted(gone)}")
    os.makedirs(DIST, exist_ok=True)
    with open(old, "w") as f:
        json.dump(out, f, separators=(",", ":"), sort_keys=True)
    print(f"tolls ready: {len(out['agencies'])} agencies, {len(out['points'])} points, {len(out['prices'])} prices,"
          f" {os.path.getsize(old) // 1024} KB")


if __name__ == "__main__":
    build()
