"""Fetch a list of Wikipedia titles and print title, coordinates and the first N characters of each."""
import sys, sources
n = int(sys.argv[1])
for t in sys.argv[2:]:
    try:
        d = sources.text("https://en.wikipedia.org/wiki/" + t.replace(" ", "_"))
        print(f"## {d['title']} [{d['lat']},{d['lon']}] {len(d['text'])}c\n{d['text'][:n]}\n")
    except Exception as e:
        print("## FAILED", t, e)
