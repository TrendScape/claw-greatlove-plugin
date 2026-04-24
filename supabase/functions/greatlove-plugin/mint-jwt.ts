/**
 * POST /auth
 *
 * 插件用 pluginToken 换一个 Supabase 用户 session（access_token + refresh_token），
 * 拿去直连 Supabase Realtime WebSocket。
 *
 * 流程：
 *   1. 校验 pluginToken → 拿到 user_id
 *   2. admin.getUserById(user_id) → 拿到 email
 *   3. admin.generateLink({type:'magiclink'}) → hashed_token（不会发邮件）
 *   4. auth.verifyOtp(hashed_token) → 真实 session
 *
 * 优点：
 *   - 不需要项目 JWT Secret（只用 service_role，Edge Function 自动注入）
 *   - 返回的 access_token 是 Supabase 标准 session JWT，Realtime 直接认
 *   - 有 refresh_token，插件可以本地刷新不必再来 /auth
 */
import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import { jsonResponse, verifyPluginToken } from "./auth.ts";

export async function handleMintJwt(
  req: Request,
  admin: SupabaseClient,
  env: {
    supabaseUrl: string;
    supabaseAnonKey: string;
    supabaseServiceKey: string;
  },
): Promise<Response> {
  const auth = await verifyPluginToken(req, admin);
  if (!auth.ok) return jsonResponse({ error: auth.error }, auth.status);

  if (!env.supabaseAnonKey) {
    return jsonResponse({ error: "Server missing SUPABASE_ANON_KEY" }, 500);
  }

  const userId = auth.tokenRow.user_id;

  // 1. 拿 email
  const { data: userData, error: userErr } = await admin.auth.admin.getUserById(userId);
  if (userErr || !userData?.user?.email) {
    return jsonResponse(
      { error: `Cannot resolve user ${userId}: ${userErr?.message || "no email"}` },
      500,
    );
  }
  const email = userData.user.email;

  // 2. 生成 magiclink 的 hashed_token（admin 路径不发邮件，只返回 token）
  const { data: linkData, error: linkErr } = await admin.auth.admin.generateLink({
    type: "magiclink",
    email,
  });
  if (linkErr || !linkData?.properties?.hashed_token) {
    return jsonResponse(
      { error: `generateLink failed: ${linkErr?.message || "no hashed_token"}` },
      500,
    );
  }

  // 3. verifyOtp 换 session（用 anon client，因为 verifyOtp 是用户端 API）
  const anon = createClient(env.supabaseUrl, env.supabaseAnonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: sessData, error: sessErr } = await anon.auth.verifyOtp({
    type: "magiclink",
    token_hash: linkData.properties.hashed_token,
  });
  if (sessErr || !sessData?.session) {
    return jsonResponse(
      { error: `verifyOtp failed: ${sessErr?.message || "no session"}` },
      500,
    );
  }

  const session = sessData.session;

  return jsonResponse({
    accessToken: session.access_token,
    refreshToken: session.refresh_token,
    expiresAt: (session.expires_at ?? Math.floor(Date.now() / 1000) + 3600) * 1000,
    userId,
    email,
    supabaseUrl: env.supabaseUrl,
    supabaseAnonKey: env.supabaseAnonKey,
  });
}
