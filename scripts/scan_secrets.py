#!/usr/bin/env python3
"""Refuses a push if any tracked or staged file, or any commit being pushed, contains a saved API key.

The keys themselves are never stored: ~/.config/freeman-nav/secret-hashes (outside the repo) holds
only their SHA-256 fingerprints. Every key-like token in the repo is hashed and compared.
Usage: scripts/scan_secrets.py [git-revision-range]   (the pre-push hook passes the range being pushed)
"""
import hashlib, os, re, subprocess, sys

HASHES = os.path.expanduser(os.environ.get("FREEMAN_SECRET_HASHES", "~/.config/freeman-nav/secret-hashes"))
# The Worker's keys: MBTA, CTA Train, CTA Bus, Metra, Google Places, and the gas app token.
EXPECTED = int(os.environ.get("FREEMAN_SECRET_COUNT", "6"))
TOKEN = re.compile(rb"[A-Za-z0-9_-]{20,64}")   # Google keys use - and _

def main() -> int:
    # Fail closed: without the fingerprints nothing could be checked, so the push is refused.
    if not os.path.exists(HASHES):
        print(f"scan_secrets: no fingerprint file at {HASHES}. Push refused.\n"
              "  Create it with scripts/save_key_fingerprint.py (reads each key without showing it).\n"
              "  On a machine that never holds the keys, push with FREEMAN_SECRET_COUNT=0.")
        return 0 if EXPECTED == 0 else 1
    wanted = {l.strip() for l in open(HASHES) if re.fullmatch(r"[0-9a-f]{64}", l.strip())}
    if len(wanted) < EXPECTED:
        print(f"scan_secrets: {len(wanted)} key fingerprint(s) saved, {EXPECTED} expected. Push refused.\n"
              "  Add the missing ones with scripts/save_key_fingerprint.py.")
        return 1
    blobs = [subprocess.run(["git", "grep", "-I", "-h", "-E", "--cached", "[A-Za-z0-9_-]{20,}"], capture_output=True).stdout]
    if len(sys.argv) > 1:
        blobs.append(subprocess.run(["git", "log", "-p", "--no-color", sys.argv[1]], capture_output=True).stdout)
    hits = 0
    for b in blobs:
        for t in set(TOKEN.findall(b)):
            # also catch a key embedded in a longer run of letters/digits
            for n in (25, 32, 39):   # 39: Google API keys
                for i in range(0, max(1, len(t) - n + 1)):
                    if hashlib.sha256(t[i:i + n]).hexdigest() in wanted:
                        hits += 1
    if hits:
        print(f"scan_secrets: FOUND {hits} saved API key(s) in the repo or the commits being pushed. Push refused.")
        return 1
    print(f"scan_secrets: checked for {len(wanted)} saved keys, none found")
    return 0

if __name__ == "__main__":
    sys.exit(main())
