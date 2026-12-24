"""Weekly check of each agency's official toll-rate source (.github/workflows/toll-watch.yml).

For every source in tolls/dist/tolls.json it fetches the page or PDF and keeps only the price-like numbers
("$8.10", "12.03"), so a page that changes its layout, cookies or news doesn't count as a change. For the Mass
Pike it also asks the EZDriveMA calculator for one whole trip in each payment type. The fingerprints are compared
with tolls/watch.json, the state when the prices were last checked by hand.

  python3 tools/tolls/watch.py            # compare; writes changes.md when a source changed, exit 0
  python3 tools/tolls/watch.py --write    # after re-checking prices by hand: record the current fingerprints

It never edits prices and never publishes anything: a change only opens an issue with the link.
"""
import hashlib, io, json, os, re, sys, time, urllib.request

ROOT = os.path.join(os.path.dirname(__file__), "..", "..")
DIST = os.path.join(ROOT, "tolls", "dist", "tolls.json")
STATE = os.path.join(ROOT, "tolls", "watch.json")
UA = "FreemanNav-tolls/1.0 (+https://github.com/aidenprograms/freeman-nav)"
PRICE = re.compile(r"\$?\b\d{1,3}\.\d{2}\b")


def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read(), r.headers.get("Content-Type", "")


def prices_in(body, ctype, url):
    if url.lower().endswith(".pdf") or "pdf" in ctype:
        try:
            from pypdf import PdfReader
            text = "\n".join(p.extract_text() or "" for p in PdfReader(io.BytesIO(body)).pages)
        except Exception:
            return "bytes:" + hashlib.sha256(body).hexdigest()
    else:
        text = body.decode("utf-8", "replace")
        text = re.sub(r"<(script|style)\b.*?</\1>", " ", text, flags=re.S | re.I)
        text = re.sub(r"<[^>]+>", " ", text)
    found = sorted(set(m.group(0).lstrip("$") for m in PRICE.finditer(text)))
    return "prices:" + hashlib.sha256(" ".join(found).encode()).hexdigest()[:16] + f" ({len(found)} prices)"


def mass_pike():
    sys.path.insert(0, os.path.dirname(__file__))
    import ma_calculator
    out = []
    for pay in ("ezpass_ma", "ezpass_other", "plate"):
        out.append(f"{pay}={ma_calculator.both_ways('Entry_1', 'Exit_26', pay)}")
    return "calculator 1->26: " + ", ".join(out)


def current():
    data = json.load(open(DIST))
    out = {}
    for a in data["agencies"]:
        for url in a["sources"]:
            if "openstreetmap.org" in url:
                continue
            if url.endswith("/TollCalculator"):
                try:
                    out[url] = mass_pike()
                except Exception as e:
                    out[url] = f"unreachable ({type(e).__name__})"
                continue
            try:
                body, ctype = fetch(url)
                out[url] = prices_in(body, ctype, url)
            except Exception as e:
                out[url] = f"unreachable ({getattr(e, 'code', type(e).__name__)})"
            time.sleep(2)
    return data, out


def main():
    data, now = current()
    if "--write" in sys.argv:
        json.dump(now, open(STATE, "w"), indent=1, sort_keys=True)
        print(f"recorded {len(now)} sources")
        return
    before = json.load(open(STATE)) if os.path.exists(STATE) else {}
    agency_of = {u: a["name"] for a in data["agencies"] for u in a["sources"]}
    changed, unreachable = [], []
    for url, fp in now.items():
        old = before.get(url)
        if fp.startswith("unreachable"):
            unreachable.append(f"- {agency_of[url]}: {url} ({fp})")
        elif old != fp and not (old or "").startswith("unreachable"):
            changed.append(f"- **{agency_of[url]}**: {url}\n  was `{old}`, now `{fp}`")
        elif old != fp:
            changed.append(f"- **{agency_of[url]}** (now readable): {url}\n  `{fp}`")
    report = []
    if changed:
        report += ["The prices on these official toll-rate sources look different from when they were last checked.",
                   "Nothing has been changed in the app. Check each one, update `tools/tolls/make_sources.py` by hand,",
                   "rebuild with `tools/tolls/build.py`, then record the new state with `python3 tools/tolls/watch.py --write`.", ""]
        report += changed
    if unreachable:
        report += ["", "Couldn't read this week (not counted as a change):"] + unreachable
    print("\n".join(report) or "no changes")
    if changed:
        open(os.path.join(ROOT, "changes.md"), "w").write("\n".join(report) + "\n")


if __name__ == "__main__":
    main()
