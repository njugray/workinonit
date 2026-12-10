# Disclaimer & Legal Notices / 免责声明

> **workin’ on it（在干着呢）** is an independent open-source macOS ambient screensaver utility. Please read the following notices carefully before using this software in workplace or shared environments.

---

## 1. Not a Security Lock Screen

- **workin’ on it** renders borderless fullscreen overlay windows (`NSWindow.Level.screenSaver`) on top of your desktop while **intentionally keeping your macOS user session unlocked and logged in**.
- It is **not** a substitute for the macOS Lock Screen (`⌃⌘Q`), FileVault disk encryption, loginwindow authentication, or organizational endpoint security controls.
- Although the app provides an optional **Touch ID / system password** button as a convenient fallback for dismissing the overlay when you forget your exit shortcut, the underlying operating system session remains authenticated at all times.
- **Do not** use **workin’ on it** to secure unattended devices in public, untrusted, or high-security environments. Always lock your Mac using macOS system lock whenever physical security or compliance policies require it.

## 2. Unattended Automation & Computer Use Responsibility

- One of the primary use cases of this app is keeping the macOS window server active so background AI agents and Computer Use tools can continue running while you step away from your desk.
- Granting accessibility, screen recording, terminal, or file-system permissions to any AI agent carries inherent operational risk. You are solely responsible for configuring sandboxing, approval boundaries, and supervision for all third-party AI tools running on your machine.

## 3. Passive Read-Only Monitoring & Accuracy

- **workin’ on it** detects local AI agent status strictly through **read-only, zero-touch observation** (macOS process table matching, process-gated `FSEvents`, local JSONL logs, read-only SQLite inspection, and local loopback status endpoints).
- The app never injects hooks, modifies external agent configurations, alters conversation logs, or transmits prompt contents, code, or session telemetry to any remote server. (When Sparkle automatic updates are enabled, only standard version-check requests are sent to GitHub Releases.)
- Because third-party AI agents frequently change their internal log schemas, process names, and storage paths, detected activity states and Token Voyage distance counters (`1 token = 1 m`) are **best-effort estimates** and are not guaranteed to match official billing dashboards.

## 4. Trademarks & Non-Affiliation

- All third-party product names, tool names, and trademarks referenced in this repository or displayed as plain-text labels in the app—including Apple, macOS, Metal, Touch ID, Anthropic, Claude, OpenAI, Codex, Google, Gemini, Antigravity, GitHub Copilot, Cursor, Windsurf, MiniMax, Qwen, Kimi, OpenCode, Cline, and other supported agent tools—are the property of their respective owners.
- **workin’ on it** is an independent open-source project and is **not** affiliated with, endorsed by, sponsored by, or officially connected to any of the companies or products listed above.

## 5. Warranty & Limitation of Liability

This software is provided **"AS IS"**, without warranty of any kind, express or implied, including but not limited to the warranties of merchantability, fitness for a particular purpose, non-infringement, uninterrupted display-awake operation, or power/thermal impact. In no event shall the authors or contributors be liable for any claim, damages, data loss, unintended agent actions, or security incidents arising from or in connection with the use of this software.

---

## 中文说明

### 1. 非系统级安全锁屏声明
- **workin’ on it（在干着呢）** 通过全屏顶层窗口覆盖桌面，其设计目的就是**有意保持 macOS 当前用户会话处于已登录、未锁定状态**，以便后台任务与 GUI/Computer Use 代理持续运行。
- 本应用**不能替代** macOS 系统锁屏（`⌃⌘Q`）、FileVault 磁盘加密或企业终端安全策略。
- 屏保内提供的 **Touch ID / 系统密码解锁** 按钮仅用于在忘记退出快捷键时兜底退出覆盖界面，底层系统会话并未进入操作系统级锁定状态。
- 在公共场所、不可信环境或有严格信息安全合规要求的办公场景下，离开电脑时请务必使用 macOS 原生系统锁屏。

### 2. 无人值守自动化与 Computer Use 风险
- 保持桌面会话活跃意味着后台 AI Agent 与 Computer Use 工具可以在你短暂离开工位期间继续操作窗口或执行命令。
- 请自行评估并合理配置所运行 AI 工具的权限边界、审批机制与沙箱隔离，用户需对第三方 Agent 产生的一切操作与结果自行承担责任。

### 3. 纯被动只读检测与数据准确性
- 本应用仅通过**只读、零侵入**方式在本地读取进程信息与日志/SQLite 状态，绝不篡改任何第三方 Agent 的配置或会话文件，也不会向任何远端服务器上传代码、对话内容或状态遥测（仅在启用自动更新时向 GitHub Releases 检查新版本）。
- 由于各第三方 AI 工具的日志格式、进程名与存储路径可能随版本更新而变化，应用展示的运行状态与 Token 航程统计（`1 token = 1 m`）仅供参考，不保证与官方计费账单完全一致。

### 4. 商标与无关联声明
- 本仓库及应用中提及或以文本标识展示的所有第三方产品名、工具名与商标（包括但不限于 Apple、macOS、Metal、Touch ID、Anthropic、Claude、OpenAI、Codex、Google、Gemini、Antigravity、GitHub Copilot、Cursor、Windsurf、MiniMax、Qwen、Kimi、OpenCode、Cline 等）均归各自权利人所有。
- **workin’ on it（在干着呢）** 为独立开源项目，与上述任何公司或产品均无官方关联、授权、赞助或背书关系。

### 5. 免责条款
本软件按 **“现状（AS IS）”** 提供，不附带任何明示或暗示的担保（包括但不限于适销性、特定用途适用性、持续防休眠可靠性或功耗/发热表现）。在任何情况下，作者及贡献者均不对因使用或无法使用本软件所导致的任何直接或间接损失、数据丢失、第三方 Agent 误操作或安全事件承担责任。
