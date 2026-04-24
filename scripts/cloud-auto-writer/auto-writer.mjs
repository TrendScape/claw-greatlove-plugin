#!/usr/bin/env node
/**
 * GreatLove auto-writer daemon.
 *
 * Runs on the OpenClaw host. When the user completes pairing (a plugin_token is
 * generated for their user_id in Supabase), this daemon:
 *   1. Receives a Realtime INSERT event (or polls on startup)
 *   2. Writes apiUrl + pluginToken into ~/.openclaw/openclaw.json (in-place)
 *   3. Restarts the OpenClaw gateway so the plugin picks up the new config
 *
 * Env vars (set via /etc/greatlove-auto-writer/env):
 *   SUPABASE_URL                (default: https://edaygteqqoqezshlxmmx.supabase.co)
 *   SUPABASE_SERVICE_ROLE_KEY   (REQUIRED — host-local secret)
 *   GREATLOVE_USER_ID           (REQUIRED — UUID of this host's user)
 *   OPENCLAW_CONFIG_PATH        (default: /home/openclaw/.openclaw/openclaw.json)
 *   RESTART_CMD                 (default: systemctl restart openclaw-gateway)
 *   GREATLOVE_API_URL           (default: $SUPABASE_URL/functions/v1/greatlove-plugin)
 *
 * Security note: service_role key is stored on the host (mode 0600 root-only).
 * This is acceptable because the host is already the trusted runtime for this
 * user's AI sessions. For multi-tenant hosting where one machine serves multiple
 * users, swap this for a scoped per-host credential.
 */
import { createClient } from "@supabase/supabase-js";
import fs from "node:fs";
import path from "node:path";
import { execSync } from "node:child_process";

const SUPABASE_URL = process.env.SUPABASE_URL || "https://edaygteqqoqezshlxmmx.supabase.co";
const SUPABASE_SERVICE_KEY = process.env.SUPABASE_SERVICE_ROLE_KEY;
const USER_ID = process.env.GREATLOVE_USER_ID;
const CONFIG_PATH =
  process.env.OPENCLAW_CONFIG_PATH ||
  path.join(process.env.HOME || "/home/openclaw", ".openclaw/openclaw.json");
const RESTART_CMD = process.env.RESTART_CMD || "systemctl restart openclaw-gateway";
const API_URL =
  process.env.GREATLOVE_API_URL || `${SUPABASE_URL}/functions/v1/greatlove-plugin`;

function fail(msg) {
  console.error(`[fatal] ${msg}`);
  process.exit(2);
}
if (!SUPABASE_SERVICE_KEY) fail("SUPABASE_SERVICE_ROLE_KEY required");
if (!USER_ID) fail("GREATLOVE_USER_ID required");

const log = (msg) => console.log(`[${new Date().toISOString()}] ${msg}`);

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY, {
  auth: { persistSession: false, autoRefreshToken: false },
  realtime: { params: { eventsPerSecond: 2 } },
});

// ------------------------------------------------------------
// Apply latest-enabled plugin_token for this user to the OpenClaw config
// ------------------------------------------------------------
async function applyLatestToken(trigger = "poll") {
  const { data, error } = await supabase
    .from("plugin_tokens")
    .select("id, token, name, created_at")
    .eq("user_id", USER_ID)
    .eq("enabled", true)
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();

  if (error) {
    log(`query error (${trigger}): ${error.message}`);
    return;
  }
  if (!data) {
    log(`no enabled token for user ${USER_ID}, waiting...`);
    return;
  }

  let cfg = {};
  try {
    cfg = JSON.parse(fs.readFileSync(CONFIG_PATH, "utf8"));
  } catch (e) {
    log(`config read failed: ${e.message} — creating from scratch`);
  }
  cfg.channels = cfg.channels || {};
  const cur = cfg.channels.greatlove || {};
  if (
    cur.pluginToken === data.token &&
    cur.apiUrl === API_URL &&
    cur.enabled === true
  ) {
    log(`already up to date (token=${data.token.slice(0, 8)}..., name=${data.name})`);
    return;
  }

  cfg.channels.greatlove = {
    ...cur,
    apiUrl: API_URL,
    pluginToken: data.token,
    enabled: true,
  };

  const bak = `${CONFIG_PATH}.bak.${Date.now()}`;
  try {
    fs.copyFileSync(CONFIG_PATH, bak);
  } catch {
    // no existing file to back up
  }
  fs.writeFileSync(CONFIG_PATH, JSON.stringify(cfg, null, 2) + "\n", "utf8");
  log(`wrote token=${data.token.slice(0, 8)}... (name=${data.name}) → ${CONFIG_PATH} (bak: ${bak})`);

  try {
    execSync(RESTART_CMD, { stdio: "inherit" });
    log(`restarted gateway via: ${RESTART_CMD}`);
  } catch (e) {
    log(`restart failed: ${e.message}`);
  }
}

// ------------------------------------------------------------
// Initial apply + Realtime subscription
// ------------------------------------------------------------
log(
  `auto-writer starting (user=${USER_ID}, config=${CONFIG_PATH}, supabase=${SUPABASE_URL})`,
);
await applyLatestToken("startup");

const channel = supabase
  .channel(`auto-writer-${USER_ID}`)
  .on(
    "postgres_changes",
    {
      event: "*",
      schema: "public",
      table: "plugin_tokens",
      filter: `user_id=eq.${USER_ID}`,
    },
    (payload) => {
      log(`realtime event: ${payload.eventType}`);
      applyLatestToken("realtime");
    },
  )
  .subscribe((status) => log(`realtime status: ${status}`));

process.on("SIGTERM", async () => {
  log("SIGTERM — shutting down");
  await supabase.removeChannel(channel).catch(() => {});
  process.exit(0);
});
process.on("SIGINT", async () => {
  log("SIGINT — shutting down");
  await supabase.removeChannel(channel).catch(() => {});
  process.exit(0);
});
