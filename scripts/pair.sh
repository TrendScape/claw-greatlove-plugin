#!/usr/bin/env bash
# Device-flow pairing helper.
#
# Plugin-side companion: shows a 6-digit code, polls until the APP user confirms,
# then prints the resulting pluginToken (and writes it into OpenClaw config if
# --write-config is passed).
#
# Usage:
#   ./scripts/pair.sh                       # print token to stdout
#   ./scripts/pair.sh --write-config        # also patch ~/.openclaw/openclaw.json
#
# Env:
#   SUPABASE_URL (default: https://edaygteqqoqezshlxmmx.supabase.co)
set -euo pipefail

SUPABASE_URL="${SUPABASE_URL:-https://edaygteqqoqezshlxmmx.supabase.co}"
API_BASE="${SUPABASE_URL%/}/functions/v1/greatlove-plugin"
WRITE_CONFIG="${1:-}"

for cmd in curl jq; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: $cmd required" >&2
    exit 1
  fi
done

# 1. Start pairing
start_resp=$(curl -sS -X POST "$API_BASE/pair/start")
code=$(echo "$start_resp" | jq -r '.code // empty')
watcher=$(echo "$start_resp" | jq -r '.watcherToken // empty')
ttl=$(echo "$start_resp" | jq -r '.expiresInSeconds // 300')
interval=$(echo "$start_resp" | jq -r '.pollIntervalSeconds // 2')

if [[ -z "$code" || -z "$watcher" ]]; then
  echo "ERROR: pair/start failed: $start_resp" >&2
  exit 1
fi

# 2. Show code prominently
cat <<EOF

╔════════════════════════════════════════════════╗
║                                                ║
║        在 GreatLove APP 中输入验证码：         ║
║                                                ║
║                 $code                          ║
║                                                ║
║        ${ttl} 秒内有效                         ║
╚════════════════════════════════════════════════╝

my-chat: http://localhost:5500/#/pair
(登录后 → "绑定 OpenClaw" → 输入上面 6 位数字)

等待确认... (Ctrl-C 放弃)
EOF

# 3. Poll until claimed, expired, or deadline
deadline=$(( $(date +%s) + ttl ))
while (( $(date +%s) < deadline )); do
  sleep "$interval"
  status_resp=$(curl -sS -X POST "$API_BASE/pair/status" \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg c "$code" --arg w "$watcher" '{code:$c, watcherToken:$w}')" 2>/dev/null)
  status=$(echo "$status_resp" | jq -r '.status // "unknown"')

  case "$status" in
    pending) printf "." ;;
    expired)
      echo
      echo "ERROR: 验证码超时，请重试" >&2
      exit 1
      ;;
    claimed)
      echo
      plugin_token=$(echo "$status_resp" | jq -r '.pluginToken')
      user_email=$(echo "$status_resp" | jq -r '.userEmail // "(unknown)"')
      echo
      echo "✅ 已绑定 $user_email"
      echo
      echo "配置片段："
      echo
      echo '  "channels": {'
      echo '    "greatlove": {'
      echo "      \"apiUrl\": \"$API_BASE\","
      echo "      \"pluginToken\": \"$plugin_token\""
      echo '    }'
      echo '  }'
      echo

      if [[ "$WRITE_CONFIG" == "--write-config" ]]; then
        cfg="$HOME/.openclaw/openclaw.json"
        if [[ ! -f "$cfg" ]]; then
          echo "WARN: $cfg 不存在，跳过写入" >&2
          exit 0
        fi
        cp "$cfg" "$cfg.bak.$(date +%s)"
        jq --arg url "$API_BASE" --arg tok "$plugin_token" \
          '.channels.greatlove = (.channels.greatlove // {}) + {apiUrl:$url, pluginToken:$tok}' \
          "$cfg" > "$cfg.tmp" && mv "$cfg.tmp" "$cfg"
        echo "已写入 $cfg（备份 $cfg.bak.*）"
        echo "重启 OpenClaw:  systemctl --user restart openclaw-gateway"
      fi
      exit 0
      ;;
    *)
      echo
      echo "ERROR: unexpected status: $status_resp" >&2
      exit 1
      ;;
  esac
done

echo
echo "ERROR: 5 分钟内未完成配对，请重试" >&2
exit 1
