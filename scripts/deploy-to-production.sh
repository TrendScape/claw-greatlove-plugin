#!/usr/bin/env bash
# Deploy the plugin to the production OpenClaw host.
#
# Steps:
#   1. type-check + (optional) tests
#   2. pnpm pack → tarball
#   3. scp to remote /tmp/
#   4. ssh: openclaw plugins install <tarball>
#   5. ssh: restart gateway
#   6. (optional) curl smoke-test against deployed Edge Function
#
# Env vars (see .env.example):
#   PRODUCTION_SSH_HOST   default: root@34.214.173.16
#   SUPABASE_URL          for post-deploy smoke test
#   PLUGIN_TOKEN          for post-deploy smoke test
set -euo pipefail

cd "$(dirname "$0")/.."

# Load .env.local if present
if [[ -f .env.local ]]; then
  # shellcheck disable=SC1091
  set -a; . .env.local; set +a
fi

SSH_HOST="${PRODUCTION_SSH_HOST:-root@34.214.173.16}"
SKIP_TESTS="${SKIP_TESTS:-0}"
SKIP_SMOKE="${SKIP_SMOKE:-0}"

echo "============================================================"
echo "  ⚠️  Deploying to PRODUCTION"
echo "    host: $SSH_HOST"
echo "    repo: $PWD"
echo "============================================================"
read -r -p "Continue? Type 'yes' to proceed: " confirm
if [[ "$confirm" != "yes" ]]; then
  echo "Aborted."
  exit 1
fi

# ------------------------------------------------------------
# 1. Pre-flight
# ------------------------------------------------------------
echo
echo ">>> [1/5] type-check"
pnpm type-check

if [[ "$SKIP_TESTS" != "1" ]]; then
  if grep -q '"test"' package.json; then
    echo ">>> running tests (SKIP_TESTS=1 to skip)"
    pnpm test || {
      echo "Tests failed. Fix or re-run with SKIP_TESTS=1 to force." >&2
      exit 1
    }
  fi
fi

# ------------------------------------------------------------
# 2. Pack
# ------------------------------------------------------------
echo
echo ">>> [2/5] pnpm pack"
rm -f ./greatlove-openclaw-plugin-*.tgz
pnpm pack
TARBALL=$(ls ./greatlove-openclaw-plugin-*.tgz 2>/dev/null | head -1)
if [[ -z "$TARBALL" ]]; then
  TARBALL=$(ls ./*openclaw-plugin*.tgz | head -1)
fi
echo "    packed: $TARBALL"

# ------------------------------------------------------------
# 3. Upload
# ------------------------------------------------------------
REMOTE_PATH="/tmp/$(basename "$TARBALL")"
echo
echo ">>> [3/5] scp → $SSH_HOST:$REMOTE_PATH"
scp "$TARBALL" "$SSH_HOST:$REMOTE_PATH"

# ------------------------------------------------------------
# 4. Install + restart
# ------------------------------------------------------------
echo
echo ">>> [4/5] remote install + restart"
# Auto-detect: does openclaw run as 'openclaw' system user (common on Linux VMs), or as root?
OC_USER="${PRODUCTION_OC_USER:-openclaw}"
ssh "$SSH_HOST" bash -s <<EOF
set -euo pipefail
chmod a+r "$REMOTE_PATH" || true

# Pick runner: prefer the dedicated 'openclaw' user if it exists
if id -u $OC_USER >/dev/null 2>&1; then
  RUN="sudo -u $OC_USER"
else
  RUN=""
fi

echo "Installing $REMOTE_PATH (as \${RUN:-root})..."
\$RUN openclaw plugins install --force "$REMOTE_PATH"

echo "Enabling..."
\$RUN openclaw plugins enable greatlove 2>&1 | tail -3 || true

# Ensure greatlove is in plugins.allow (external plugins are hidden from dashboard unless whitelisted)
CFG_PATH=\$(\$RUN bash -c 'echo \$HOME/.openclaw/openclaw.json')
if [[ -f "\$CFG_PATH" ]]; then
  echo "Ensuring greatlove is in plugins.allow..."
  \$RUN python3 - <<'PY_ALLOW'
import json, os
p = os.path.expanduser("~/.openclaw/openclaw.json")
c = json.load(open(p))
allow = c.setdefault("plugins", {}).setdefault("allow", [])
if "greatlove" not in allow:
    allow.append("greatlove")
    json.dump(c, open(p, "w"), indent=2)
    print("  added greatlove to allow")
else:
    print("  already in allow")
PY_ALLOW
fi

echo "Restarting gateway..."
if systemctl is-active --quiet openclaw-gateway; then
  systemctl restart openclaw-gateway
else
  \$RUN openclaw gateway restart 2>&1 | tail -3 || true
fi
sleep 4

echo "Post-restart verification..."
\$RUN openclaw plugins list 2>&1 | grep -iE "greatlove|openclaw-plugin" | head -3 || true
\$RUN openclaw channels capabilities 2>&1 | grep -A 2 -i greatlove | head -5 || true
EOF

# ------------------------------------------------------------
# 5. Smoke test (optional)
# ------------------------------------------------------------
if [[ "$SKIP_SMOKE" != "1" ]]; then
  echo
  echo ">>> [5/5] smoke test against deployed Edge Function"
  if [[ -n "${PLUGIN_TOKEN:-}" ]]; then
    ./scripts/smoke-test.sh || echo "WARN: smoke test failed (not fatal, check manually)"
  else
    echo "    skipping (set PLUGIN_TOKEN in .env.local to enable)"
  fi
fi

echo
echo "============================================================"
echo "  ✅ Deployment complete"
echo "    Remote tarball: $REMOTE_PATH"
echo "    Dashboard: ${PRODUCTION_DASHBOARD:-https://zqxgpd63.myclaw.one/}"
echo "============================================================"
