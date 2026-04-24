# GreatLove · OpenClaw 用户使用手册

> **谁在读这个**
>
> - 你是 GreatLove 终端用户 → **看"用户篇"**
> - 你是 GreatLove 团队 / 部署方 → **看"运营篇"**
> - 开发者 → [README.md](../README.md)

---

# 👤 用户篇

## 它是啥

GreatLove APP 里那个 AI 助手跑在一个叫 **OpenClaw** 的程序上。每个用户（你）需要把自己的 APP 账号和一台 OpenClaw 绑定一次，之后 APP 聊天就通了。

## 绑定 = 1 个动作

你会收到**两样东西**：

1. **一台 OpenClaw** — 可以是我们给你开的云端实例（URL 比如 `claw-<你>.greatlove.club`），或你自己装的本地机器
2. **一段"魔法咒语"** — 就是 [INSTALL_PROMPT.md](./INSTALL_PROMPT.md) 里的那段话

### 操作流程

**在那台 OpenClaw 机器上，打开一个 Claude Code 窗口**（终端里打 `claude` 就行）

```
user@openclaw-host $ claude
  Claude Code 启动...
```

**把那段魔法咒语粘进去，按回车**。剩下的全部由 AI 自己完成：

```
AI: 好的，开始安装 GreatLove 插件...
    ✓ 插件下载 + 安装
    ✓ 请求绑定验证码

    ┌────────────────────┐
    │   🔑  3 4 7 2 9 1  │
    └────────────────────┘

    请打开 GreatLove APP：
      设置 → AI 助手 → 绑定 OpenClaw
      输入 347291，确认
    
    我在轮询（每 2 秒）...
```

**打开 APP，输验证码，确认**。几秒后回 Claude Code 看：

```
    ✓ 已绑定到 you@example.com
    ✓ 写入 ~/.openclaw/openclaw.json
    ✓ 重启 gateway
    ✓ 健康检查通过
    
    ✅ 绑定完成！现在 GreatLove APP 里发消息，AI 会回复你。
```

完事。打开 GreatLove APP，发个"你好"，AI 秒回。

### 如果哪里卡住了

AI 会用中文告诉你卡在哪一步、可能原因、怎么修。大多数情况是：

- **权限不够** → AI 提示你需要 `sudo`，你自己补 sudo 再让它继续
- **5 分钟没输验证码** → 超时，让 AI 重新来一次
- **网络不通** → 检查 OpenClaw 机器能不能连外网

---

## 日常使用

没有日常操作。装好后 APP 里聊天就行。

## 解除绑定

在 GreatLove APP 里：**设置 → AI 助手 → 已绑定的 OpenClaw → 选那条 → 解绑 / 删除**。被解绑的 OpenClaw 1 分钟内停止服务。

## 换机器 / 重装

魔法咒语重跑一次即可。老的那台 OpenClaw 可以去 APP 里解绑。

---

---

# 🛠️ 运营篇（GreatLove 团队）

负责：给用户提供 OpenClaw 实例 + 魔法咒语。

## 现状（2026-04-22）

- **插件已发布**：以 GitHub repo 形式，用户 / 自动化脚本都能拉
- **Supabase 后端已部**：`edaygteqqoqezshlxmmx.supabase.co`，表 + Edge Function + RLS 都在跑
- **生产 OpenClaw 示例实例**：`root@34.214.173.16` (`zqxgpd63.myclaw.one`)，插件预装好 (0.1.0)
- **可选自动化 daemon**：`scripts/cloud-auto-writer/` —— 跑在 OpenClaw 主机上，每次用户新建 plugin_token 自动写 config + 重启 gateway。已在 prod 上跑

## 给新用户准备一台实例，三步

### 1. 开一台 OpenClaw 主机

三选一：
- **Docker**（最快）：`docker run greatlove/openclaw-base`（TODO：打镜像）
- **AWS / DigitalOcean VM**：按 OpenClaw 官方文档装 + `openclaw gateway --daemon`
- **托管在 greatlove.club 域名**：用户一次性付费，你们开个 EC2 instance，反向代理 `https://claw-<user>.greatlove.club` → 那台 VM 的 18789 端口

### 2. 给用户分配两样东西

| 项 | 用户要做什么 |
|---|---|
| **OpenClaw 访问方式** | SSH / Web terminal / 预装了的 Claude Code 终端链接 |
| **魔法咒语**（INSTALL_PROMPT.md 那段） | 一键复制按钮或邮件模板 |

### 3. 运营端的 auto-writer（可选但推荐）

安装后，该主机上每次用户新生成 plugin_token（比如重装 / 换机），**auto-writer daemon** 自动把最新的 token 写进 config + 重启 gateway。不用 Claude Code 里每次都跑一遍。

**装它**：

```bash
export PRODUCTION_SSH_HOST='root@<host>'
export SUPABASE_SERVICE_ROLE_KEY='sb_secret_...'
export GREATLOVE_USER_ID='<用户 UUID>'     # 该主机服务哪个用户
./scripts/cloud-auto-writer/install.sh
```

装完就自动盯着 Supabase plugin_tokens 表变化。

## 监控 / 运维

```sql
-- 所有活跃绑定
select name, user_id, last_used from plugin_tokens where enabled=true;

-- 近 7 天每用户消息量
select sender_id, count(*) from messages
where created_at > now() - '7d'::interval
group by 1 order by 2 desc;
```

## 安全

- `service_role` 只出现在 Edge Function 和 auto-writer 的 `/etc/greatlove-auto-writer/env`（0600 root-only）
- 用户只握 `pluginToken`（在 plugin_tokens 表里可吊销，RLS 只能看到自己的）
- 作用域：pluginToken 能代表某用户收发消息，**不能**看别用户数据、改账号

## 需要帮助

- 仓库：https://github.com/microblue/claw-greatlove-plugin
- Issue：https://github.com/microblue/claw-greatlove-plugin/issues
