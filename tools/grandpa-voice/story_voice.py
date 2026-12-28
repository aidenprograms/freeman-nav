#!/usr/bin/env python3
"""Records the stories in The Deceased's voice, checks every line by listening to it, and packs them by region.

  story_voice.py plan   --stories DIR --have DIR --out todo.tsv [--limit N]   lines with no good recording of their current text
  story_voice.py render todo.tsv OUT --shard i/n [--minutes M]               render, check, retry; OUT/clips/*.m4a and OUT/result-i.json
  story_voice.py pack   --stories DIR --have DIR --new DIR --out DIR          one <region>.zip and voices.json

DIR of stories holds <region>.json files. --have holds the published <region>.zip files. A clip's name is a fingerprint of
its text and the voice's version, so changed text is always recorded again and an old recording is never played for it."""
import argparse, concurrent.futures, glob, hashlib, io, json, os, pathlib, re, subprocess, sys, time, zipfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check import compare, muddy, words
from spoken import spoken

VOICE = "deceased-1"          # change when his voice changes: everything is recorded again
CHECK = 4                     # change when the listening check changes: lines that failed get another chance
TRIES = 4


# Clips an older check accepted and the present one wouldn't: recorded again, and not used until then.
RECHECK = {l.split()[0] for l in open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "recheck.txt")) if l[:1] not in "#\n"}


def key(text):
    return hashlib.sha256(f"{VOICE}\n{text.strip()}".encode()).hexdigest()[:16]


def regions(folder):
    for f in sorted(glob.glob(os.path.join(folder, "*.json"))):
        d = json.load(open(f, encoding="utf-8"))
        if isinstance(d, dict) and "stories" in d and "region" in d: yield d["region"], d


def story_lines(s):
    """Every line of one story, as one group: all of them pass or none is used."""
    return [t for v in ("long", "short") for t in s.get(v) or []]


def extras(s):
    """Links and the joke: left out by the app when they have no recording, so they can't hold a story back."""
    return list((s.get("links") or {}).values()) + ([s["joke"]] if s.get("joke") else [])


def region_lines(d):
    out = {}
    for s in d["stories"]:
        for t in story_lines(s) + extras(s): out[key(t)] = t
    return out


def index_of(zip_path):
    if not os.path.exists(zip_path): return {"clips": {}, "failed": []}
    with zipfile.ZipFile(zip_path) as z: return json.loads(z.read("index.json"))


def plan(a):
    done, order, seen = set(), [], set()
    for r, d in regions(a.stories):
        ix = index_of(os.path.join(a.have, r + ".zip"))
        if a.redo: continue
        done |= (set(ix["clips"]) - (set() if ix.get("check") == CHECK else RECHECK)) | (set(ix["failed"]) if ix.get("check") == CHECK else set())
    # Best stories first, whole stories together.
    # Our own first, then the best of the library: a group further down the list costs a story a little, not everything.
    ranked = sorted((max(0, d.get("rank", 0) - 1) * 0.06 - s.get("quality", 0) if d.get("rank") else -9, s["id"], s) for d in (d for _, d in regions(a.stories)) for s in d["stories"])
    for _, _, s in ranked:
        for t in story_lines(s) + extras(s):
            k = key(t)
            if k in done or k in seen: continue
            seen.add(k); order.append((k, t.replace("\t", " ").replace("\n", " ").strip()))
    total = len(order)
    if a.limit: order = order[:a.limit]
    with open(a.out, "w", encoding="utf-8") as f:
        f.writelines(f"{k}\t{t}\n" for k, t in order)
    print(f"{len(order)} lines to record now, {total} without a recording, {len(done)} already done")


def variants(text, unclear):
    """What to try, in order: the line, the unclear words in standard pronunciation, then no commas either."""
    say = spoken(text)
    yield say
    marked = say
    for w in sorted(set(unclear), key=len, reverse=True):
        marked = re.sub(r"(?<![{\w])(%s)(?![\w}])" % re.escape(w), r"{\1}", marked, flags=re.I)
    if marked == say: marked = "{" + say + "}"
    yield marked
    yield re.sub(r"[,;:]", "", marked)
    yield "{" + re.sub(r"[,;:]", "", say) + "}"


def render(a):
    import numpy as np, soundfile as sf, soxr
    import grandpa_voice as g
    from faster_whisper import WhisperModel
    i, n = map(int, a.shard.split("/"))
    rows = [l.rstrip("\n").split("\t", 1) for l in open(a.todo, encoding="utf-8") if "\t" in l][i - 1::n]
    out = pathlib.Path(a.out); (out / "clips").mkdir(parents=True, exist_ok=True)
    kokoro = g.load(); style = g.style(kokoro, g.CFG)
    ear = WhisperModel(a.model, device="cpu", compute_type="int8")
    result, start = {"clips": {}, "failed": {}, "close": {}, "retried": 0}, time.time()

    def hear(z):
        x = soxr.resample(z, g.RATE, 16000).astype("float32")
        seg, _ = ear.transcribe(np.pad(x, 4000), language="en", beam_size=5, condition_on_previous_text=False, temperature=0.0)
        return " ".join(s.text.strip() for s in seg)

    for k, text in rows:
        if a.minutes and time.time() - start > a.minutes * 60: print("time is up; the rest waits for the next run"); break
        unclear, heard, best = [], "", None
        try:
            for t in range(TRIES):
                say = list(variants(text, unclear))[t]
                z = g.line(kokoro, style, say, int(k[:8], 16) % 100000 + t)
                heard = hear(z); ok, now = compare(text, heard)
                seconds = len(z) / g.RATE
                # Far too fast or slow for its words: something was dropped or repeated.
                pace = seconds / max(1, len(words(text)))
                if ok and len(words(text)) > 3 and not 0.2 <= pace <= 1.1: ok, now = False, []
                again = muddy(text, heard)
                # The clearest take wins; on a tie, the one with the names in standard pronunciation.
                if ok and (best is None or len(again) <= best[0]): best = (len(again), z, heard, seconds, t)
                if best and best[0] == 0: break
                unclear = unclear + now + again
        except Exception as e:
            print("ERROR", k, e, file=sys.stderr)
        if best is None:
            result["failed"][k] = {"text": text, "heard": heard}
            print(f"FAILED {k} {text!r}\n   heard {heard!r}", flush=True); continue
        _, z, heard, seconds, t = best
        if t: result["retried"] += 1
        if words(text) != words(heard): result["close"][k] = {"text": text, "heard": heard}      # accepted as the same sounds: read these
        buf = io.BytesIO(); sf.write(buf, z, g.RATE, format="WAV", subtype="PCM_16")
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", "-", "-ac", "1", "-ar", "24000", "-c:a", "aac", "-b:a", "32k", "-movflags", "+faststart",
                        str(out / "clips" / (k + ".m4a"))], input=buf.getvalue(), check=True)
        result["clips"][k] = round(seconds, 2)
    (out / f"result-{i}.json").write_text(json.dumps(result, indent=1))
    print(f"shard {i}/{n}: {len(result['clips'])} good ({result['retried']} after a retry), {len(result['failed'])} failed, {time.time() - start:.0f} s")


def pack(a):
    new, failed = {}, {}
    for f in glob.glob(os.path.join(a.new, "**", "result-*.json"), recursive=True):
        r = json.load(open(f)); new.update(r["clips"]); failed.update(r["failed"])
    where = {os.path.basename(f)[:-4]: f for f in glob.glob(os.path.join(a.new, "**", "*.m4a"), recursive=True)}
    os.makedirs(a.out, exist_ok=True)
    listing, spoken_stories, all_stories = [], 0, 0
    for r, d in regions(a.stories):
        old_path = os.path.join(a.have, r + ".zip"); old = index_of(old_path)
        lines = region_lines(d)
        clips = {k: v for k, v in old["clips"].items() if k in lines and k not in failed and (k not in RECHECK or old.get("check") == CHECK)}
        added = {k: new[k] for k in lines if k in new and k in where}
        bad = sorted({k for k in lines if k in failed or (k in old["failed"] and old.get("check") == CHECK)} - set(clips) - set(added))
        # Voices never mix within a story: keep only clips of stories that are complete, and links into them.
        keep = set()
        for s in d["stories"]:
            ks = [key(t) for t in story_lines(s)]; all_stories += 1
            if ks and all(k in clips or k in added for k in ks):
                spoken_stories += 1; keep |= set(ks)
                keep |= {key(t) for t in extras(s)}
        everything = {**clips, **added}
        dst = os.path.join(a.out, r + ".zip")
        ready = {k: v for k, v in everything.items() if k in keep}
        index = {"v": 1, "voice": VOICE, "check": CHECK, "region": r, "clips": everything, "ready": sorted(ready), "failed": bad}
        same = os.path.exists(old_path) and not added and set(old["clips"]) == set(clips) and old.get("ready") == index["ready"] and old["failed"] == bad
        if same:
            data = open(old_path, "rb").read()
        elif everything:
            with zipfile.ZipFile(dst, "w", zipfile.ZIP_STORED) as z:
                z.writestr(zipfile.ZipInfo("index.json", (2026, 1, 1, 0, 0, 0)), json.dumps(index))
                src = zipfile.ZipFile(old_path) if clips else None
                for k in sorted(everything):
                    data = open(where[k], "rb").read() if k in added else src.read(k + ".m4a")
                    z.writestr(zipfile.ZipInfo(k + ".m4a", (2026, 1, 1, 0, 0, 0)), data)
            data = open(dst, "rb").read()
        else: continue
        listing.append({"id": r, "file": r + ".zip", "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(), "clips": len(ready), "changed": not same})
    changed = [x["id"] for x in listing if x["changed"]]
    for x in listing: del x["changed"]
    json.dump({"v": 1, "voice": VOICE, "regions": listing}, open(os.path.join(a.out, "voices.json"), "w"), indent=1)
    open(os.path.join(a.out, "changed.txt"), "w").write("\n".join(changed))
    print(f"stories in his voice: {spoken_stories} of {all_stories}; regions changed: {', '.join(changed) or 'none'}")
    if failed: print(f"{len(failed)} lines failed the listening check and are not used")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); q = p.add_subparsers(dest="cmd", required=True)
    s = q.add_parser("plan"); s.add_argument("--stories", required=True); s.add_argument("--have", required=True); s.add_argument("--out", required=True); s.add_argument("--limit", type=int, default=0); s.add_argument("--redo", action="store_true")
    s = q.add_parser("render"); s.add_argument("todo"); s.add_argument("out"); s.add_argument("--shard", default="1/1"); s.add_argument("--minutes", type=float, default=0); s.add_argument("--model", default="small.en")
    s = q.add_parser("pack"); s.add_argument("--stories", required=True); s.add_argument("--have", required=True); s.add_argument("--new", required=True); s.add_argument("--out", required=True)
    a = p.parse_args(); {"plan": plan, "render": render, "pack": pack}[a.cmd](a)


if __name__ == "__main__":
    main()
