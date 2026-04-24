/**
 * greatlove-plugin Edge Function — router
 *
 * Routes (relative to /functions/v1/greatlove-plugin/):
 *   GET  /health          — liveness probe
 *   POST /auth            — plugin exchanges pluginToken for Supabase session
 *   POST /send            — plugin posts bot reply → inserts into public.replies
 *   POST /ack             — plugin marks a message as processed
 *   POST /pair/start      — plugin initiates device-flow pairing (anonymous)
 *   POST /pair/complete   — APP user confirms pairing with 6-digit code (auth'd)
 *   POST /pair/status     — plugin polls with watcherToken → receives pluginToken
 *
 * All Supabase secrets are auto-injected by the runtime. No manual `supabase secrets set`
 * required.
 *
 * Deploy: supabase functions deploy greatlove-plugin --project-ref edaygteqqoqezshlxmmx --no-verify-jwt
 * (--no-verify-jwt because we do per-route auth ourselves: pair/start is anonymous,
 *  pair/complete verifies user JWT manually, pluginToken routes use Bearer <pluginToken>.)
 */
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { CORS_HEADERS, jsonResponse } from "./auth.ts";
import { handleSend } from "./send.ts";
import { handleAck } from "./ack.ts";
import { handleMintJwt } from "./mint-jwt.ts";
import { handlePairStart, handlePairComplete, handlePairStatus } from "./pair.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const SUPABASE_ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") || "";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { headers: CORS_HEADERS });
  }

  // Extract the subpath after the function name. Pathname looks like:
  //   /functions/v1/greatlove-plugin/pair/start
  //   /greatlove-plugin/send              (local serve)
  const rawSegs = new URL(req.url).pathname.split("/").filter(Boolean);
  const funcIdx = rawSegs.indexOf("greatlove-plugin");
  const subPath =
    funcIdx >= 0
      ? rawSegs.slice(funcIdx + 1).join("/")
      : rawSegs.slice(-1).join("/"); // fallback: last segment

  const admin = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);

  const mustBe = (method: string) =>
    req.method === method
      ? null
      : jsonResponse({ error: `Method not allowed, expected ${method}` }, 405);

  try {
    switch (subPath) {
      case "":
      case "health":
        return jsonResponse({ ok: true, service: "greatlove-plugin" });

      case "auth": {
        const bad = mustBe("POST");
        if (bad) return bad;
        return await handleMintJwt(req, admin, {
          supabaseUrl: SUPABASE_URL,
          supabaseAnonKey: SUPABASE_ANON_KEY,
          supabaseServiceKey: SUPABASE_SERVICE_KEY,
        });
      }

      case "send": {
        const bad = mustBe("POST");
        if (bad) return bad;
        return await handleSend(req, admin);
      }

      case "ack": {
        const bad = mustBe("POST");
        if (bad) return bad;
        return await handleAck(req, admin);
      }

      case "pair/start": {
        const bad = mustBe("POST");
        if (bad) return bad;
        return await handlePairStart(req, admin);
      }

      case "pair/complete": {
        const bad = mustBe("POST");
        if (bad) return bad;
        return await handlePairComplete(req, admin);
      }

      case "pair/status": {
        const bad = mustBe("POST");
        if (bad) return bad;
        return await handlePairStatus(req, admin);
      }

      default:
        return jsonResponse({ error: `Unknown path: /${subPath}` }, 404);
    }
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return jsonResponse({ error: message }, 500);
  }
});
