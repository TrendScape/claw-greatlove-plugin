# my-chat

Web 版 GreatLove 聊天客户端。和 iOS/Android APP **走同一个 Supabase 后端**，所以可以拿来：

- 开发时端到端冒烟（本地 OpenClaw → Supabase → my-chat 看回复）
- APP 端功能还没做好时的临时通道
- 给 APP 团队做参考实现

## 怎么跑

```bash
python3 -m http.server 5500 --directory examples/my-chat
# 访问 http://localhost:5500
```

或直接双击 `index.html` 不行 —— 浏览器会挡 `file://` 的 ES module import。

## 流程

1. 登录 / 注册 Supabase Auth 账号
   - 新账号注册后需要邮箱确认；开发时可以去 Supabase Dashboard → Authentication → Users 直接把 `email_confirmed_at` 填上
2. 打字发送 → 写入 `messages` 表
3. 插件收到 Realtime 推送 → OpenClaw agent 处理 → bot 回复写入 `replies` 表
4. 本页 Realtime 订阅 `replies` 收到回复，渲染出来

## 和 APP 的区别

没有。两者走一样的 Supabase `publishable key` + RLS。差别只是 UI 不同 —— 一个用 Web，一个用原生。

这意味着同一个账号在两端登录，历史消息是共享的。
