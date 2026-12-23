"""grab.py 'Title|regex' ... : print up to 3 matching sentences per source (260 chars each)."""
import re, sys, sources
for arg in sys.argv[1:]:
    t, rx = arg.split("|", 1)
    url = t if t.startswith("http") else "https://en.wikipedia.org/wiki/" + t.replace(" ", "_")
    try: d = sources.text(url)
    except Exception as e: print("##", t, "FAILED", e); continue
    print(f"## {d['title']} [{d['lat']},{d['lon']}]")
    n = 0
    for s in re.split(r"(?<=[.!?])\s+", d["text"]):
        if re.search(rx, s, re.I):
            print(" -", s[:260]); n += 1
            if n == 3: break
