#!/usr/bin/env python3
"""Refuses to ship any voice but The Deceased. Usage: check_app_audio.py path/to/FreemanNav.app (or the .ipa's Payload)."""
import json, pathlib, sys

root = pathlib.Path(sys.argv[1])
AUDIO = {".m4a", ".mp3", ".wav", ".aac", ".caf", ".flac", ".ogg", ".aiff"}
bad, clips = [], []
for f in root.rglob("*"):
    if "598" in f.name or f.name.lower().startswith("voicepack"):
        bad.append(f)
    elif f.suffix.lower() in AUDIO:
        (clips if f.parent.name == "clips" and f.parent.parent.name == "TheDeceased" else bad).append(f)
if bad:
    sys.exit("Audio that must not ship:\n  " + "\n  ".join(map(str, bad)))
packs = list(root.rglob("TheDeceased/manifest.json"))
if len(packs) != 1:
    sys.exit(f"expected one bundled voice, found {len(packs)}")
m = json.loads(packs[0].read_text())
want = {c["file"] for c in m["clips"].values()}
have = {"clips/" + c.name for c in clips}
if m["name"] != "Porch Deep" or len(want) != 244 or want != have:
    sys.exit(f"the bundled voice is not the 244-clip Porch Deep pack: {m.get('name')}, {len(want)} listed, {len(have)} present")
print("bundled voice ok: 244 clips, no other audio")
