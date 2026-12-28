"""Stories: parse, check and publish.

Source files: stories/src/<region>.txt, one block per story:

    ## boston-molasses
    title: The Molasses Flood
    where: 42.3685, -71.0559        (lat, lon)
    radius: 900                     (meters)
    category: history               (water industry transport land people places sports history crossing)
    kind: story                     (story | opening | arrival | crossing; default story)
    quality: 0.9                    (0-1)
    visible: no                     (yes if it says something can be seen; daylight only)
    headings: 0, 90                 (optional: only when travelling within 60 degrees of these)
    mode: any                       (road | rail | any)
    sources: URL ; URL
    long: About 40 seconds of text. Sentences end with . ! or ?
    short: About 15 seconds.
    link other-id: A true, sourced sentence said before this story when it follows other-id.

Checks (the separate fact-check pass):
  * structure, coordinates, lengths (long 60-130 words, short 20-50)
  * no direction words in road stories (left right turn exit merge ahead ...)
  * every number and every capitalized name in the text appears in the cached sources;
    anything unsupported marks the story "unsupported" and it is not published.
Output: --out DIR gets manifest.json, one <region>.json per region (the story-data branch), and
story-lines.txt, the recording script for a voice pack (every line with its ID).
"""
import argparse, datetime, glob, json, os, re, sys
sys.path.insert(0, os.path.dirname(__file__))
import sources

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
CATEGORIES = {"water", "industry", "transport", "land", "people", "places", "sports", "history", "crossing"}
BANNED = re.compile(r"\b(left|rights?|turn|turns|turned|turning|exit|exits|exited|exiting|merge|merges|merged|merging|mergers?|ahead)\b", re.I)
REGIONS = {
    "boston": "Boston", "cambridge": "Cambridge", "metrowest": "Cambridge to Wellesley",
    "wabash": "Mount Carmel and Wabash County", "gibson": "Princeton and Gibson County", "evansville": "Evansville",
    "triroads": "Mount Carmel, Princeton and Evansville roads", "amtrak-il": "Amtrak: Effingham to Chicago",
}
# Words that may be capitalized without being names.
COMMON = set("""I A An The This That These Those It Its In On At By For From Of To And But Or So If When While After Before
Then There Here He She They We You His Her Their Our Your Who What Where Why How Today Now Later Once Some Most Many Every Each
No Not Yes One Two Three Four Five Six Seven Eight Nine Ten First Second Third Last Next Few Half Its Also Still Even Only Just
January February March April May June July August September October November December Monday Tuesday Wednesday Thursday Friday
Saturday Sunday Legend Locals Nobody Nothing Everyone Everything Somewhere Instead Back Up Down Over Under Inside Outside Out
Within Without Across Along Around Through Since Until Because Though Although Mr Mrs Dr Saint St Mount Lake River Street Avenue
Road Hall House Park Square Bridge College University School Church Building Tower Station Line Island Hill Hills Pond Falls
Fort City Town County State North South East West American Americans""".split())

# Ordinary English words (sentence-initial capitals that aren't names). CI installs wamerican for this.
DICT = set()
for _p in ("/usr/share/dict/words", "/usr/share/dict/american-english"):
    if os.path.exists(_p):
        DICT = {w.strip().lower() for w in open(_p, encoding="utf-8", errors="ignore") if w.strip() and w[0].islower()}
        break

def _ordinary(w):
    w = re.sub(r"'(ve|re|ll|d|s|t)$", "", w)
    if w in DICT: return True
    for suf, add in (("ies", "y"), ("es", ""), ("s", ""), ("ed", ""), ("ed", "e"), ("d", ""), ("ing", ""), ("ing", "e")):
        if w.endswith(suf) and w[: -len(suf)] + add in DICT: return True
    return False

def parse(path):
    region = os.path.splitext(os.path.basename(path))[0]
    out, cur = [], None
    for raw in open(path, encoding="utf-8"):
        line = raw.rstrip("\n")
        if line.startswith("## "):
            cur = {"id": line[3:].strip(), "region": region, "links": {}}
            out.append(cur)
        elif cur is not None and ":" in line and not line.startswith(" "):
            k, v = line.split(":", 1)
            k, v = k.strip(), v.strip()
            if k.startswith("link "):
                cur["links"][k[5:].strip()] = v
            else:
                cur[k] = v
        elif cur is not None and line.startswith(" ") and cur:
            last = list(cur)[-1]
            cur[last] = (cur[last] + " " + line.strip()).strip()
    return out

def jokes():
    """stories/jokes.txt: The Deceased's asides, kept apart from the sourced text and never checked as facts."""
    out = {}
    for line in open(os.path.join(ROOT, "stories", "jokes.txt"), encoding="utf-8"):
        if "|" not in line or line.startswith("#"): continue
        k, v = (x.strip() for x in line.split("|", 1))
        if BANNED.search(v): sys.exit(f"jokes.txt: {k}: direction word in: {v}")
        if k in SOLEMN: sys.exit(f"jokes.txt: {k} is told straight, no jokes")
        out[k] = v
    return out

# Deaths, disasters, war dead, slavery and the communities that lived through it.
SOLEMN = {"boston-molasses", "boston-massacre", "boston-shaw", "boston-marathon", "cambridge-widener", "cambridge-memorial-hall", "evansville-1937-flood",
          "evansville-lst-325", "evansville-shipyard", "evansville-angel-mounds", "gibson-lyles-station", "gibson-lyles-school", "gibson-hazleton",
          "metrowest-natick", "wabash-tornado-1877", "wabash-hinde", "wabash-coronado", "wabash-earthquake"}

def anywhere(now):
    """Openings and arrivals that fit any trip (stories/lines.json)."""
    d = json.load(open(os.path.join(ROOT, "stories", "lines.json"), encoding="utf-8"))
    out = []
    for kind in ("opening", "arrival"):
        for i, t in enumerate(d[kind]):
            if BANNED.search(t): sys.exit(f"lines.json: direction word in: {t}")
            out.append({"id": f"any-{kind}-{i}", "kind": kind, "title": "The Deceased", "area": "", "lat": 0, "lon": 0, "radius": 20000,
                        "category": "places", "long": sentences(t), "short": sentences(t), "sources": [], "check": "joke", "review": "unreviewed",
                        "quality": 0.5, "visible": False, "mode": "any"})
    return {"v": 1, "region": "anywhere", "built": now, "bbox": [-90, -180, 90, 180],
            "license": "Jokes, not facts. CC BY-SA 4.0, CorpseGPS contributors.", "stories": out}

def sentences(t):
    return [s.strip() for s in re.split(r"(?<=[.!?])(?<!\b[A-HJ-Z]\.)(?<!\b(?:St|Mt|Dr|Mr)\.)(?<!\bof I\.)\s+(?=[A-Z0-9\"'])", t.strip()) if s.strip()]

def words(t):
    return len(re.findall(r"[A-Za-z0-9']+", t))

def claims(text):
    """Numbers and capitalized names (not sentence-initial common words) the sources must contain."""
    found = set()
    for n in re.findall(r"\b\d[\d,]*(?:\.\d+)?\b", text):
        found.add(n.replace(",", ""))
    for s in sentences(text):
        toks = re.findall(r"[A-Za-z][A-Za-z'\.-]*", s)
        for i, w in enumerate(toks):
            w = w.strip(".'-")
            if not w or not w[0].isupper() or w in COMMON:
                continue
            if w.endswith("'s"): w = w[:-2]
            if i == 0 and (w.lower() in {x.lower() for x in COMMON} or _ordinary(w.lower())): continue
            found.add(w)
    return found

def check(st, cache_only=False):
    problems, unsupported = [], []
    for k in ("title", "where", "radius", "category", "long", "short"):
        if not st.get(k): problems.append(f"missing {k}")
    if problems: return problems, unsupported
    try:
        lat, lon = [float(x) for x in st["where"].split(",")]
        assert 24 < lat < 50 and -125 < lon < -66
    except Exception:
        problems.append("bad where")
    if st.get("category") not in CATEGORIES: problems.append("bad category " + st.get("category", ""))
    kind = st.get("kind", "story")
    lw, sw = words(st["long"]), words(st["short"])
    if kind == "story":
        if not (60 <= lw <= 130): problems.append(f"long version is {lw} words (60-130)")
        if not (20 <= sw <= 50): problems.append(f"short version is {sw} words (20-50)")
    if st.get("mode", "any") != "rail":
        for part in [st["long"], st["short"], *st["links"].values()]:
            bad = BANNED.findall(part)
            if bad: problems.append(f"direction words {bad}")
    srcs = [u.strip() for u in st.get("sources", "").split(";") if u.strip()]
    if kind in ("story", "crossing") and not srcs: problems.append("no sources")
    corpus = ""
    for u in srcs:
        try:
            corpus += " " + sources.norm(sources.text(u)["text"])
        except Exception as e:
            problems.append(f"source unavailable {u}: {e}")
    if srcs and corpus.strip():
        plain = corpus.replace(",", "")
        text = " ".join([st["long"], st["short"], *st["links"].values()])
        for c in sorted(claims(text)):
            cl = sources.norm(c)
            if cl.replace(",", "") in plain: continue
            if re.fullmatch(r"\d+", cl) and _number_words(int(cl)) in corpus: continue
            unsupported.append(c)
    return problems, unsupported

def _number_words(n):
    w = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty".split()
    return w[n] if n < len(w) else f"\0{n}"

def credit(url):
    if "wikipedia.org" in url: return "CC BY-SA 4.0 (Wikipedia)"
    if "wikidata.org" in url: return "CC0 (Wikidata)"
    if any(h in url for h in ("nps.gov", "usgs.gov", "loc.gov", "chroniclingamerica", ".gov/")): return "Public domain (U.S. government)"
    return "Facts from this source; text written for CorpseGPS"

def to_story(st, status):
    lat, lon = [float(x) for x in st["where"].split(",")]
    srcs = [u.strip() for u in st.get("sources", "").split(";") if u.strip()]
    out = {
        "id": st["id"], "kind": st.get("kind", "story"), "title": st["title"], "area": REGIONS.get(st["region"], st["region"]),
        "lat": lat, "lon": lon, "radius": float(st["radius"]), "category": st["category"],
        "long": sentences(st["long"]), "short": sentences(st["short"]),
        "sources": [{"title": sources.text(u).get("title") or u, "url": u, "license": credit(u)} for u in srcs],
        "check": status, "review": "unreviewed", "quality": float(st.get("quality", 0.5)),
        "visible": st.get("visible", "no").lower() == "yes", "mode": st.get("mode", "any"),
    }
    if st.get("headings"): out["headings"] = [float(x) for x in st["headings"].split(",")]
    if st.get("months"): out["months"] = [int(x) for x in st["months"].split(",")]
    if st["links"]: out["links"] = st["links"]
    if JOKES.get(st["id"]): out["joke"] = JOKES[st["id"]]
    return out

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out")
    ap.add_argument("--region")
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args()
    files = sorted(glob.glob(os.path.join(ROOT, "stories", "src", "*.txt")))
    if a.region: files = [f for f in files if os.path.basename(f) == a.region + ".txt"]
    global JOKES
    JOKES = jokes()
    all_ok, published, held, ids = True, {}, [], set()
    for f in files:
        for st in parse(f):
            if st["id"] in ids: print(f"{st['id']}: duplicate id"); all_ok = False
            ids.add(st["id"])
            problems, unsupported = check(st)
            status = "checked" if not unsupported else "unsupported"
            if problems or unsupported:
                print(f"{st['id']}: " + "; ".join(problems + ([f"not in sources: {', '.join(unsupported)}"] if unsupported else [])))
            if problems:
                all_ok = False; held.append(st["id"]); continue
            if unsupported:
                held.append(st["id"]); continue
            published.setdefault(st["region"], []).append(to_story(st, status))
    for st_list in published.values():
        known = {s["id"] for s in st_list}
        for s in st_list:
            if "links" in s: s["links"] = {k: v for k, v in s["links"].items() if k in ids}
    counts = {r: sum(1 for s in v if s["kind"] == "story") for r, v in published.items()}
    print("stories ready:", counts, "total", sum(counts.values()), "| held back:", len(held))
    if a.out:
        os.makedirs(a.out, exist_ok=True)
        now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        regions = []
        for r, st_list in sorted(published.items()):
            lats = [s["lat"] for s in st_list]; lons = [s["lon"] for s in st_list]
            pad = 0.15
            bbox = [min(lats) - pad, min(lons) - pad, max(lats) + pad, max(lons) + pad]
            doc = {"v": 1, "region": r, "built": now, "bbox": bbox,
                   "license": "Story text CC BY-SA 4.0, CorpseGPS contributors; sources credited per story.", "stories": st_list}
            json.dump(doc, open(os.path.join(a.out, r + ".json"), "w"), separators=(",", ":"))
            regions.append({"id": r, "name": REGIONS.get(r, r), "bbox": bbox, "stories": len(st_list), "built": now})
        doc = anywhere(now)
        json.dump(doc, open(os.path.join(a.out, "anywhere.json"), "w"), separators=(",", ":"))
        regions.append({"id": "anywhere", "name": "Openings and arrivals", "bbox": doc["bbox"], "stories": 0, "built": now})
        json.dump({"v": 1, "built": now, "regions": regions}, open(os.path.join(a.out, "manifest.json"), "w"), indent=1)
        # Recording script for a voice pack: every line with its ID (same format as NavCore StoryScript.export).
        rows = {}
        for st_list in published.values():
            for s in st_list:
                for frm, text in (s.get("links") or {}).items():
                    rows.setdefault(f"story.{s['id']}.link.{frm}", text)
                if s.get("joke"): rows[f"story.{s['id']}.joke"] = s["joke"]
                for v in ("long", "short"):
                    for i, text in enumerate(s[v]):
                        rows.setdefault(f"story.{s['id']}.{v}.{i}", text)
        clean = lambda t: t.replace("\t", " ").replace("\n", " ")
        with open(os.path.join(a.out, "story-lines.txt"), "w") as f:
            f.write("# id\ttext\n" + "".join(f"{k}\t{clean(rows[k])}\n" for k in sorted(rows)))
    sys.exit(0 if all_ok else 1)

if __name__ == "__main__":
    main()
