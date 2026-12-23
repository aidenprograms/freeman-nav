"""patch.py FILE PATCH.json : PATCH is {"story-id": {"field": "new text", ...}, ...}; replaces one-line fields."""
import json, re, sys
path, patch = sys.argv[1], json.load(open(sys.argv[2]))
s = open(path, encoding="utf-8").read()
for sid, fields in patch.items():
    m = re.search(r"(## %s\n.*?)(?=\n## |\Z)" % re.escape(sid), s, re.S)
    if not m: sys.exit(f"no story {sid}")
    blk = m.group(1); new = blk
    for f, text in fields.items():
        new, n = re.subn(r"(?m)^%s: .*$" % re.escape(f), lambda _: f"{f}: {text}", new)
        if n != 1:
            new = new.rstrip("\n") + f"\n{f}: {text}"
    s = s.replace(blk, new)
open(path, "w", encoding="utf-8").write(s)
print("patched", len(patch))
