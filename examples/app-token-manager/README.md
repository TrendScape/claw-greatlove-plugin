# APP Token 管理参考页

这是给 GreatLove APP 用的**参考实现** — 最小可运行的「登录 + 生成/吊销插件 Token」界面。

## 怎么用

本地打开（任何 HTTP server 都行）：

```bash
# Python
python3 -m http.server 5500
# 或 Node
npx serve .
```

然后访问 http://localhost:5500/ 。

注意：浏览器会挡 `file://` 的 ES module import，必须通过 http server 打开。

## 流程

1. 注册或登录 GreatLove 账号（走 Supabase Auth）
2. 点击"生成 Token"，会向 `plugin_tokens` 表写一行（RLS 保证只能写自己的 user_id）
3. 复制生成的 token 和 apiUrl，粘贴到 OpenClaw 的 GreatLove 通道配置里
4. 需要时可以"吊销"或"删除" Token

## 集成到 GreatLove APP

不要直接把这个 HTML 塞进 APP，按 APP 的技术栈移植核心逻辑：

- **Supabase client 初始化**（publishable key，直接放前端安全）：
  ```ts
  import { createClient } from "@supabase/supabase-js";
  const supabase = createClient(
    "https://edaygteqqoqezshlxmmx.supabase.co",
    "sb_publishable_l4cLCAsFLKNjqYr5zekVmw_IPiUxha2",
  );
  ```

- **生成 Token**（用户登录后）：
  ```ts
  const { data: { user } } = await supabase.auth.getUser();
  const { data, error } = await supabase
    .from("plugin_tokens")
    .insert({ user_id: user.id, name: "我的电脑" })
    .select("token")
    .single();
  // data.token 就是发给 OpenClaw 的 pluginToken
  ```

- **列出 / 吊销 / 删除**：就是普通的 `.select()` / `.update({ enabled: false })` / `.delete()`。
  RLS 里 `users manage own tokens` 已经保证跨用户隔离。

- **APP 用户发消息给 bot**（会被插件收到）：
  ```ts
  await supabase.rpc("send_to_bot", { p_content: "hi" });
  // 或直接 insert：
  await supabase.from("messages").insert({
    sender_id: user.id,
    conversation_id: user.id,  // 1v1 对话约定：conversation_id = 自己的 user_id
    content: "hi",
  });
  ```

- **APP 订阅 bot 回复**（Realtime）：
  ```ts
  supabase
    .channel(`my-replies-${user.id}`)
    .on("postgres_changes", {
      event: "INSERT",
      schema: "public",
      table: "replies",
      filter: `conversation_id=eq.${user.id}`,
    }, (payload) => {
      console.log("bot replied:", payload.new);
    })
    .subscribe();
  ```

## 安全要点

- 页面里的 `sb_publishable_` 开头是 **publishable (anon) key**，放前端是安全的 — RLS 负责门禁
- 生成的 `plugin_token` 等同"API 密码"，只在生成那一刻显示一次，之后数据库里也查不到原值（其实可以查，但建议在 APP 上不展示）
- 用户可以随时把 `enabled` 置为 false 吊销 — 插件下次请求就会被 403 拒绝
