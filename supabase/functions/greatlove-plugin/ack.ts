/**
 * POST /ack
 * 插件标记已处理的消息，防重复处理
 */
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import { jsonResponse, verifyPluginToken } from "./auth.ts";

export async function handleAck(req: Request, supabase: SupabaseClient): Promise<Response> {
  const auth = await verifyPluginToken(req, supabase);
  if (!auth.ok) return jsonResponse({ error: auth.error }, auth.status);

  const body = await req.json().catch(() => null);
  const messageId = body?.messageId;
  if (!messageId) return jsonResponse({ error: "Missing messageId" }, 400);

  const { error } = await supabase
    .from("messages")
    .update({ processed: true })
    .eq("id", messageId)
    .eq("conversation_id", auth.tokenRow.user_id);

  if (error) return jsonResponse({ error: error.message }, 500);
  return jsonResponse({ ok: true });
}
