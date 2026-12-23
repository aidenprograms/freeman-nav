"""Fetch and cache story sources as plain text, for writing and for the fact check.

Wikipedia/Wikidata through the official API (User-Agent names the app and repo, per the API etiquette);
other pages (NPS, USGS, Library of Congress) as HTML stripped to text. Cache: tools/stories/.cache (not committed).
"""
import hashlib, html, json, os, re, sys, time, urllib.parse, urllib.request

UA = "FreemanNav-stories/1.0 (+https://github.com/aidenprograms/freeman-nav)"
CACHE = os.path.join(os.path.dirname(__file__), ".cache")

def _get(url):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read().decode("utf-8", "replace")

def _wiki_title(url):
    m = re.match(r"https?://en\.wikipedia\.org/wiki/(.+)", url)
    return urllib.parse.unquote(m.group(1)).replace("_", " ") if m else None

def text(url, refresh=False):
    """Plain text of a source page (cached)."""
    os.makedirs(CACHE, exist_ok=True)
    path = os.path.join(CACHE, hashlib.sha1(url.encode()).hexdigest() + ".json")
    if os.path.exists(path) and not refresh:
        return json.load(open(path))
    title = _wiki_title(url)
    if title:
        q = urllib.parse.urlencode({"action": "query", "prop": "extracts|coordinates", "explaintext": 1, "redirects": 1,
                                    "titles": title, "format": "json", "formatversion": 2})
        d = json.loads(_get("https://en.wikipedia.org/w/api.php?" + q))
        page = d["query"]["pages"][0]
        c = (page.get("coordinates") or [{}])[0]
        out = {"url": url, "title": page.get("title"), "text": page.get("extract", ""), "lat": c.get("lat"), "lon": c.get("lon")}
    else:
        raw = _get(url)
        raw = re.sub(r"(?is)<(script|style|nav|header|footer)[^>]*>.*?</\1>", " ", raw)
        t = html.unescape(re.sub(r"(?s)<[^>]+>", " ", raw))
        out = {"url": url, "title": url, "text": re.sub(r"\s+", " ", t).strip(), "lat": None, "lon": None}
    json.dump(out, open(path, "w"))
    time.sleep(0.2)
    return out

def norm(s):
    s = s.lower().replace("\u2019", "'").replace("\u2013", "-").replace("\u2014", "-")
    return re.sub(r"\s+", " ", s)

if __name__ == "__main__":
    # python3 tools/stories/sources.py URL [grep-pattern]   -> intro (first 900 chars) or matching sentences
    d = text(sys.argv[1])
    print(d["title"], d["lat"], d["lon"], len(d["text"]), "chars")
    if len(sys.argv) > 2:
        for s in re.split(r"(?<=[.!?])\s+", d["text"]):
            if re.search(sys.argv[2], s, re.I): print(" -", s[:400])
    else:
        print(d["text"][:900])
