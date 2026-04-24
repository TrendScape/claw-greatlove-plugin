#!/usr/bin/env bash
# Install greatlove-auto-writer on a remote OpenClaw host.
#
# Local (dev machine) side of the install:
#   1. Packs the auto-writer directory into a tarball
#   2. scps to remote
#   3. Remote unpacks to /opt/greatlove-auto-writer, npm installs, writes env, enables service
#
# Required env on local machine:
#   PRODUCTION_SSH_HOST       (default: root@34.214.173.16)
#   SUPABASE_SERVICE_ROLE_KEY (the sb_secret_ key — 2026-04-22: sb_secret_18Z1z...)
#   GREATLOVE_USER_ID         (the Supabase Auth user UUID this host serves)
set -euo pipefail

HERE="$(cd "$(dirname "$0")"; pwd)"
SSH_HOST="${PRODUCTION_SSH_HOST:-root@34.214.173.16}"

: "${SUPABASE_SERVICE_ROLE_KEY:?set SUPABASE_SERVICE_ROLE_KEY env var}"
: "${GREATLOVE_USER_ID:?set GREATLOVE_USER_ID env var}"

# sshpass support — same as deploy-to-production.sh
SSH_CMD="ssh"
SCP_CMD="scp"
if [[ -n "${SSHPASS:-}" ]] && command -v sshpass >/dev/null; then
  SSH_CMD="sshpass -e ssh"
  SCP_CMD="sshpass -e scp"
fi

echo "=== 1/4 packing auto-writer ==="
TARBALL=$(mktemp /tmp/greatlove-auto-writer.XXXXXX.tgz)
tar -C "$HERE" --exclude="install.sh" -czf "$TARBALL" auto-writer.mjs package.json greatlove-auto-writer.service
echo "  $(wc -c < "$TARBALL") bytes → $TARBALL"

echo
echo "=== 2/4 scp to $SSH_HOST ==="
$SCP_CMD -o StrictHostKeyChecking=accept-new "$TARBALL" "$SSH_HOST:/tmp/greatlove-auto-writer.tgz"

echo
echo "=== 3/4 installing on remote ==="
$SSH_CMD "$SSH_HOST" bash -s <<REMOTE
set -euo pipefail
mkdir -p /opt/greatlove-auto-writer
tar -xzf /tmp/greatlove-auto-writer.tgz -C /opt/greatlove-auto-writer
cd /opt/greatlove-auto-writer

if [[ ! -d node_modules ]]; then
  echo "  npm install..."
  npm install --omit=dev --silent 2>&1 | tail -5
fi

mkdir -p /etc/greatlove-auto-writer
cat > /etc/greatlove-auto-writer/env <<EOF
SUPABASE_URL=https://edaygteqqoqezshlxmmx.supabase.co
SUPABASE_SERVICE_ROLE_KEY=$SUPABASE_SERVICE_ROLE_KEY
GREATLOVE_USER_ID=$GREATLOVE_USER_ID
OPENCLAW_CONFIG_PATH=/home/openclaw/.openclaw/openclaw.json
RESTART_CMD=systemctl restart openclaw-gateway
EOF
chmod 600 /etc/greatlove-auto-writer/env

cp /opt/greatlove-auto-writer/greatlove-auto-writer.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable greatlove-auto-writer
systemctl restart greatlove-auto-writer
sleep 3

echo
echo "=== status ==="
systemctl --no-pager status greatlove-auto-writer | head -15
echo
echo "=== recent logs ==="
journalctl -u greatlove-auto-writer --since "30 seconds ago" --no-pager | tail -15
REMOTE

echo
echo "=== 4/4 done ==="
echo "To follow logs:"
echo "  ssh $SSH_HOST journalctl -u greatlove-auto-writer -f"
