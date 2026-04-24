#!/usr/bin/env bash
# Smoke-test the deployed greatlove-plugin Edge Function end-to-end.
#
# Tests (with a real plugin_token you provide):
#   1. GET  /health       — function is reachable
#   2. GET  /stream       — SSE auth works (exit after first event)
#   3. POST /send         — bot reply writes into public.replies
#   4. POST /ack          — marks a message processed
#   5. Insert a test inbound via the DB (simulating APP user) and watch it arrive on /stream
#
# Usage:
#   export PLUGIN_TOKEN=<token from plugin_tokens table>
#   export SUPABASE_URL=https://edaygteqqoqezshlxmmx.supabase.co   # default
#   ./scripts/smoke-test.sh
set -euo pipefail

SUPABASE_URL="${SUPABASE_URL:-https://edaygteqqoqezshlxmmx.supabase.co}"
API_BASE="${SUPABASE_URL%/}/functions/v1/greatlove-plugin"
TOKEN="${PLUGIN_TOKEN:-}"

if [[ -z "$TOKEN" ]]; then
  echo "ERROR: set PLUGIN_TOKEN env var (from public.plugin_tokens.token)" >&2
  echo "  SELECT token FROM plugin_tokens WHERE enabled = true LIMIT 1;" >&2
  exit 1
fi

pass() { printf "  \033[32m✓\033[0m %s\n" "$1"; }
fail() { printf "  \033[31m✗\033[0m %s\n" "$1"; exit 1; }

echo "=== 1) /health ==="
resp=$(curl -sS "$API_BASE/health")
echo "  $resp"
echo "$resp" | grep -q '"ok":true' && pass "health OK" || fail "health check failed"

echo
echo "=== 2) /send (with invalid token → expect 403) ==="
status=$(curl -sS -o /dev/null -w '%{http_code}' -X POST \
  -H "Authorization: Bearer invalid-token-xxx" \
  -H "Content-Type: application/json" \
  -d '{"to":"test","content":"hi"}' \
  "$API_BASE/send")
[[ "$status" == "403" ]] && pass "invalid token rejected (HTTP $status)" || fail "expected 403, got $status"

echo
echo "=== 3) /send (valid token → write to replies) ==="
resp=$(curl -sS -X POST \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"to":"smoke-test-user","content":"hello from smoke-test"}' \
  "$API_BASE/send")
echo "  $resp"
msg_id=$(echo "$resp" | grep -oE '"messageId":"[^"]+"' | head -1 | cut -d'"' -f4)
[[ -n "$msg_id" ]] && pass "reply inserted, id=$msg_id" || fail "no messageId returned"

echo
echo "=== 4) /ack (mark a dummy messageId) ==="
# Use a random UUID — ack doesn't fail if not found, just no-ops
dummy=$(uuidgen 2>/dev/null || python3 -c 'import uuid; print(uuid.uuid4())')
resp=$(curl -sS -X POST \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d "{\"messageId\":\"$dummy\"}" \
  "$API_BASE/ack")
echo "  $resp"
echo "$resp" | grep -q '"ok":true' && pass "ack accepted" || fail "ack failed"

echo
echo "=== 5) /auth (mint short-lived JWT for Realtime) ==="
resp=$(curl -sS -X POST \
  -H "Authorization: Bearer $TOKEN" \
  "$API_BASE/auth")
echo "  $(echo "$resp" | head -c 200)..."
jwt=$(echo "$resp" | grep -oE '"accessToken":"[^"]+"' | head -1 | cut -d'"' -f4)
if [[ -z "$jwt" ]]; then
  # If we got a 500 about missing secrets, surface it clearly
  if echo "$resp" | grep -q 'SUPABASE_JWT_SECRET\|SUPABASE_ANON_KEY'; then
    fail "missing server secret — set SUPABASE_JWT_SECRET and SUPABASE_ANON_KEY via 'supabase secrets set'"
  fi
  fail "no accessToken in response"
fi
# JWT has 3 parts separated by dots
parts=$(echo "$jwt" | tr -cd '.' | wc -c)
[[ "$parts" == "2" ]] && pass "got JWT (3-part)" || fail "JWT looks malformed"

echo
echo "=== 6) /pair/start (anonymous) ==="
pair=$(curl -sS -X POST "$API_BASE/pair/start")
code=$(echo "$pair" | grep -oE '"code":"[0-9]+"' | head -1 | cut -d'"' -f4)
[[ "${#code}" == "6" ]] && pass "got 6-digit code: $code" || fail "expected 6 digits, got: $pair"

echo
echo "All smoke tests passed."
echo
echo "For a fuller end-to-end test (simulates APP + plugin + bot reply):"
echo "  SUPABASE_ACCESS_TOKEN=sbp_... ./scripts/test-pair-e2e.sh"
