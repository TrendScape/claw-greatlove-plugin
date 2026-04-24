# 用户自助安装 + 绑定 prompt

给用户的两段话，在**他自己的 OpenClaw dashboard chat** 里依次粘贴。

## 前提

用户的 OpenClaw 用 `claude-cli` 作为 agent 后端（这是默认值）。agent 因此有 Bash + Edit 工具，能装插件。如果他的 OpenClaw 用 API-only 后端（anthropic / openai 直连），agent 没 shell → 他只能让管理员帮装，不能自助。

---

## 第一段 · 安装

用户在 OpenClaw chat 里粘贴这段：

```
请在这台 OpenClaw 主机上安装 GreatLove 插件。按下面步骤执行：

1. 从 GitHub 拉源码：
     git clone --depth 1 https://github.com/microblue/claw-greatlove-plugin.git /tmp/greatlove-plugin 2>/dev/null || (cd /tmp/greatlove-plugin && git pull)

2. 装依赖 + 打包：
     cd /tmp/greatlove-plugin
     (pnpm install --prod --ignore-scripts 2>/dev/null) || npm install --omit=dev --ignore-scripts
     (pnpm pack 2>/dev/null) || npm pack

3. 安装到 OpenClaw：
     openclaw plugins install --force /tmp/greatlove-plugin/greatlove-openclaw-plugin-*.tgz

   如果报权限错，可能需要 sudo -u openclaw 前缀。

4. 把 "greatlove" 加到 ~/.openclaw/openclaw.json 的 plugins.allow 列表（用 jq 或 python3 原地编辑）：
     python3 -c "
     import json, os, pathlib
     p = pathlib.Path.home() / '.openclaw/openclaw.json'
     c = json.load(p.open())
     a = c.setdefault('plugins', {}).setdefault('allow', [])
     if 'greatlove' not in a: a.append('greatlove')
     p.write_text(json.dumps(c, indent=2))
     print('allow:', a)
     "

5. 启用插件：
     openclaw plugins enable greatlove

6. 重启 gateway 让插件加载（会中断当前 chat，但之后重新连接即可）：
     systemctl restart openclaw-gateway
     或 systemctl --user restart openclaw-gateway
     或如果是管理服务，按你机器的方式

做完后告诉我：「插件已安装，重启 gateway 吧」；
我确认后执行重启，然后你需要打开一个**新的 chat** 并说"绑定 GreatLove"来完成配对——重启后 greatlove_pair 工具才会对 agent 可见。

每一步都用中文告诉我进度。如果某一步挂了，把错误告诉我，不要跳过。
```

---

## 第二段 · 绑定（重启后在**新 chat** 里）

```
绑定 GreatLove
```

就这一句。agent 会 pick up `greatlove_pair` 工具自动完成：
- 向 Edge Function 请求 6 位验证码
- 显示给用户，让去 GreatLove APP 输入
- 轮询等用户确认
- 写 config + 重启（可选）

---

## 为什么分两段

装插件需要 **restart gateway**，而 restart 会断掉当前 chat session —— 把这步和绑定混在一段 prompt 里，restart 一执行后面的步骤就中断了。所以强制分两段：

```
Phase 1 (装): install → allow → enable → restart
            ↓  当前 chat 断
           [用户打开新 chat]
Phase 2 (绑): "绑定 GreatLove" → agent 调 greatlove_pair 工具
```

---

## 这个 prompt 在什么场景不能用

- OpenClaw 的 agent 后端**不是** `claude-cli`（比如直接用 `anthropic` API）→ 没 Bash 工具 → 装不了。这种情况用户自己装不了，必须运营方预装。
- 用户的 OpenClaw 被 systemd managed 跑在受限用户下，`systemctl restart` 需要 sudo 而 agent 没 sudo 免密 → 会挂在第 6 步。让用户手动敲一次 systemctl 就行。
- 网络拉不到 github.com → 挂在第 1 步。

---

## 测试用法

跟运营你自己的 prod 机（`zqxgpd63.myclaw.one`）关系：

- 如果 prod **已装** 插件 → 直接让用户在 chat 说"绑定 GreatLove" 就够（跳过 Phase 1）
- 如果 prod **没装** → 用户用 Phase 1 自己装

当前 prod 已装，Phase 1 这段可以只作为"给那些没预装 OpenClaw 的用户用"。
