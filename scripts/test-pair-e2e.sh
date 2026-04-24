#!/usr/bin/env bash
# End-to-end test of the device-flow pairing + full plugin lifecycle.
# No browser, no playwright — simulates both sides with curl + admin API.
#
# Flow:
#   1. Plugin side: POST /pair/start           → {code, watcherToken}
#   2. APP side:    get user session via admin API (no password needed)
#                   POST /pair/complete {code} → server mints pluginToken
#   3. Plugin side: POST /pair/status          → pluginToken
#   4. Plugin side: POST /auth with pluginToken → Supabase session
#   5. Plugin side: POST /send valid bot reply  → row in replies
#   6. Cleanup: revoke the test pluginToken
#
# Env:
#   SUPABASE_ACCESS_TOKEN   (required, for admin API)
#   SUPABASE_URL            (default: https://edaygteqqoqezshlxmmx.supabase.co)
#   TEST_USER_EMAIL         (default: microblue@gmail.com — must exist in auth.users)
#
# Exit 0 on success, non-zero on any failure.
set -euo pipefail

: "${SUPABASE_ACCESS_TOKEN:?SUPABASE_ACCESS_TOKEN required (Supabase personal access token sbp_...)}"
SUPABASE_URL="${SUPABASE_URL:-https://edaygteqqoqezshlxmmx.supabase.co}"
REF=$(echo "$SUPABASE_URL" | sed -E 's|https?://([^.]+)\..*|\1|')
API="$SUPABASE_URL/functions/v1/greatlove-plugin"
TEST_USER_EMAIL="${TEST_USER_EMAIL:-microblue@gmail.com}"

pass() { printf "  \033[32m✓\033[0m %s\n" "$1"; }
fail() { printf "  \033[31m✗\033[0m %s\n" "$1"; exit 1; }
info() { printf "  \033[2m→ %s\033[0m\n" "$1"; }

for c in curl jq; do
  command -v "$c" >/dev/null 2>&1 || { echo "need $c"; exit 1; }
done

mgmt() {
  # Management API helper
  curl -sS -H "Authorization: Bearer $SUPABASE_ACCESS_TOKEN" "$@"
}

db_query() {
  mgmt -X POST "https://api.supabase.com/v1/projects/$REF/database/query" \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg q "$1" '{query:$q}')"
}

echo
echo "=== 1. Plugin: POST /pair/start ==="
start_resp=$(curl -sS -X POST "$API/pair/start")
code=$(echo "$start_resp" | jq -r '.code')
watcher=$(echo "$start_resp" | jq -r '.watcherToken')
ttl=$(echo "$start_resp" | jq -r '.expiresInSeconds')
info "code=$code  watcherToken=${watcher:0:8}...  ttl=${ttl}s"
[[ "${#code}" == "6" ]] || fail "expected 6-digit code, got '$code'"
[[ "${#watcher}" -ge "16" ]] || fail "watcher too short"
pass "got code + watcherToken"

echo
echo "=== 2. APP: mint session for $TEST_USER_EMAIL (admin flow, no password) ==="
# Get service role key from mgmt API (we already have access token)
svc_key=$(mgmt "https://api.supabase.com/v1/projects/$REF/api-keys?reveal=true" \
  | jq -r '.[] | select(.name=="service_role" or (.type=="secret" and .name=="default")) | .api_key' | head -1)
[[ -n "$svc_key" ]] || fail "couldn't get service_role key"

# Find user
user_id=$(db_query "select id from auth.users where email='$TEST_USER_EMAIL' limit 1" | jq -r '.[0].id // empty')
[[ -n "$user_id" ]] || fail "user $TEST_USER_EMAIL not found in auth.users"
info "user_id=$user_id"

# Admin → generateLink → verifyOtp → session (reusing the /auth endpoint's trick)
gen_resp=$(curl -sS -X POST "$SUPABASE_URL/auth/v1/admin/generate_link" \
  -H "Authorization: Bearer $svc_key" \
  -H "apikey: $svc_key" \
  -H "Content-Type: application/json" \
  -d "$(jq -n --arg e "$TEST_USER_EMAIL" '{type:"magiclink", email:$e}')")
# REST API returns hashed_token at root; supabase-js SDK returns it nested under .properties
hashed_token=$(echo "$gen_resp" | jq -r '.hashed_token // .properties.hashed_token // empty')
[[ -n "$hashed_token" ]] || fail "generateLink failed: $gen_resp"

verify_resp=$(curl -sS -X POST "$SUPABASE_URL/auth/v1/verify" \
  -H "apikey: $svc_key" \
  -H "Content-Type: application/json" \
  -d "$(jq -n --arg t "$hashed_token" '{type:"magiclink", token_hash:$t}')")
session_jwt=$(echo "$verify_resp" | jq -r '.access_token // empty')
[[ -n "$session_jwt" ]] || fail "verifyOtp failed: $verify_resp"
pass "got user session JWT"

echo
echo "=== 3. APP: POST /pair/complete with code ==="
complete_resp=$(curl -sS -X POST "$API/pair/complete" \
  -H "Authorization: Bearer $session_jwt" \
  -H "Content-Type: application/json" \
  -d "$(jq -n --arg c "$code" '{code:$c}')")
ok=$(echo "$complete_resp" | jq -r '.ok // false')
token_name=$(echo "$complete_resp" | jq -r '.tokenName // empty')
[[ "$ok" == "true" ]] || fail "complete failed: $complete_resp"
info "token_name=$token_name"
pass "APP claimed the code"

echo
echo "=== 4. Plugin: POST /pair/status (should be claimed now) ==="
status_resp=$(curl -sS -X POST "$API/pair/status" \
  -H "Content-Type: application/json" \
  -d "$(jq -n --arg c "$code" --arg w "$watcher" '{code:$c, watcherToken:$w}')")
st=$(echo "$status_resp" | jq -r '.status // empty')
plugin_token=$(echo "$status_resp" | jq -r '.pluginToken // empty')
[[ "$st" == "claimed" ]] || fail "expected status=claimed, got: $status_resp"
[[ -n "$plugin_token" ]] || fail "pluginToken missing"
info "plugin_token=${plugin_token:0:12}..."
pass "plugin retrieved pluginToken"

echo
echo "=== 5. Plugin: POST /pair/status a second time (should be empty, single-read) ==="
status_resp2=$(curl -sS -X POST "$API/pair/status" \
  -H "Content-Type: application/json" \
  -d "$(jq -n --arg c "$code" --arg w "$watcher" '{code:$c, watcherToken:$w}')")
st2=$(echo "$status_resp2" | jq -r '.error // .status // empty')
[[ "$st2" == "Not found" ]] || fail "expected single-read enforcement, got: $status_resp2"
pass "single-read enforced (watcher_token invalidated)"

echo
echo "=== 6. Plugin: POST /auth with new pluginToken ==="
auth_resp=$(curl -sS -X POST "$API/auth" -H "Authorization: Bearer $plugin_token")
access=$(echo "$auth_resp" | jq -r '.accessToken // empty')
[[ -n "$access" ]] || fail "/auth failed: $auth_resp"
pass "exchanged pluginToken → Supabase session JWT"

echo
echo "=== 7. Plugin: POST /send (bot reply) ==="
send_resp=$(curl -sS -X POST "$API/send" \
  -H "Authorization: Bearer $plugin_token" \
  -H "Content-Type: application/json" \
  -d '{"to":"pair-e2e-test","content":"[test] pairing e2e succeeded"}')
msg_id=$(echo "$send_resp" | jq -r '.messageId // empty')
[[ -n "$msg_id" ]] || fail "/send failed: $send_resp"
info "messageId=$msg_id"
pass "bot reply inserted into replies table"

echo
echo "=== 8. Cleanup: delete test reply + revoke plugin_token ==="
db_query "delete from public.replies where id = '$msg_id'" >/dev/null
db_query "update public.plugin_tokens set enabled = false where token = '$plugin_token'" >/dev/null
db_query "delete from public.pending_pairings where code = '$code'" >/dev/null
pass "cleanup done"

echo
echo "─────────────────────────────────────"
echo "  \033[32m✓ ALL PAIRING E2E TESTS PASSED\033[0m"
echo "─────────────────────────────────────"
