#!/usr/bin/env bash
# Pack the plugin and (re)install it into the local OpenClaw, then restart the
# systemd gateway so the new code is picked up.
#
# Idempotent — safe to run after every source change.
set -euo pipefail

cd "$(dirname "$0")/.."
REPO="$PWD"
OPENCLAW="$REPO/node_modules/.bin/openclaw"

if [[ ! -x "$OPENCLAW" ]]; then
  echo "ERROR: $OPENCLAW not found. Run 'pnpm install' first." >&2
  exit 1
fi

echo ">>> type-check"
pnpm -s type-check

echo ">>> pnpm pack"
rm -f "$REPO"/greatlove-openclaw-plugin-*.tgz
pnpm -s pack
TARBALL=$(ls "$REPO"/greatlove-openclaw-plugin-*.tgz 2>/dev/null | head -1)
if [[ -z "$TARBALL" ]]; then
  TARBALL=$(ls "$REPO"/*openclaw-plugin*.tgz | head -1)
fi
echo "    packed: $TARBALL"

echo ">>> openclaw plugins install --force"
"$OPENCLAW" plugins install --force "$TARBALL"

echo ">>> openclaw plugins enable greatlove (idempotent)"
"$OPENCLAW" plugins enable greatlove 2>&1 | tail -3 || true

if systemctl --user is-active --quiet openclaw-gateway; then
  echo ">>> restarting systemd gateway"
  systemctl --user restart openclaw-gateway
  sleep 3
  echo ">>> post-restart state:"
  "$OPENCLAW" channels capabilities 2>/dev/null | grep -A 2 -i greatlove || true
else
  echo "NOTE: systemd gateway not active; start it with:"
  echo "      systemctl --user start openclaw-gateway"
fi

echo
echo "Done."
