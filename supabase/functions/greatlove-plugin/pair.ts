/**
 * Device-flow pairing endpoints.
 *
 *   POST /pair/start     — anonymous, plugin → {code, watcherToken, ...}
 *   POST /pair/complete  — auth'd APP user → verifies code, mints pluginToken
 *   POST /pair/status    — plugin polls with watcherToken → pluginToken once claimed
 *
 * Two separate secrets on each pending row:
 *   - code          (6 digits, shown in terminal, typed by user)
 *   - watcher_token (32 hex, only known to the plugin that started it)
 * This way someone who sees the code on screen still can't steal the resulting token.
 */
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import { jsonResponse } from "./auth.ts";

const PAIR_TTL_SECONDS = 300;         // 5 min
const POLL_INTERVAL_SECONDS = 2;      // plugin re-polls every 2s
const MAX_CODE_ATTEMPTS = 5;          // locks pairing after 5 wrong code entries
const START_RATE_LIMIT_WINDOW = 60;   // seconds
const START_RATE_LIMIT_COUNT = 10;    // max pairings per IP per window

function randomDigits(n: number): string {
  const buf = new Uint8Array(n);
  crypto.getRandomValues(buf);
  let out = "";
  for (let i = 0; i < n; i++) out += String(buf[i] % 10);
  return out;
}

function randomHex(bytes: number): string {
  const buf = new Uint8Array(bytes);
  crypto.getRandomValues(buf);
  return Array.from(buf, (b) => b.toString(16).padStart(2, "0")).join("");
}

function clientIp(req: Request): string {
  // Supabase / Cloudflare set these headers; fall back to unknown
  return (
    req.headers.get("cf-connecting-ip") ??
    req.headers.get("x-real-ip") ??
    req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ??
    "unknown"
  );
}

// ============================================================
// POST /pair/start  (anonymous)
// ============================================================
export async function handlePairStart(
  req: Request,
  admin: SupabaseClient,
): Promise<Response> {
  const ip = clientIp(req);

  // Rate limit per IP
  const since = new Date(Date.now() - START_RATE_LIMIT_WINDOW * 1000).toISOString();
  const { count } = await admin
    .from("pending_pairings")
    .select("id", { count: "exact", head: true })
    .eq("client_ip", ip)
    .gte("created_at", since);

  if ((count ?? 0) >= START_RATE_LIMIT_COUNT) {
    return jsonResponse({ error: "Too many pairing requests. Try again in a minute." }, 429);
  }

  // Generate a 6-digit code that isn't currently pending
  let code = "";
  for (let i = 0; i < 10; i++) {
    code = randomDigits(6);
    const { data: clash } = await admin
      .from("pending_pairings")
      .select("id")
      .eq("code", code)
      .eq("status", "pending")
      .gt("expires_at", new Date().toISOString())
      .maybeSingle();
    if (!clash) break;
  }

  const watcher = randomHex(16);
  const expiresAt = new Date(Date.now() + PAIR_TTL_SECONDS * 1000).toISOString();

  const { data, error } = await admin
    .from("pending_pairings")
    .insert({
      code,
      watcher_token: watcher,
      expires_at: expiresAt,
      client_ip: ip,
    })
    .select("id, expires_at")
    .single();

  if (error) return jsonResponse({ error: error.message }, 500);

  return jsonResponse({
    code,
    watcherToken: watcher,
    expiresAt: data.expires_at,
    expiresInSeconds: PAIR_TTL_SECONDS,
    pollIntervalSeconds: POLL_INTERVAL_SECONDS,
  });
}

// ============================================================
// POST /pair/complete  (requires Alice's Supabase session JWT)
// ============================================================
export async function handlePairComplete(
  req: Request,
  admin: SupabaseClient,
): Promise<Response> {
  // 1) Verify the APP user's session JWT
  const authHeader = req.headers.get("Authorization");
  const jwt = authHeader?.replace("Bearer ", "").trim();
  if (!jwt) return jsonResponse({ error: "Missing Authorization: Bearer <user jwt>" }, 401);

  const { data: userData, error: userErr } = await admin.auth.getUser(jwt);
  if (userErr || !userData?.user) {
    return jsonResponse({ error: `Invalid session: ${userErr?.message ?? "no user"}` }, 401);
  }
  const user = userData.user;

  // 2) Parse + normalize code (strip spaces/dashes just in case)
  const body = await req.json().catch(() => null);
  const code = String(body?.code ?? "").replace(/\D/g, "");
  if (code.length !== 6) {
    return jsonResponse({ error: "Code must be 6 digits" }, 400);
  }

  // 3) Find the pending pairing
  const { data: pending } = await admin
    .from("pending_pairings")
    .select("id, status, expires_at, attempts")
    .eq("code", code)
    .in("status", ["pending"])
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();

  if (!pending) {
    return jsonResponse({ error: "Code not found or already used" }, 404);
  }
  if (new Date(pending.expires_at) < new Date()) {
    await admin.from("pending_pairings").update({ status: "expired" }).eq("id", pending.id);
    return jsonResponse({ error: "Code expired" }, 410);
  }
  if (pending.attempts >= MAX_CODE_ATTEMPTS) {
    return jsonResponse({ error: "Too many wrong attempts on this code" }, 429);
  }

  // 4) Mint a new plugin_token for this user
  const tokenName = `OpenClaw ${new Date().toISOString().slice(0, 10)}`;
  const { data: tok, error: tokErr } = await admin
    .from("plugin_tokens")
    .insert({ user_id: user.id, name: tokenName })
    .select("id, token")
    .single();

  if (tokErr) return jsonResponse({ error: `Token mint failed: ${tokErr.message}` }, 500);

  // 5) Atomically claim the pending row (only if still pending — guards against double-claim)
  const { data: claimed, error: claimErr } = await admin
    .from("pending_pairings")
    .update({
      status: "claimed",
      claimed_by_user_id: user.id,
      plugin_token_id: tok.id,
    })
    .eq("id", pending.id)
    .eq("status", "pending")
    .select("id")
    .maybeSingle();

  if (claimErr || !claimed) {
    // Race: someone else claimed it first. Roll back the minted token.
    await admin.from("plugin_tokens").delete().eq("id", tok.id);
    return jsonResponse({ error: "Pairing was already claimed" }, 409);
  }

  return jsonResponse({
    ok: true,
    tokenName,
    userEmail: user.email,
  });
}

// ============================================================
// POST /pair/status  (plugin polls)
// ============================================================
export async function handlePairStatus(
  req: Request,
  admin: SupabaseClient,
): Promise<Response> {
  const body = await req.json().catch(() => null);
  const code = String(body?.code ?? "").replace(/\D/g, "");
  const watcher = String(body?.watcherToken ?? "").trim();

  if (code.length !== 6 || !watcher) {
    return jsonResponse({ error: "Missing code or watcherToken" }, 400);
  }

  const { data: pending } = await admin
    .from("pending_pairings")
    .select("id, status, claimed_by_user_id, plugin_token_id, expires_at")
    .eq("code", code)
    .eq("watcher_token", watcher)
    .maybeSingle();

  if (!pending) return jsonResponse({ error: "Not found" }, 404);

  if (pending.status === "pending" && new Date(pending.expires_at) < new Date()) {
    await admin.from("pending_pairings").update({ status: "expired" }).eq("id", pending.id);
    return jsonResponse({ status: "expired" });
  }

  if (pending.status !== "claimed") {
    return jsonResponse({ status: pending.status });
  }

  // Claimed: fetch the token + user email, return once, then clear watcher_token so this row
  // can't be polled again
  const { data: tok } = await admin
    .from("plugin_tokens")
    .select("token")
    .eq("id", pending.plugin_token_id!)
    .single();

  if (!tok) return jsonResponse({ error: "Token vanished" }, 500);

  let email: string | undefined;
  if (pending.claimed_by_user_id) {
    const { data: userData } = await admin.auth.admin.getUserById(pending.claimed_by_user_id);
    email = userData?.user?.email ?? undefined;
  }

  // Single-read: blank the watcher_token so later polls fail
  await admin
    .from("pending_pairings")
    .update({ watcher_token: `consumed-${randomHex(8)}` })
    .eq("id", pending.id);

  return jsonResponse({
    status: "claimed",
    pluginToken: tok.token,
    userId: pending.claimed_by_user_id,
    userEmail: email,
  });
}
