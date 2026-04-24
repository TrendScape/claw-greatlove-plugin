/**
 * POST /send
 * 插件调用：bot 回复用户消息，写入 public.replies
 */
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import { jsonResponse, verifyPluginToken } from "./auth.ts";

export async function handleSend(req: Request, supabase: SupabaseClient): Promise<Response> {
  const auth = await verifyPluginToken(req, supabase);
  if (!auth.ok) return jsonResponse({ error: auth.error }, auth.status);

  const body = await req.json().catch(() => null);
  if (!body) return jsonResponse({ error: "Invalid JSON body" }, 400);

  const { to, content, type = "text", replyToMessageId, media } = body;

  if (!to || content === undefined || content === null) {
    return jsonResponse({ error: "Missing required fields: to, content" }, 400);
  }

  let mediaUrl: string | undefined;

  if (media?.base64 && media?.fileName) {
    const bytes = Uint8Array.from(atob(media.base64), (c) => c.charCodeAt(0));
    const path = `bot-uploads/${auth.tokenRow.user_id}/${Date.now()}-${media.fileName}`;

    const { error: uploadError } = await supabase.storage
      .from("greatlove-media")
      .upload(path, bytes, { contentType: media.mimeType || "application/octet-stream" });

    if (uploadError) {
      return jsonResponse({ error: `Upload failed: ${uploadError.message}` }, 500);
    }

    const { data: urlData } = supabase.storage.from("greatlove-media").getPublicUrl(path);
    mediaUrl = urlData.publicUrl;
  }

  const { data, error } = await supabase
    .from("replies")
    .insert({
      conversation_id: to,
      sender_id: `bot:${auth.tokenRow.user_id}`,
      content,
      type,
      media_url: mediaUrl,
      reply_to_message_id: replyToMessageId ?? null,
    })
    .select("id")
    .single();

  if (error) return jsonResponse({ error: error.message }, 500);

  return jsonResponse({ ok: true, messageId: data.id });
}
