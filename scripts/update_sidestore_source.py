#!/usr/bin/env python3
"""Add a build to sidestore/source.json (AltStore/SideStore source format). Keeps the newest 5 versions.

Everything AltStore checks against the .ipa (bundle ID, version, buildVersion, permissions) is read from
the built .app itself, never passed in. Format: https://faq.altstore.io/developers/make-a-source
Needs macOS (codesign). Check an existing file with: update_sidestore_source.py --validate-only
"""
import argparse
import datetime as dt
import json
import pathlib
import plistlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "sidestore" / "source.json"

# The docs say these two are in every app and don't need to be listed; AltStore ignores them.
IMPLIED_ENTITLEMENTS = {"application-identifier", "com.apple.developer.team-identifier"}
PRIVACY_KEY = re.compile(r"^NS.+UsageDescription.*$")   # same pattern AltStore uses
CATEGORIES = {"developer", "entertainment", "games", "lifestyle", "other", "photo-video", "social", "utilities"}


def info_plist(bundle: pathlib.Path) -> dict:
    return plistlib.loads((bundle / "Info.plist").read_bytes())


def entitlements(bundle: pathlib.Path) -> set[str]:
    """Entitlement names in the bundle's code signature; empty if the bundle is unsigned."""
    r = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(bundle)], capture_output=True)
    if r.returncode != 0:
        if b"not signed at all" in r.stderr:
            return set()
        raise SystemExit(f"codesign failed on {bundle.name}: {r.stderr.decode(errors='replace').strip()}")
    return set(plistlib.loads(r.stdout)) if r.stdout.strip() else set()


def app_permissions(app: pathlib.Path) -> dict:
    """AltStore checks the app and its extensions, and refuses to install if anything is undeclared."""
    names: set[str] = set()
    privacy: dict[str, str] = {}
    for bundle in [app, *sorted(app.glob("PlugIns/*.appex")), *sorted(app.glob("Extensions/*.appex"))]:
        names |= entitlements(bundle)
        for key, text in info_plist(bundle).items():
            if PRIVACY_KEY.match(key):
                privacy.setdefault(key, text)   # the app's own wording wins over an extension's
    return {"entitlements": sorted(names - IMPLIED_ENTITLEMENTS), "privacy": dict(sorted(privacy.items()))}


def validate(data: dict) -> list[str]:
    """Problems with a source, per the AltStore docs (required keys, types, formats)."""
    errors: list[str] = []

    def need(obj: dict, where: str, *keys: str) -> None:
        for k in keys:
            if not isinstance(obj.get(k), str) or not obj[k].strip():
                errors.append(f"{where}: {k} must be a non-empty string")

    def url(obj: dict, where: str, key: str) -> None:
        if not re.match(r"^https://[^\s]+$", str(obj.get(key, ""))):
            errors.append(f"{where}: {key} must be an https URL")

    need(data, "source", "name")
    if "iconURL" in data:
        url(data, "source", "iconURL")
    if not isinstance(data.get("news", []), list):
        errors.append("source: news must be an array")
    apps = data.get("apps")
    if not isinstance(apps, list) or not apps:
        return errors + ["source: apps must be a non-empty array"]
    ids = [a.get("bundleIdentifier") for a in apps]
    if len(ids) != len(set(ids)):
        errors.append("source: duplicate bundleIdentifier")
    for a in apps:
        w = f"app {a.get('bundleIdentifier')}"
        need(a, w, "name", "bundleIdentifier", "developerName", "localizedDescription")
        url(a, w, "iconURL")
        if "marketplaceID" in a:
            errors.append(f"{w}: marketplaceID is not allowed in AltStore Classic")
        if "tintColor" in a and not re.fullmatch(r"#?[0-9A-Fa-f]{6}", str(a["tintColor"])):
            errors.append(f"{w}: tintColor must be a hex color")
        if a.get("category", "other") not in CATEGORIES:
            errors.append(f"{w}: unknown category {a['category']}")

        p = a.get("appPermissions")
        if not isinstance(p, dict):
            errors.append(f"{w}: appPermissions is missing")
        else:
            e, v = p.get("entitlements"), p.get("privacy")
            if not isinstance(e, list) or not all(isinstance(x, str) and x for x in e):
                errors.append(f"{w}: appPermissions.entitlements must be an array of strings")
            if not isinstance(v, dict) or not all(isinstance(x, str) and x.strip() for x in v.values()):
                errors.append(f"{w}: appPermissions.privacy must map each key to its description")
            elif not all(PRIVACY_KEY.match(k) for k in v):
                errors.append(f"{w}: appPermissions.privacy has a key that isn't a UsageDescription")

        versions = a.get("versions")
        if not isinstance(versions, list) or not versions:
            errors.append(f"{w}: versions must be a non-empty array")
            continue
        pairs = [(v.get("version"), v.get("buildVersion")) for v in versions]
        if len(pairs) != len(set(pairs)):
            errors.append(f"{w}: duplicate version")
        for v in versions:
            vw = f"{w} version {v.get('version')}"
            need(v, vw, "version", "buildVersion", "date")
            url(v, vw, "downloadURL")
            if type(v.get("size")) is not int or v["size"] <= 0:
                errors.append(f"{vw}: size must be a positive integer")
            if not re.fullmatch(r"\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2}))?", str(v.get("date", ""))):
                errors.append(f"{vw}: date must be ISO 8601")
    return errors


def check(data: dict) -> None:
    if errors := validate(data):
        raise SystemExit("source.json is invalid:\n  " + "\n  ".join(errors))


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--validate-only", action="store_true", help="check the existing source.json and exit")
    ap.add_argument("--repo", help="owner/repo")
    ap.add_argument("--app", type=pathlib.Path, help="the built FreemanNav.app")
    ap.add_argument("--ipa", type=pathlib.Path, help="the .ipa made from that app")
    ap.add_argument("--url", help="where the .ipa is downloaded from")
    ap.add_argument("--expect-version", help="fail unless the app has this CFBundleShortVersionString")
    ap.add_argument("--expect-build", help="fail unless the app has this CFBundleVersion")
    a = ap.parse_args()

    data = json.loads(SOURCE.read_text()) if SOURCE.exists() else {}
    if a.validate_only:
        check(data)
        print("source.json is valid")
        return
    if not (a.repo and a.app and a.ipa and a.url):
        ap.error("--repo, --app, --ipa and --url are required")

    info = info_plist(a.app)
    bundle_id, version, build = (info[k] for k in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"))
    for what, got, want in (("version", version, a.expect_version), ("build", build, a.expect_build)):
        if want is not None and got != want:
            raise SystemExit(f"The app's {what} is {got!r}, expected {want!r}")

    raw = f"https://raw.githubusercontent.com/{a.repo}/main/sidestore"
    data.update({
        "name": "CorpseGPS",
        "identifier": f"{bundle_id}.source",
        "sourceURL": f"{raw}/source.json",
        "iconURL": f"{raw}/icon.png",
        "news": data.get("news", []),
    })
    app = (data.get("apps") or [{}])[0]
    app.update({
        "name": "CorpseGPS",
        "bundleIdentifier": bundle_id,
        "developerName": "Aiden McBroom",
        "subtitle": "Turn-by-turn from the other side.",
        "localizedDescription": "Directions with lane guidance and speed limits, narrated stories about the places you pass, transit with live times where available, and live ETA sharing.",
        "iconURL": f"{raw}/icon.png",
        "tintColor": "#10523A",
        "category": "utilities",
        "appPermissions": app_permissions(a.app),
    })
    old = app.get("versions", [])
    same = next((v for v in old if v.get("version") == version), {})
    entry = {
        "version": version,
        "buildVersion": build,
        # Keep the original date when correcting an entry that's already published.
        "date": same.get("date") or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "downloadURL": a.url,
        "size": a.ipa.stat().st_size,
        "minOSVersion": info["MinimumOSVersion"],
    }
    app["versions"] = [entry, *(v for v in old if v.get("version") != version)][:5]
    data["apps"] = [app]
    check(data)
    SOURCE.parent.mkdir(exist_ok=True)
    SOURCE.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    print(f"source.json -> {version} ({build}), permissions: {json.dumps(app['appPermissions'])}")


if __name__ == "__main__":
    sys.exit(main())
