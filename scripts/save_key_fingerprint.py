#!/usr/bin/env python3
"""Saves the SHA-256 fingerprint of an API key, so scan_secrets.py can refuse pushes that contain it.
The key is read without being shown and is never written anywhere; only its fingerprint is kept,
in ~/.config/freeman-nav/secret-hashes (outside the repo). Usage: scripts/save_key_fingerprint.py
"""
import getpass, hashlib, os

path = os.path.expanduser("~/.config/freeman-nav/secret-hashes")
key = getpass.getpass("Paste the key (not shown): ").strip()
if len(key) < 20:
    raise SystemExit("That doesn't look like a key; nothing saved.")
os.makedirs(os.path.dirname(path), exist_ok=True)
h = hashlib.sha256(key.encode()).hexdigest()
have = set(open(path).read().split()) if os.path.exists(path) else set()
if h in have:
    print("Already saved.")
else:
    with open(path, "a") as f:
        f.write(h + "\n")
    os.chmod(path, 0o600)
    print(f"Saved. {len(have) + 1} fingerprint(s) on file.")
