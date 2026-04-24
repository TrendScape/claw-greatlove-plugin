/**
 * 共享的 plugin token 校验工具
 */
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

export interface TokenRow {
  user_id: string;
  enabled: boolean;
}

export async function verifyPluginToken(
  req: Request,
  supabase: SupabaseClient,
): Promise<{ ok: true; tokenRow: TokenRow } | { ok: false; status: number; error: string }> {
  const authHeader = req.headers.get("Authorization");
  const pluginToken = authHeader?.replace("Bearer ", "").trim();

  if (!pluginToken) {
    return { ok: false, status: 401, error: "Unauthorized: missing Bearer token" };
  }

  const { data, error } = await supabase
    .from("plugin_tokens")
    .select("user_id, enabled")
    .eq("token", pluginToken)
    .single();

  if (error || !data || !data.enabled) {
    return { ok: false, status: 403, error: "Invalid or revoked token" };
  }

  // 记录 last_used（fire-and-forget）
  supabase
    .from("plugin_tokens")
    .update({ last_used: new Date().toISOString() })
    .eq("token", pluginToken)
    .then(() => {}, () => {});

  return { ok: true, tokenRow: data as TokenRow };
}

export const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};

export function jsonResponse(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", ...CORS_HEADERS },
  });
}
