# GreatLove 绑定 · 给终端用户的使用说明

## 你需要做的只有两件事

1. **打开你的 OpenClaw dashboard**（运营方给你的那个 URL，或是 https://zqxgpd63.myclaw.one）
2. **在 chat 输入框里说一句话**：

   > 绑定 GreatLove

就这样。AI 会自动：
- 请求一个 6 位验证码并显示给你
- 让你打开 GreatLove APP → AI 助手 → 输入那 6 位
- 轮询确认，写入配置，重启服务
- 告诉你 ✅ 已绑定

整个流程在 chat 对话里完成，**不需要命令行、不需要 Claude Code、不需要访问任何其他网页**。

---

## 前提：插件已被运营方预装

GreatLove 团队给你开通 OpenClaw 实例时已经装好了这个插件。你只要**绑定**，不需要**安装**。

## 实际对话会长这样

```
你：绑定 GreatLove

AI：✅ 已请求配对验证码。

    请按下面步骤操作：

    1. 打开 GreatLove APP
    2. 设置 → AI 助手 → 绑定 OpenClaw
    3. 输入验证码：347 291
    4. 点「确认」

    (5 分钟内有效)

    告诉我做完了，我会继续轮询确认。

你：[打开 APP，输 347291，点确认]
   好了

AI：✓ 绑定成功！已保存 token，正在重启服务...
    ✓ 已绑定 you@example.com

    现在回到 GreatLove APP 发一条消息，我会回复你。
```

## 如果 AI 没理解你的意思

更明确地说：

> 请调用 greatlove_pair 工具的 start action

---

# 🛠️ 给运营方的备注

## 前置条件

- 每台 OpenClaw 主机必须**预装** `@greatlove/openclaw-plugin`
- 插件必须加入 `plugins.allow` 白名单
- Gateway agent 配置要能调用 channel-level 工具（默认应该能）

## 预装用的命令

```bash
# 在给用户开通的那台 OpenClaw 主机上：
sudo -u openclaw openclaw plugins install github:microblue/claw-greatlove-plugin
# 或 tarball
sudo -u openclaw openclaw plugins install --force /path/to/greatlove-openclaw-plugin-0.1.0.tgz

# 加入白名单
# 编辑 ~/.openclaw/openclaw.json，把 "greatlove" 加到 plugins.allow 数组
systemctl restart openclaw-gateway
```

做完后 `openclaw plugins inspect greatlove` 应该显示 Status: loaded。

## 为什么选这种方式

- **OpenClaw agent 是 LLM（没 shell）** → 不能跑 bash 装插件
- **Dashboard UI 不支持插件自定义 UI** → 不能嵌入绑定网页
- **Agent tools 是官方扩展机制** → WhatsApp 的扫码登录就是用这个
- 用户说"绑定 GreatLove" → agent 自动调 `greatlove_pair` 工具 → 全程在 chat 里完成
