#!/usr/bin/env python3
"""Download Geofabrik state extracts listed in config/regions.yaml into data/cache/ (never committed)."""
import pathlib
import sys
import urllib.request

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
CACHE = ROOT / "data" / "cache"
URL = "https://download.geofabrik.de/north-america/us/{state}-latest.osm.pbf"


def main() -> int:
    cfg = yaml.safe_load((ROOT / "config" / "regions.yaml").read_text())
    CACHE.mkdir(parents=True, exist_ok=True)
    for state in cfg["states"]:
        dest = CACHE / f"{state}-latest.osm.pbf"
        if dest.exists() and dest.stat().st_size > 1_000_000:
            print(f"cached: {dest.name}")
            continue
        url = URL.format(state=state)
        print(f"downloading {url}")
        tmp = dest.with_suffix(".part")
        with urllib.request.urlopen(url) as r, open(tmp, "wb") as f:
            while chunk := r.read(1 << 20):
                f.write(chunk)
        tmp.rename(dest)
        print(f"saved {dest} ({dest.stat().st_size / 1e6:.0f} MB)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
