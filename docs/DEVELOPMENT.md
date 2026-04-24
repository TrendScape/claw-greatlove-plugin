# 开发文档

> 给改代码 / 部自己 Supabase / 部自己 OpenClaw 的人看。如果你是**使用者**，请先看 [README](../README.md) 和 [USER_GUIDE](./USER_GUIDE.md)。

## 技术栈

- 插件：TypeScript + OpenClaw Plugin SDK + `@supabase/supabase-js`
- 后端：Supabase (Postgres + Realtime + Edge Functions + Storage)
- 包管理：pnpm 10

## 架构

```
APP / my-chat web  ─write messages──▶  Supabase Postgres  ─Realtime─▶  Plugin (on OpenClaw host)
       ▲                                        ▲                              │
       │                                        │                              │ POST /send
       └────────── read replies ─── Supabase ◀─┴── Edge Function ◀────────────┘
```

三方职责：

- **APP / my-chat**：用户聊天界面，用 publishable key 登录 Supabase Auth，直接读写 `messages` / `replies` 表（RLS 隔离）
- **Supabase**：数据中枢。`messages`（用户发的）、`replies`（bot 回的）、`plugin_tokens`（凭据）、`pending_pairings`（配对码）四张表
- **插件**：跑在 OpenClaw 主机。启动时用 `pluginToken` 调 `/auth` 换一个 Supabase 用户 session，直连 Supabase Realtime WebSocket 订阅消息

## 仓库布局

```
├── src/
│   ├── channel.ts                    ChannelPlugin 实现 (gateway.startAccount, agentTools, meta, ...)
│   ├── connection-manager.ts         Realtime 长连接 + session 自动刷新
│   ├── send-service.ts               POST /send /ack 服务
│   ├── setup-wizard.ts               CLI / Dashboard 交互式配对（openclaw configure）
│   ├── qr-login.ts                   gateway.loginWithQrStart + loginWithQrWait 实现
│   ├── agent-tools.ts                greatlove_pair AgentTool (给 OpenClaw LLM agent 用的)
│   ├── cli.ts + cli-paths.ts         注册 openclaw greatlove pair/info 命令
│   ├── config.ts, config-schema.ts   配置解析 + Zod schema
│   ├── inbound-handler.ts            入站消息转 OpenClaw gateway event
│   └── runtime.ts, types.ts, utils.ts
├── index.ts                          插件入口 (defineChannelPluginEntry + registerFull)
├── openclaw.plugin.json              最小 manifest
├── supabase/
│   ├── config.toml                   project ref 绑定
│   ├── migrations/
│   │   ├── 0001_init_greatlove_plugin.sql   messages/replies/plugin_tokens + RLS + publication
│   │   └── 0002_pending_pairings.sql         6-digit pairing code table
│   └── functions/greatlove-plugin/
│       ├── index.ts                  router: /auth /send /ack /pair/* /health
│       ├── auth.ts                   共享的 pluginToken 校验 + CORS
│       ├── mint-jwt.ts               /auth — admin.generateLink → verifyOtp 返回 session
│       ├── pair.ts                   /pair/start + /pair/complete + /pair/status
│       ├── send.ts, ack.ts
│       └── deno.json
├── examples/
│   ├── my-chat/                      Web 聊天演示（已部 Vercel）
│   └── app-token-manager/            token 管理 UI 参考
├── scripts/
│   ├── dev-install.sh                本地：type-check + pack + install + 重启 gateway
│   ├── dev-up.sh                     本地：起 web 客户端 + tail gateway 日志
│   ├── deploy.sh                     Supabase 部署（migrations + functions）
│   ├── deploy-to-production.sh       把插件 scp + 装到远程 OpenClaw
│   ├── pair.sh                       纯 CLI 配对助手（备用）
│   ├── smoke-test.sh                 Edge Function curl 测试
│   ├── test-pair-e2e.sh              全自动配对 + send + ack 端到端验证
│   └── cloud-auto-writer/            运营端 systemd daemon：Supabase Realtime → 自动写 config + 重启 gateway
└── docs/                             用户 / 运营 / 开发文档
```

## 快速开始（dev）

### 前置

- `pnpm install`
- Supabase CLI 登录 + 链接项目：
  ```bash
  supabase login
  supabase link --project-ref edaygteqqoqezshlxmmx    # 或你自己的
  ```
- 复制 `.env.example` → `.env.local` 并填值

### 1. 部 Supabase 后端（一次）

```bash
./scripts/deploy.sh migrations    # 推 SQL
./scripts/deploy.sh functions     # 部署 Edge Function
```

不需要设额外 secret — Supabase 自动注入 `SUPABASE_URL` / `SUPABASE_ANON_KEY` / `SUPABASE_SERVICE_ROLE_KEY`。

### 2. 验证后端

```bash
# Dashboard → Authentication 注册一个测试账号
# Dashboard → SQL Editor:
#   INSERT INTO plugin_tokens(user_id, name) VALUES (auth.uid(), 'dev') RETURNING token;
PLUGIN_TOKEN=<token> ./scripts/smoke-test.sh
# 5 项全绿：/health /send(bad token) /send /ack /auth

# 或跑端到端测试（自动模拟 APP 确认配对）：
SUPABASE_ACCESS_TOKEN=sbp_... ./scripts/test-pair-e2e.sh
```

### 3. 本地开发

假设 OpenClaw 已在 systemd 里跑：

```bash
# 首装或改完代码重装（幂等）
./scripts/dev-install.sh
# 内部：type-check → pnpm pack → plugins install --force → enable → systemctl restart

# 起 web 客户端 + tail gateway 日志
./scripts/dev-up.sh
# my-chat: http://localhost:5500
# token-manager: http://localhost:5501
```

### 4. 部生产 OpenClaw

```bash
export PRODUCTION_SSH_HOST='root@34.214.173.16'
export SSHPASS='...'                   # 可选，如 ssh key 已配好跳过
./scripts/deploy-to-production.sh      # 要 "yes" 确认一次
```

脚本做：pack → scp → ssh 远端 `openclaw plugins install --force` → 加 plugins.allow → 重启 gateway。

### 5.（可选）部 auto-writer 运营端 daemon

运营托管场景：每个用户一台 OpenClaw 主机，auto-writer 监听 Supabase `plugin_tokens` 变化，用户每次重绑会自动更新该主机的 openclaw.json + 重启 gateway：

```bash
export PRODUCTION_SSH_HOST='root@<host>'
export SUPABASE_SERVICE_ROLE_KEY='sb_secret_...'
export GREATLOVE_USER_ID='<用户 UUID>'
./scripts/cloud-auto-writer/install.sh
```

## 配置字段

插件需要两个字段（写在 OpenClaw 的 `channels.greatlove` 下）：

| 字段 | 说明 |
|---|---|
| `apiUrl` | `https://<project>.supabase.co/functions/v1/greatlove-plugin` |
| `pluginToken` | Supabase `plugin_tokens` 表里生成的 hex；APP 可吊销 |

详见 [`src/config-schema.ts`](../src/config-schema.ts)。

## 常用命令

```bash
pnpm type-check        # tsc --noEmit
pnpm lint
pnpm test              # vitest (暂无用例)
pnpm pack              # 生成 tarball

./scripts/dev-install.sh         # 重装 + 重启
./scripts/dev-up.sh              # web clients + 日志
./scripts/smoke-test.sh          # curl 冒烟（需要 PLUGIN_TOKEN env）
./scripts/test-pair-e2e.sh       # 全自动配对端到端
./scripts/deploy.sh [migrations|functions]    # 只部一部分
./scripts/deploy-to-production.sh             # 部到远程 OpenClaw
```

## Agent Tool 说明

`greatlove_pair`（定义在 `src/agent-tools.ts`）。OpenClaw LLM agent 可以在 chat 里调用：

- `action: "start"` — 请求 6 位验证码
- `action: "wait"` — 轮询等 APP 确认，成功后自动写 config

机制跟 WhatsApp 的 `whatsapp_login` 一样。要求 plugin 已 loaded + `plugins.allow` 包含 greatlove。

## Dashboard 集成

插件在 OpenClaw dashboard `/channels` 页的表现由 `channel.ts` 里的 `meta` 字段决定：

- `docsLabel` + `docsPath`：dashboard 显示的"说明链接"
- `exposure.{configured, setup, docs}`：控制在不同 tab 是否可见
- `loginWithQrStart/Wait`（`src/qr-login.ts`）：dashboard 的"Link"按钮 hook，目前被 WhatsApp 独占 `web.login.start` 路由所以不 active

## 开发状态

- ✅ 核心 channel 契约（gateway.startAccount, dispatch, setStatus）
- ✅ Realtime 订阅 + session 自动刷新
- ✅ Supabase Edge Function + migrations + RLS
- ✅ `/auth /send /ack /pair/*` 全套
- ✅ Agent tool `greatlove_pair`
- ✅ Self-install prompt + 预装路径
- ✅ my-chat + token-manager + 解绑 UI
- ✅ Auto-writer daemon（可选运营部署）
- ⏳ `directory.listGroups/listPeers`（返回空）
- ⏳ 测试覆盖（vitest 目录有但无实际用例）
- ⏳ myclaw-desktop 集成（下一阶段）

## 相关文档

- [架构深挖 + 内部原理](../CLAUDE.md)
- [用户 + 运营手册](./USER_GUIDE.md)
- [托管场景 prompt](./INSTALL_PROMPT.md)
- [自助安装 prompt](./SELF_INSTALL_PROMPT.md)
- [Auto-writer daemon](../scripts/cloud-auto-writer/README.md)
