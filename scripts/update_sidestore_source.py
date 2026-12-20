#!/usr/bin/env python3
"""Add a build to sidestore/source.json (AltStore/SideStore source format). Keeps the newest 5 versions."""
import argparse
import datetime as dt
import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "sidestore" / "source.json"
BUNDLE_ID = "com.aidenmcbroom.freemannav"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", required=True, help="owner/repo")
    ap.add_argument("--version", required=True)
    ap.add_argument("--build", required=True)
    ap.add_argument("--url", required=True)
    ap.add_argument("--size", type=int, required=True)
    a = ap.parse_args()

    raw = f"https://raw.githubusercontent.com/{a.repo}/main/sidestore"
    data = json.loads(SOURCE.read_text()) if SOURCE.exists() else {}
    data.update({
        "name": "Freeman Nav",
        "identifier": f"{BUNDLE_ID}.source",
        "sourceURL": f"{raw}/source.json",
        "iconURL": f"{raw}/icon.png",
        "news": data.get("news", []),
    })
    apps = data.get("apps") or [{}]
    app = apps[0]
    app.update({
        "name": "Freeman Nav",
        "bundleIdentifier": BUNDLE_ID,
        "developerName": "Aiden McBroom",
        "subtitle": "Personal turn-by-turn navigation",
        "localizedDescription": "Apple Maps routing with OpenStreetMap lane guidance and speed limits, plus live ETA sharing.",
        "iconURL": f"{raw}/icon.png",
        "tintColor": "#10523A",
        "category": "utilities",
    })
    versions = [v for v in app.get("versions", []) if v.get("version") != a.version]
    versions.insert(0, {
        "version": a.version,
        "buildVersion": a.build,
        "date": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "downloadURL": a.url,
        "size": a.size,
        "minOSVersion": "17.0",
    })
    app["versions"] = versions[:5]
    data["apps"] = [app]
    SOURCE.parent.mkdir(exist_ok=True)
    SOURCE.write_text(json.dumps(data, indent=2) + "\n")
    print(f"source.json -> {a.version}")


if __name__ == "__main__":
    main()
