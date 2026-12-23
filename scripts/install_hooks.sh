#!/bin/sh
# Installs the pre-push hook that runs scripts/scan_secrets.py on every push. Run once per copy of the repo.
set -e
cd "$(git rev-parse --show-toplevel)"
cat > .git/hooks/pre-push <<'HOOK'
#!/bin/sh
# Installed by scripts/install_hooks.sh. Refuses pushes that contain a saved API key.
z=0000000000000000000000000000000000000000
while read local_ref local_sha remote_ref remote_sha; do
  [ "$local_sha" = "$z" ] && continue
  if [ "$remote_sha" = "$z" ]; then range="$local_sha --not --remotes"; else range="$remote_sha..$local_sha"; fi
  python3 scripts/scan_secrets.py "$range" || exit 1
done
exit 0
HOOK
chmod +x .git/hooks/pre-push
echo "pre-push hook installed"
