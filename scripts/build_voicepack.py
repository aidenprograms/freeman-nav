#!/usr/bin/env python3
"""Turn a folder of recorded WAVs into voicepack.zip (format: voice/VOICEPACK_FORMAT.md).

  python3 scripts/build_voicepack.py FOLDER [--name "Narrator v1"] [--out voice/out/voicepack.zip] [--trim-silence]

FOLDER holds WAVs named by the `file` column of voice/phrases_priority.csv and, optionally,
voice/streets.csv. Each clip is sped up 12% with its pitch kept and encoded as mono AAC, and the
manifest gets the finished clip's real length. Nothing is uploaded. Needs ffmpeg and ffprobe.
"""
import argparse
import concurrent.futures
import csv
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
SPEED = 1.12
# Cuts silence below -50 dB at both ends but keeps 50 ms, so soft first and last sounds survive.
_TRIM = "silenceremove=start_periods=1:start_silence=0.05:start_threshold=-50dB"
TRIM_FILTER = f"{_TRIM},areverse,{_TRIM},areverse,"
SILENCE_WARNING = 0.15   # seconds; more than this at either end stretches the 60 ms gaps


def app_phrases() -> dict[str, str]:
    """Key -> text for every fixed phrase in the app, as embedded in the listening page."""
    page = (ROOT / "voice" / "qa.html").read_text()
    return json.loads(re.search(r"/\*PHRASES\*/(.*?)/\*END\*/", page, re.S)[1])


def words(s: str) -> list[str]:
    return re.findall(r"[a-z0-9']+", s.lower().replace(",", ""))


def read_lists(paths: list[pathlib.Path]) -> dict[str, tuple[str, str]]:
    """Key -> (text, file)."""
    out: dict[str, tuple[str, str]] = {}
    files: dict[str, str] = {}
    for p in paths:
        if p.suffix == ".txt":
            # A story script (stories/dist/story-lines.txt): "id<TAB>text"; the WAV is the id made file-safe.
            rows = []
            for line in open(p, encoding="utf-8"):
                if line.startswith("#") or "\t" not in line:
                    continue
                key, text = line.rstrip("\n").split("\t", 1)
                rows.append({"key": key, "text": text, "file": re.sub(r"[^A-Za-z0-9._]", "_", key) + ".wav"})
        else:
            rows = None
        with open(p, newline="", encoding="utf-8-sig") as f:
            reader = rows if rows is not None else csv.DictReader(f)
            if rows is None and not {"key", "text", "file"} <= set(reader.fieldnames or []):
                raise SystemExit(f"{p.name} needs the columns key,text,file")
            for r in reader:
                key, name = r["key"], r["file"]
                if not name or pathlib.PurePath(name).name != name:
                    raise SystemExit(f"{p.name}: {key} has a bad file name: {name!r}")
                if key in out:
                    raise SystemExit(f"{key} is listed twice")
                if name.lower() in files:
                    raise SystemExit(f"{files[name.lower()]} and {key} both use {name}")
                files[name.lower()] = key
                out[key] = (r["text"], name)
    return out


def check_texts(listed: dict[str, tuple[str, str]], phrases: dict[str, str]) -> list[str]:
    """A list whose wording differs from the app could put the wrong side on a key."""
    return [f"{k}: the list says {listed[k][0]!r} but the app says {t!r}"
            for k, t in phrases.items() if k in listed and words(listed[k][0]) != words(t)]


def run(*cmd: str) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True)


def seconds(path: pathlib.Path) -> float:
    r = run("ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path))
    try:
        return float(r.stdout)
    except ValueError:
        raise SystemExit(f"{path.name} isn't readable audio") from None


def edge_silence(path: pathlib.Path, length: float) -> float:
    log = run("ffmpeg", "-hide_banner", "-i", str(path), "-af", "silencedetect=noise=-45dB:d=0.05", "-f", "null", "-").stderr
    spans = list(zip(map(float, re.findall(r"silence_start: (-?[\d.]+)", log)),
                     [*map(float, re.findall(r"silence_end: ([\d.]+)", log)), length]))
    return max([e - s for s, e in spans if s <= 0.02 or e >= length - 0.02], default=0.0)


def convert(src: pathlib.Path, dst: pathlib.Path, trim: bool = False) -> tuple[float, float]:
    """Returns (real length, longest silence at an edge) of the finished clip."""
    r = run("ffmpeg", "-v", "error", "-y", "-i", str(src), "-map", "0:a:0", "-map_metadata", "-1",
            "-filter:a", f"{TRIM_FILTER if trim else ''}atempo={SPEED}", "-ac", "1", "-ar", "44100", "-c:a", "aac", "-b:a", "96k", str(dst))
    if r.returncode != 0:
        raise SystemExit(f"{src.name} couldn't be converted: {r.stderr.strip()}")
    length, expected = seconds(dst), seconds(src) / SPEED
    if length > expected + 0.1 or (not trim and length < expected - 0.1) or length < 0.1:
        raise SystemExit(f"{src.name}: expected {expected:.2f} s after the speed-up but got {length:.2f} s")
    return length, edge_silence(dst, length)


def show(title: str, items: list[str], limit: int = 15) -> None:
    if items:
        print(f"\n{title} ({len(items)}):")
        for x in items[:limit]:
            print("  " + x)
        if len(items) > limit:
            print(f"  ... and {len(items) - limit} more")


def build(folder: pathlib.Path, lists: list[pathlib.Path], out: pathlib.Path, name: str, trim: bool = False) -> dict:
    phrases = app_phrases()
    listed = read_lists(lists)
    if wrong := check_texts(listed, phrases):
        raise SystemExit("The phrase list doesn't match the app:\n  " + "\n  ".join(wrong))
    present = {p.name.lower(): p for p in folder.iterdir() if p.suffix.lower() == ".wav"}
    todo = {k: present[f.lower()] for k, (_, f) in listed.items() if f.lower() in present}
    if not todo:
        raise SystemExit(f"No WAV in {folder} matches the file column")

    clips, silent = {}, []
    with tempfile.TemporaryDirectory() as tmp:
        targets = {k: pathlib.Path(tmp) / f"{i:05d}.m4a" for i, k in enumerate(todo, 1)}
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            for k, (length, quiet) in zip(todo, pool.map(convert, todo.values(), targets.values(), [trim] * len(todo))):
                clips[k] = {"file": f"clips/{targets[k].name}", "duration": round(length, 3)}
                if quiet > SILENCE_WARNING:
                    silent.append(f"{todo[k].name}: {quiet:.2f} s")
        out.parent.mkdir(parents=True, exist_ok=True)
        part = out.with_name(out.name + ".part")
        with zipfile.ZipFile(part, "w", zipfile.ZIP_STORED) as z:   # AAC doesn't compress further
            z.writestr("manifest.json", json.dumps({"format": 1, "name": name, "clips": clips}, indent=1, ensure_ascii=False))
            for k, t in targets.items():
                z.write(t, clips[k]["file"])
        part.replace(out)

    used = {p.name.lower() for p in todo.values()}
    show("Fixed phrases with no clip; the iPhone voice will say any sentence that needs them", [k for k in phrases if k not in clips])
    show("WAVs that aren't in any list, left out", sorted(p.name for n, p in present.items() if n not in used))
    show("Clips with long silence at the start or end; consider --trim-silence", silent)
    streets = sum(k.startswith("street:") for k in clips)
    print(f"\n{out}: {len(clips)} clips ({streets} streets), {out.stat().st_size / 1e6:.1f} MB")
    print("Next: open voice/qa.html and listen to every direction clip before importing it.")
    return clips


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("folder", type=pathlib.Path)
    ap.add_argument("--name", default="Voice pack")
    ap.add_argument("--out", type=pathlib.Path, default=ROOT / "voice" / "out" / "voicepack.zip")
    ap.add_argument("--list", type=pathlib.Path, action="append", help="use these CSVs instead of the ones in voice/")
    ap.add_argument("--trim-silence", action="store_true", help="cut silence at both ends of every clip, keeping 50 ms")
    a = ap.parse_args()
    lists = a.list or [ROOT / "voice" / "phrases_priority.csv", ROOT / "voice" / "streets.csv"]
    script = ROOT / "stories" / "dist" / "story-lines.txt"
    if not a.list and script.exists():
        lists.append(script)   # story lines: optional, a story plays in the pack voice only if all its lines are there
    if missing := [str(p) for p in lists if not p.exists()]:
        raise SystemExit("Not found: " + ", ".join(missing))
    out = a.out.resolve()
    if out.is_relative_to(ROOT) and subprocess.run(["git", "-C", str(ROOT), "check-ignore", "-q", str(out)]).returncode != 0:
        raise SystemExit(f"{out} isn't covered by .gitignore; voice packs must never be committed")
    build(a.folder, lists, out, a.name, a.trim_silence)


if __name__ == "__main__":
    sys.exit(main())
