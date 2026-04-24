#!/usr/bin/env bash
# Bring up local dev environment.
#
# Assumes OpenClaw is already running under systemd (the "main" profile that
# also hosts your Discord/Telegram etc.). This script does NOT start a second
# gateway — it just:
#   1. Verifies systemd gateway is up
#   2. Serves my-chat on :5500
#   3. Serves token-manager on :5501
#   4. Tails greatlove-related gateway logs
#
# Ctrl-C stops the web servers and the log tail; the systemd gateway is left
# running (as it should be).
set -euo pipefail

cd "$(dirname "$0")/.."
REPO="$PWD"

MY_CHAT_PORT="${MY_CHAT_PORT:-5500}"
TOKEN_MGR_PORT="${TOKEN_MGR_PORT:-5501}"

if ! command -v python3 >/dev/null 2>&1; then
  echo "ERROR: python3 not found." >&2
  exit 1
fi

# ------------------------------------------------------------
# systemd gateway sanity check
# ------------------------------------------------------------
if systemctl --user is-active --quiet openclaw-gateway; then
  echo ">>> systemd openclaw-gateway is active"
else
  echo "WARN: systemd openclaw-gateway is NOT active."
  echo "      Start it with:  systemctl --user start openclaw-gateway"
  echo "      Or install it:  openclaw doctor --fix"
fi

# ------------------------------------------------------------
# Verify plugin is installed and loaded
# ------------------------------------------------------------
if "$REPO/node_modules/.bin/openclaw" plugins list 2>/dev/null | grep -q greatlove; then
  status=$("$REPO/node_modules/.bin/openclaw" plugins list 2>/dev/null | grep greatlove | awk '{print $(NF-2)}' | head -1)
  echo ">>> greatlove plugin installed (status: ${status:-unknown})"
else
  echo "WARN: greatlove plugin not installed. To install:"
  echo "      pnpm pack && openclaw plugins install ./greatlove-openclaw-plugin-*.tgz"
fi

# ------------------------------------------------------------
# Start web servers
# ------------------------------------------------------------
cleanup() {
  echo
  echo ">>> Stopping web servers (gateway left running)"
  jobs -p | xargs -r kill 2>/dev/null || true
  wait 2>/dev/null || true
}
trap cleanup EXIT INT TERM

echo ">>> Serving my-chat      http://localhost:$MY_CHAT_PORT"
python3 -m http.server "$MY_CHAT_PORT" --directory "$REPO/examples/my-chat" >/dev/null 2>&1 &

echo ">>> Serving token manager http://localhost:$TOKEN_MGR_PORT"
python3 -m http.server "$TOKEN_MGR_PORT" --directory "$REPO/examples/app-token-manager" >/dev/null 2>&1 &

cat <<EOF

============================================================
  GreatLove dev env is up
============================================================

  my-chat:        http://localhost:$MY_CHAT_PORT
  token manager:  http://localhost:$TOKEN_MGR_PORT
  systemd gateway: ws://127.0.0.1:18789 (managed outside this script)

  Useful commands:
    openclaw plugins inspect greatlove
    openclaw channels capabilities   # should list 'GreatLove default'
    systemctl --user restart openclaw-gateway
    journalctl --user -u openclaw-gateway -f

  Streaming gateway logs for 'greatlove' below (Ctrl-C to stop):
============================================================

EOF

# Tail gateway logs, highlighting greatlove events
journalctl --user -u openclaw-gateway -f --since "10 seconds ago" 2>/dev/null \
  | grep --line-buffered -iE "greatlove|error" || true
