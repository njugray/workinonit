# AI Coding Agent 纯被动本地检测调研报告（macOS / 47 项全景清单）

> **调研基准时间**：2026-12-08  
> **适用项目**：`workinonit`（workin’ on it / 在干着呢）— macOS 14+ 非沙盒菜单栏屏保应用  
> **核心原则**：100% 纯被动、零侵入监测（不修改任何 Agent 配置、不安装 Hook / 插件 / Wrapper）

---

## 1. 调研边界与评级标准

### 1.1 纯被动技术红线

`workinonit` 作为非沙盒（Non-Sandboxed）`LSUIElement` 应用，在 **不触发 macOS TCC 敏感目录弹窗**（避免访问 `~/Desktop`、`~/Documents`、`~/Downloads`）、**不安装侵入式 Hook/MCP/Wrapper** 的前提下，仅通过以下 4 类只读本地手段采集 Agent 状态与 Token 消耗：

1. **FSEvents 目录监听 + 只读增量 JSONL/Log Tailer**：监听 `~/.<agent>/` 或 `${XDG_DATA_HOME:-~/.local/share}/<agent>/` 下的追加写会话日志，追踪 inode + byte offset，绝不保留 Prompt / 回复正文 / 命令参数等隐私内容。
2. **只读 SQLite WAL 查询（`SQLITE_OPEN_READONLY`）**：FSEvents 监听 `*.db` / `*.db-wal`，短开短关配短 `busy_timeout`，严禁在只读端留下或破坏 `-wal`/`-shm` sidecar。
3. **默认开启的本地回环状态服务 / 活跃 PID 注册文件**：仅消费官方 CLI **默认开启** 的 PID/租约文件或只读回环 HTTP/SSE 端点（如 `127.0.0.1`，严格校验 loopback Host）。
4. **macOS `libproc` 进程与打开文件描述符核验（`ProcessLivenessWatchdog`）**：用于辅助关联存活进程与已打开日志/租约文件，仅作“进程退出的降级核验”，不单凭进程存在伪造 `working`。

### 1.2 评级定义

| 评级 | 含义 | 判断标准 |
|---|---|---|
| **A 级** | 完整高置信纯被动支持 | 默认实时/近实时落盘，稳定覆盖 `working` / `tool_use` / `completed` / `error` / `idle`，多数原生包含 `waiting` 审批态与含 Cache 的 Token 明细 |
| **B 级** | 部分 / 粗粒度纯被动支持 | 默认落盘可读，但存在明显短板（如缺 `waiting_approval` 落盘、整文件覆写存在延迟、无本地 Token、或闭源新品待实机抓样证实） |
| **C 级** | 不建议深度纯被动支持 | 无全局会话目录且流式全程不落盘（如 Aider），或完全 Cloud-First 不落本地会话（如 Amp）；仅适合轻量 `libproc` 进程在线提示 |
| **D 级** | 纯被动不可行 | 完全无本地痕迹（本次 47 项本地 CLI 工具中 **0 项** 为 D 级） |

---

## 2. 总体统计与 4 大协议复用家族

### 2.1 全景分布（47 个条目 = 42 个工具家族 + 5 个同源/区域变体）

- **A 级（28 项，59.6%）**：含基线 3 项（`Claude Code`、`Codex`、`Antigravity` [含 DB]）+ 新增 25 项
- **B 级（17 项，36.2%）**：部分/粗粒度支持或待实机验证（其中 `Devin CLI`、`Ante` 实机补样确认后有升 A 潜力）
- **C 级（2 项，4.3%）**：`Aider`、`Sourcegraph Amp`
- **D 级（0 项）**

### 2.2 四大协议复用家族（以 4 套解析器覆盖 16 个工具）

1. **OpenCode SQLite WAL 家族（5 个）**
   - `OpenCode 2`、`OpenCode v1`、`Kilo Code CLI`、`Xiaomi MiMo Code`、`Z.ai ZCode`
   - 核心表均围绕 `session` / `message` / `part`（OpenCode 2 演进为 `session_v2` / `session_message` / `session_part`，可按 `tableExists("session_v2")` 自动分流）。
2. **Claude Code JSONL 家族（5 个）**
   - `Claude Code`、`Claude Agent Teams`、`OpenClaude`、`Qoder CLI`、`Qoder CLI 中国版`
   - 共享 `projects/<sanitized-cwd>/<session-id>.jsonl` 与 `type: user | assistant | system` 信封结构及 `subagents/agent-*.jsonl` 模式。
3. **Pi Tree-JSONL v3 家族（4 个）**
   - `Pi`、`OMP (Oh My Pi)`、`MiniMax Code`、`Augment Auggie 1.x`（闭源基于 Pi，待实机最终确认）
   - 共享树形 `id / parentId` JSONL 与 `message.role: user | assistant | toolResult` 状态与 `usage` 模型。
4. **Codex Rollout JSONL 家族（2 个）**
   - `Codex`、`ByteDance TRAE CLI 2.0`
   - 共享 `sessions/YYYY/MM/DD/rollout-*.jsonl` 与 `session_meta` / `event_msg` / `response_item` 协议。

### 2.3 Token（含 Cache）统计口径核心避坑清单

1. **`input_tokens` 是否已包含 Cache Read / Write（严禁盲加导致双倍计费）**：
   - **已包含 `cache_read`（Inclusive）**：`GitHub Copilot CLI`（含 read + write）、`Qoder CLI CN`（含 read）、`Z.ai ZCode`（有时含 read + write，须比对 `computed_total_tokens`）、`xAI Grok`（`inputTokens` 含 `cachedReadTokens`）、`Ante`（协议 `input_tokens` 含 cache）。
   - **不含 Cache（Exclusive）**：`Claude Code` / `Claude Agent Teams`、`Codex`、`OpenCode v1/v2`、`Kilo Code`、`MiMo Code`、`Gemini CLI`、`OpenClaude`、`Cline`、`Block Goose`、`Kimi Code`、`Pi`、`OMP`、`MiniMax Code`、`Cognition Devin`（`input_tokens` 仅非缓存部分）。
2. **流式重复行去重**：
   - `Claude Code`：按 `(message.id, requestId)` 去重取末值。
   - `Gemini CLI`：按 `MessageRecord.id` 去重（`recordToolCalls` / `recordMessageTokens` 会以相同 `id` 追加更新行）。
   - `Devin CLI`：按 `metadata.request_id` 去重。
   - `Tencent CodeBuddy`：按 `providerData.messageId` 取最大 total；且 **94% 的 usage 写在 `function_call` 行而非 assistant `message` 行**。
3. **无本地真实 Token（仅 Credits 或服务端计费）**：
   - `Cursor CLI`（完全云端计费，本地不落盘 Token）、`Kiro CLI V3`（仅 `credit`）、`Codebuff / Freebuff`（仅 `creditsUsed` + 上下文估算）、`Qoder CLI / CN`（第一方套餐模型默认全写 `0`，仅 BYOK 模型或实验开关 `QODERCN_EXPOSE_TOKEN_USAGE=1` 有值）。

---

## 3. 全景总览表（按社区热度排序 · Wave 0–3 规划）

> 排序规则：综合现实装机量、社区讨论度与工具生态热度，分 S / A / B / C 四个梯队。

| # | 热度 | Agent 工具（命令） | 协议家族 / 类别 | 核心 macOS 数据源 | 实时性 | `waiting` 落盘 | Token（含 Cache） | 纯被动评级 | 落地批次 |
|---:|:---:|---|---|---|---|---|---|:---:|:---:|
| 1 | S | **Claude Code** (`claude`) | Claude JSONL | `~/.claude/projects/*/*.jsonl` | 实时 JSONL | 仅交互工具(`AskUserQuestion`) | 完整（含 5m/1h cache） | **A** | 基线 + **Wave 0** |
| 1b | S | **Claude Agent Teams** (`orca claude-teams`) | Claude JSONL + Teams | 同上 + `subagents/` + `teams/*/{config,inboxes}.json` | 实时 + 整文件 | **有**(`inboxes`) | 完整（含 cache，需去重） | **A** | **Wave 0** |
| 2 | S | **OpenAI Codex** (`codex`) | Codex Rollout | `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` | 实时 JSONL | 仅交互工具 | 完整（含 cached） | **A** | 基线 |
| 3 | S | **Cursor CLI** (`cursor-agent` / `agent`) | Cursor 私有 | `~/.cursor/projects/<cwd>/agent-transcripts/*/*.jsonl` + `chats/*/*/store.db` | 稀疏实时 / WAL | **无** | **无**（云端计费） | **B** | **Wave 1** |
| 4 | S | **GitHub Copilot CLI** (`copilot`) | Copilot 事件流 | `~/.copilot/session-state/<uuid>/events.jsonl` + `workspace.yaml` | 实时 JSONL | **原生有**(`permission.requested`) | 完整（`inputTokens` 含 cache） | **A** | **Wave 1** |
| 5 | S | **Google Gemini CLI** (`gemini`) | Gemini JSONL | `~/.gemini/tmp/<slug>/chats/session-*.jsonl`（沙盒 `~/.cache/.gemini`） | 实时 JSONL | 无（仅内存） | 完整（按消息 `id` 去重） | **A** | **Wave 1** |
| 6 | S | **OpenCode v1** (`opencode` v1.x) | OpenCode SQLite | `~/.local/share/opencode/opencode.db` | 实时 SQLite WAL | 无（仅内存） | 完整（含 cache 读写） | **B** | **Wave 1** |
| 6b | S | **OpenCode 2** (`opencode2` / `v2.4+`) | OpenCode SQLite + SSE | `~/.local/state/opencode/service.json` (`127.0.0.1:49374`) + `opencode.db` | **实时 SSE + WAL** | **原生有**(`/api/permission/request`, `/api/form`) | 完整（`session_v2` 实时累加） | **A** | **Wave 1** |
| 7 | S | **Cline CLI** (`cline` v3+ & VS Code v4+) | Cline SQLite | `~/.cline/data/db/sessions.db` + `<sid>.messages.json` | 库实时 / JSON 整写 | 无（仅内存） | 完整（`metadata_json.usage`） | **B** | **Wave 1** |
| 8 | S | **Aider** (`aider`) | Markdown 目录文件 | `<git_root>/.aider.chat.history.md` | 仅回合结束写 | 无 | 仅近似缩写（`12k`） | **C** | 不深度支持 |
| 9 | S | **Google Antigravity** (`agy` + Desktop 2.0) | Antigravity SQLite + JSONL | `~/.gemini/{antigravity-cli,antigravity,antigravity-ide}/conversations/*.db` + `brain/.../transcript.jsonl` | DB 实时 / JSONL 略滞后 | **DB 有**(`status=9`) | 完整（含 `cache_read`） | **A** | 基线 + **Wave 0** |
| 10 | S | **OpenClaw** (`openclaw`) | OpenClaw 双 SQLite + zstd | `~/.openclaw/state/openclaw.sqlite` + `agents/<id>/agent/openclaw-agent.sqlite` | 实时 WAL | **原生有**(`operator_approvals`) | 完整（含 cache 读写） | **A** | Wave 3（高复杂） |
| 11 | A | **Pi** (`pi`) | Pi Tree-JSONL v3 | `~/.pi/agent/sessions/--<cwd>--/*.jsonl` | 同步 `appendFileSync` | 无内置审批 | 完整（读+写+cost） | **A** | Wave 2 |
| 11b | A | **OMP / Oh My Pi** (`omp`) | Pi 增强版（长持 fd） | `~/.omp/agent/sessions/<cwd>/*.jsonl` + `run/session-owners/` | 同步 `writeSync` | **原生有**(`tool_approval_requested`) | 完整（读+写+cost） | **A** | Wave 2 |
| 12 | A | **Qwen Code** (`qwen`) | 独立 JSONL + PID 表 | `~/.qwen/projects/<cwd>/chats/<sid>.jsonl` + `sessions/<pid>.json` | 实时异步队列 | 无（仅内存） | 含 cache read（write 并入 input） | **A** | **Wave 1** |
| 13 | A | **Kilo Code CLI** (`kilo`) | OpenCode SQLite | `~/.local/share/kilo/kilo.db` | 实时 SQLite WAL | 无（仅内存） | 完整（含 cache 读写） | **A** | **Wave 1** |
| 14 | A | **Continue CLI** (`cn`) | Continue 整文件 JSON | `~/.continue/sessions/<uuid>.json` + `logs/cn.log` | 同步非原子整写 | **有**(`status:"generated"`) | 完整（含 cache 读写） | **B** | Wave 3 |
| 15 | A | **Block Goose** (`goose`) | Goose SQLite | `~/.local/share/goose/sessions/sessions.db` | 事务实时写 | **原生有**(`actionRequired`) | 完整（`sessions` + `usage_ledger`） | **A** | Wave 2 |
| 16 | A | **AWS Kiro CLI** (`kiro-cli`) | Kiro V3/V2/V1 | `~/.kiro/sessions/<hash>/sess_<uuid>/messages.jsonl`（V2 `.jsonl` / V1 SQLite） | V3 实时追加 | V3 **有**(`pending_interaction`) | V3 仅 credits；V2 含 cache | **B** | Wave 2 |
| 17 | A | **Sourcegraph Amp** (`amp`) | Cloud-First | 仅 `~/.cache/amp/logs/{cli.log,threads/*.log}`（对话在云端） | 仅诊断日志 | 无 | **不可被动读**（需 export） | **C** | 不深度支持 |
| 18 | A | **Factory Droid** (`droid`) | Droid JSONL + JSON | `~/.factory/sessions/<proj>/<uuid>.{jsonl,settings.json}` | 实时 JSONL | 无 | 会话累计（`.settings.json`） | **B** | Wave 2 |
| 19 | A | **Meta Muse Code** (`muse`) | Muse 事件溯源 JSONL | `~/.local/share/muse/sessions/YYYY/MM/DD/<uuidv7>/session.jsonl` | 实时事件追加 | **原生有**(`approval.requested`) | 完整（含 cache/reasoning） | **A** | Wave 2 |
| 20 | A | **xAI Grok Build** (`grok`) | Grok 双 JSONL + PID 表 | `~/.grok/sessions/<cwd>/<uuid>/{events,updates}.jsonl` + `active_sessions.json` | 无缓冲实时写 | **原生有**(`phase_changed: permission_prompt`) | 完整（`updates.jsonl` + `unified.jsonl`） | **A** | Wave 2 |
| 21 | A | **Cognition Devin CLI** (`devin`) | Devin SQLite / JSONL | `~/.local/share/devin/cli/{sessions.db, sessions/<id>/log.jsonl}` | WAL / JSONL 实时 | 枚举待实机抓包 | 完整（按 `request_id` 去重） | **B** | Wave 3（待补样） |
| 22 | A | **DeepSeek Harness** (`dsh`) | DSH 帧压缩 zstd | `~/.dsh/sessions/<proj>/<sid>/v<N>.jsonl.zstd` + `session.lock` | 200ms 批刷 fsync | **原生有**(`approval/asked`) | 完整（含 cache/reasoning） | **A** | Wave 3（需 zstd） |
| 23 | A | **ByteDance TRAE CLI** (`traecli`) | Codex 变体 JSONL | `~/.trae/cli/sessions/YYYY/MM/DD/rollout-*.jsonl` + `state_5.sqlite` | 实时 JSONL | 未证实 | 继承 Codex `token_count` | **B** | Wave 2 |
| 24 | A | **Moonshot Kimi Code** (`kimi`) | Kimi Wire JSONL | `~/.kimi-code/sessions/<cwd>/<sid>/agents/main/wire.jsonl`（旧 `~/.kimi/`） | 实时追加 | **原生有**(`interaction.request`) | 完整（`usage.record`） | **A** | **Wave 1** |
| 25 | A | **Charm Crush** (`crush`) | OpenCode 亲缘 SQLite | `~/.local/share/crush/projects.json` → `<proj>/.crush/crush.db` | 流式实时 WAL | 无（仅内存） | 仅末步累计（无独立 cache） | **B** | Wave 3 |
| 26 | A | **Mistral Vibe** (`vibe`) | Vibe v3 Unified | `~/.vibe/logs/session/.leases/` + `unified/<id>/{meta.json,tool-calls.jsonl}` | 仅部分公开实时 | 私有 journal 待解包 | 公开仅 `context_tokens` | **B** | Wave 3（待解包） |
| 27 | B | **Alibaba Qoder CLI** (`qodercli`) | Claude 变体 JSONL | `~/.qoder/projects/<slug>/<sid>.jsonl` + `<sid>/state.json` | 实时 JSONL | 无（`AskUserQuestion` 可识别） | 第一方默认 `0`，BYOK 有值 | **B** | Wave 2 |
| 27b | B | **Qoder CLI 中国版** (`qoderclicn`) | Claude 变体 JSONL | `~/.qoder-cn/projects/<slug>/<sid>.jsonl`（**注意 `-cn`**） | 实时 JSONL | 同上 | 同上（CN `input` 含 `cache_read`） | **B** | Wave 2 |
| 28 | B | **Tencent CodeBuddy** (`codebuddy`) | Claude + Responses JSONL | `~/.codebuddy/projects/<cwd>/<sid>.jsonl` | 实时 JSONL | 无 | 完整（**94% 在 `function_call` 行**） | **A** | Wave 2 |
| 29 | B | **Z.ai ZCode** (`zcode`) | OpenCode SQLite | `~/.zcode/cli/db/db.sqlite`（含 `session_runtime_presence`） | 实时 SQLite WAL | 无（仅内存） | 完整（注意扣减 inclusive 重叠） | **A** | **Wave 1** |
| 30 | B | **MiniMax Code** (`mcode`) | SQLite 锁 + Pi JSONL | `~/.minimax/v2/sqlite/runtime-state.sqlite` + `v2/sessions/.../messages.jsonl` | 实时 WAL | **问卷有**(`questionnaire_requests`) | 完整（权威在 `messages.jsonl`） | **A** | Wave 2 |
| 31 | B | **Xiaomi MiMo Code** (`mimo`) | OpenCode SQLite | `~/.local/share/mimocode/mimocode.db` | 实时 SQLite WAL | **有 MCP `elicitation`** | 完整（与 OpenCode 一致） | **A** | **Wave 1** |
| 32 | B | **Augment Auggie** (`auggie`) | 1.x Pi 重写(推断) | `~/.augment/sessions/`（1.x 精确路径闭源待实机证实） | 1.x 推测实时 | 无 | 0.x 有；1.x 闭源未证实 | **B** | Wave 3（待实机） |
| 33 | B | **Atlassian Rovo Dev** (`acli rovodev`) | Pydantic AI JSON | `~/.rovodev/sessions/<uuid>/{session_context.json,metadata.json}` | 步/轮整写 | 无 | 完整（含 cache 读写） | **B** | Wave 3 |
| 34 | B | **Nous Hermes Agent** (`hermes`) | Hermes SQLite + PID 租约 | `~/.hermes/state.db` + `~/.hermes/runtime/active_sessions.json` | 步级事务写 | 无 | 完整（`sessions` + `session_model_usage`） | **A** | Wave 3 |
| 35 | B | **Codebuff** (`codebuff`) | Manicode 整文件 JSON | `~/.config/manicode/projects/<base>/chats/<id>/{chat-messages,run-state}.json` | ~5s 原子覆写 | 仅 `ask-user` | 无（仅 `creditsUsed`） | **B** | Wave 3 |
| 35b | B | **Freebuff** (`freebuff`) | Manicode 共享目录 | **与 Codebuff 完全共享 `~/.config/manicode/`**（Keychain 差异） | 同上 | 仅 `ask-user` | 无（同上） | **B** | Wave 3 |
| 36 | B | **OpenClaude** (`openclaude`) | Claude 增强 + PID 状态 | `~/.openclaude/sessions/<pid>.json` + `projects/*/*.jsonl` + `usage/events/` | 极高实时写 | **原生有**(`waiting` + `waitingFor`) | 完整（全路由账本 + 转录） | **A** | Wave 3 |
| 37 | B | **DeepSeek Reasonix** (`reasonix`) | Reasonix 多通道 JSONL | `~/.reasonix/projects/<slug>/sessions/<stem>.{events,adjudication,execution,wire}.jsonl` + `.lease.json` | 实时追加 | **原生有**(`.adjudication.jsonl`) | 完整（`stats/YYYY-MM-DD.jsonl` 全局统计） | **A** | Wave 3 |
| 38 | C | **Prime Agent** (`prime-agent`) | Pi/RLM + Recovery JSONL | `~/.prime/agent/daemon-workers/*/*.recovery.jsonl` + `sessions/<uuidv7>.jsonl` | 立即 `fsync` | 无（全自主 RLM） | 完整（含 cache + ledger） | **A** | Wave 3 |
| 39 | C | **Jcode** (`jcode`) | 原生 RAII PID 目录 + JSONL | `~/.jcode/{active_pids,streaming_pids,internal_pids}/` + `sessions/*.journal.jsonl` | 毫秒级 | 仅 `ask_user` | 完整（含 cache 读写） | **A** | Wave 3 |
| 40 | C | **Ante** (`ante`) | Ante `EventMsg` JSONL | `~/.ante/sessions/<ses_ULID>/events.jsonl` + `run/jobs/*/status.json` | 闭源 flush 未证实 | 协议有 `TurnPause` | 协议含 cache（待实机证实） | **B** | Wave 3 |
| 41 | C | **Autohand Code** (`autohand`) | 心跳 JSON + JSONL | `~/.autohand/active-agents/<id>.json` + `sessions/<id>/conversation.jsonl` | status 实时 / phase 5s | **有**(`waiting_input`) | 完整（`metadata.json`） | **A** | Wave 3 |
| 42 | C | **Command Code** (`command-code`) | 状态注册 JSON + JSONL | `~/.commandcode/session-messages/<uuid>.json` + `projects/*/*.jsonl` | `≤1s` 状态 / 轮末 JSONL | **原生有**(`waiting_approval` / `waiting_question`) | 完整（含 1h cache + cost） | **A** | Wave 3 |

---

## 4. 分梯队详细检测方案与技术细节

### 4.1 S 级 · 第一梯队（1–10）

#### 1. Claude Code & Claude Agent Teams（`claude` / `orca claude-teams`）— 评级：**A**
- **参考资料**：[Claude Agent Teams Docs](https://code.claude.com/docs/en/agent-teams) / `anthropics/claude-code`
- **macOS 路径与覆盖**（基目录 `${CLAUDE_CONFIG_DIR:-~/.claude}`）：
  - 主会话 & 分屏 teammate：`~/.claude/projects/<sanitized-cwd>/<session-id>.jsonl`（分屏 teammate 记录顶层带 `teamName`、`agentName`）。
  - In-process teammate & Subagent：`~/.claude/projects/<sanitized-cwd>/<lead-session-id>/subagents/[<subdir>/]agent-<agentId>.jsonl` + `.meta.json`（注意 `isSidechain: true` 且 `sessionId` 为父 Lead ID，必须用 `(sessionId, agentId)` 组合键隔离，并过滤首条仅 `"Warmup"` 预热探测文件）。
  - 团队与邮箱：`~/.claude/teams/{team-name}/config.json`、`~/.claude/teams/{team-name}/inboxes/team-lead.json`（整文件覆写 JSON；`CLAUDE_CODE_TASK_LIST_ID` 可覆盖 `~/.claude/tasks/{team-name}/`）。
- **进程名特征**：原生 CLI 为 Bun 编译 `claude`；旧 npm 安装为 `node`；`orca claude-teams` 由 Electron/Node 拉起 `claude --teammate-mode auto`。
- **状态与 Token**：
  - 修复要点：`isApiErrorMessage: true` 在实机 JSONL 中出现在 **`type == "assistant"`**（`message.model == "<synthetic>"`），而非仅在 `system` 行。
  - `inboxes/team-lead.json`（每项 `text` 为 JSON 字符串）含 `type == "permission_request"`（`waitingApproval`）、`plan_approval_request`（`waitingInput`）、`shutdown_approved`（teammate 退出）与每 2–4s 的 `idle_notification` 心跳（注意防刷屏）。
  - Token 在 `assistant.message.usage`（`input_tokens`, `output_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`），按 `(message.id, requestId)` 去重取末值。

#### 2. OpenAI Codex（`codex`）— 评级：**A**（已有基线）
- **macOS 路径与覆盖**：`${CODEX_HOME:-~/.codex}/sessions/YYYY/MM/DD/rollout-*.jsonl`。
- **状态与 Token**：`session_meta`（区分 CLI/Desktop/IDE）、`event_msg`（`task_started`, `task_complete`, `turn_aborted`, `rate_limit`, `error`, `token_count`）、`response_item`（`function_call` / `custom_tool_call` / `request_user_input`）。

#### 3. Cursor CLI（`cursor-agent` / `agent`）— 评级：**B**
- **参考资料**：[Cursor CLI Docs](https://cursor.com/docs/cli/reference/configuration)
- **macOS 路径与覆盖**：数据根 `${CURSOR_DATA_DIR:-~/.cursor}`（配置 `CURSOR_CONFIG_DIR` > `$XDG_CONFIG_HOME/cursor` > `~/.cursor`）：
  - JSONL 转录：`~/.cursor/projects/<sanitized-cwd>/agent-transcripts/<sid>/<sid>.jsonl`（兼容旧扁平 `<sid>.jsonl` 及 `subagents/*.jsonl`）。
  - SQLite 库：`~/.cursor/chats/<md5(cwd)>/<sid>/store.db`（WAL，混合 AI-SDK JSON 与未公开 protobuf）。
  - 活体标记：`~/.local/share/cursor-agent/versions/<ver>/.running/<pid>`、`worker.sock`。
- **进程名特征**：`cursor-agent` / `agent` / 内置 `node`；存在后台常驻 worker。
- **状态与 Token**：
  - JSONL：`role == "user"` → `working(thinking)`；`role == "assistant"` 含 `tool_use` → `working(tool_use)`；`type == "turn_ended"`（`status == "success"` → `completed`，其余 → `error`）。
  - **局限**：JSONL 无逐行时间戳、无 `tool_result`、无 `waiting_approval`（批准与跳过命令落盘完全一致）；**本地不记录任何 Token/Cache**（服务端计费）；`store.db` 预留了 `blobEncryptionKey`。

#### 4. GitHub Copilot CLI（`copilot`）— 评级：**A**
- **参考资料**：[github/copilot-cli](https://github.com/github/copilot-cli) / [github/copilot-sdk](https://github.com/github/copilot-sdk)
- **macOS 路径与覆盖**：`${COPILOT_HOME:-~/.copilot}`：
  - 主事件流（append-only JSONL）：`~/.copilot/session-state/<uuid>/events.jsonl`（旧版 `<uuid>.jsonl`）。
  - 元数据：`~/.copilot/session-state/<uuid>/workspace.yaml`（`cwd`, `repository`, `branch`）。
  - 索引库：`~/.copilot/session-store.db`（WAL，仅按轮结算 `turns`，实时流务必听 `events.jsonl`）。
- **进程名特征**：原生 Node SEA `copilot`（npm 安装为 `node` 运行 `cli-main.js`）。
- **状态与 Token**：
  - `session.start`/`session.resume`、`user.message`/`assistant.turn_start`/`assistant.reasoning` → `working(thinking)`；`tool.execution_start`（或 `assistant.message.toolRequests[]`）→ `working(tool_use)`；**`permission.requested`**（`resolvedByHook != true`）→ `waitingApproval`；**`user_input.requested`** / `ask_user` → `waitingInput`；`assistant.turn_end` / `session.task_complete` → `completed`；`session.error`(`rate_limit`) / `abort` → `error`。注意忽略 `model.model_call_*` 标题辅助调用。
  - Token 在 `session.usage_record`（`data.usage.{inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens, reasoningTokens}`，注意 **`inputTokens` 已含 `cacheReadTokens + cacheWriteTokens`**）。

#### 5. Google Gemini CLI（`gemini`）— 评级：**A**
- **参考资料**：[google-gemini/gemini-cli](https://github.com/google-gemini/gemini-cli)
- **macOS 路径与覆盖**：`${GEMINI_CLI_HOME:-~}/.gemini`（macOS `SANDBOX=sandbox-exec` 时运行时写入 **`~/.cache/.gemini`**）：
  - 主会话 JSONL（实时 `fs.appendFileSync`）：`tmp/<project-slug>/chats/session-*.jsonl`（子代理 `chats/<parentId>/<sid>.jsonl`），工作区路径见同级 `.project_root` 或 `projects.json`。
- **进程名特征**：`node`（cmdline 含 `gemini` / `@google/gemini-cli`）。
- **状态与 Token**：
  - 跳过 `$set` / `$patch` / `$rewindTo` 行；`type == "user"` → `thinking`；`type == "gemini"` 含 `toolCalls[].status == "scheduled"` → `tool_use`；同 `id` 行追加 `success|error|cancelled` → `toolCompleted`；无 `toolCalls` 的 `gemini` → `completed`；`type == "error"` → `failed`。`awaiting_approval` 仅内存，不落盘。
  - Token 在 `gemini.tokens.{input, output, cached, thoughts, tool, total}`，**必须按消息 `id` 去重（last-wins）**。

#### 6. OpenCode v1 (`opencode` v1.x) — 评级：**B** & OpenCode 2 (`opencode2` v2.4+) — 评级：**A**
- **参考资料**：[anomalyco/opencode](https://github.com/anomalyco/opencode)
- **macOS 路径与覆盖**（XDG）：`${XDG_DATA_HOME:-~/.local/share}/opencode/opencode.db`（WAL，覆盖 `OPENCODE_DB` / 非稳定通道 `opencode-<channel>.db`）；v2 默认写入状态服务注册 **`${XDG_STATE_HOME:-~/.local/state}/opencode/service.json`**。
- **进程名特征**：原生 `opencode` / `opencode2`（`v2` 常驻 `opencode serve --service`，默认监听 `127.0.0.1:49374`）。
- **状态与 Token**：
  - **OpenCode 2**：首选回环服务 `GET /api/event`（SSE）、`GET /api/permission/request`、`GET /api/form`（需 Basic Auth `opencode:<password>` 且严格校回环地址）；兜底读取 SQLite `session_v2`（含 `time_busy`, `time_idle`, `idle_outcome`, `time_compacting`, `time_suspended`）+ `session_part`（`state.status`: `streaming`/`running`）。
  - **OpenCode v1**：仅 SQLite `session` + `message` + `part`（`state.status`: `pending`/`running`，审批与提问仅驻留内存）。
  - Token：`session` / `session_v2` 表的 `cost`, `tokens_input`, `tokens_output`, `tokens_reasoning`, `tokens_cache_read`, `tokens_cache_write`（v2 实时增量更新）。

#### 7. Cline CLI（`cline` v3+ & VS Code v4+）— 评级：**B**
- **参考资料**：[cline/cline](https://github.com/cline/cline)
- **macOS 路径与覆盖**：`${CLINE_DB_DATA_DIR:-${CLINE_DATA_DIR:-~/.cline/data}/db}/sessions.db`（WAL，**CLI v3 与 VS Code 扩展 v4 共享**）+ `<sid>/<sid>.messages.json`。
- **进程名特征**：原生 Bun 二进制 `cline`。
- **状态与 Token**：`sessions` 表原生含 `source`（`cli`/`vscode`/`desktop`/`subagent`）、`pid`、`status`（`running`/`pending`/`completed`/`failed`/`cancelled`/`idle`）、`is_subagent`、`cwd`/`workspace_root`；`metadata_json.usage` / `aggregateUsage` 含完整 `inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheWriteTokens`, `totalCost`。审批弹窗仅内存回调。

#### 8. Aider（`aider`）— 评级：**C**（不深度支持）
- **原因**：无全局会话目录，按仓库分散写入 `<git_root>/.aider.chat.history.md`；LLM 流式回复全在内存不落盘，仅结束时整段写 Markdown；Token 仅为缩写文本（如 `12k`）；`--analytics-log` JSONL 默认关闭且不含独立 cache 字段。建议仅作 `libproc` 进程存在 + CWD 轻量提示。

#### 9. Google Antigravity（`agy` / `agy acp` / Desktop 2.0 / IDE）— 评级：**A**（DB+JSONL）/ **B**（仅 JSONL）
- **macOS 路径**：`${ANTIGRAVITY_GEMINI_DIR:-~/.gemini}` 下并存 **3 个根目录**：`antigravity-cli/`、`antigravity/`（Desktop 2.0，无 `cache/last_conversations.json`）、`antigravity-ide/`（排除 `antigravity-backup/`）。
- **双数据源**：
  - **SQLite 权威库**：`<root>/conversations/<uuid>.db`（WAL），无需解 protobuf 即可查 `steps` 表最新 `idx, step_type, status`：`status == 9` 为 **`WAITING`**，`step_type == 17` 为 `ERROR_MESSAGE`，`step_type == 23` 为 `CHECKPOINT`，`status == 2` 为 `RUNNING`，`status == 3` 为 `DONE`，`status ∈ {6, 12}` 为 `CANCELED/INTERRUPTED`。
  - **JSONL 镜像**：`brain/<uuid>/.system_generated/logs/transcript.jsonl`。必须过滤 `is_daemon: true` 与 `SYSTEM_MESSAGE`，将 `ERROR_MESSAGE`（即使 `status: "DONE"`）识别为 `.turnFailed(.failed)`，为 `GENERIC` 工具步继承上一条 `PLANNER_RESPONSE.tool_calls` 分类。
- **进程名**：`agy` / `antigravity` / `language_server`（Desktop 后端）。
- **Token**：`PLANNER_RESPONSE` 与 DB `metadata` 含 `input_tokens`, `output_tokens`, `cache_read_tokens`（未证实 `cache_write_tokens`）。

#### 10. OpenClaw（`openclaw`）— 评级：**A**（高工程复杂度）
- **macOS 路径**：`${OPENCLAW_STATE_DIR:-~/.openclaw}`（2026 已默认迁至 SQLite）：`state/openclaw.sqlite`（含持久化审批表 **`operator_approvals`**）、`agents/<id>/agent/openclaw-agent.sqlite`（`session_nodes` + `transcript_events` [含 `event_zstd` BLOB]）、`logs/openclaw-YYYY-MM-DD.log`、默认 Gateway `127.0.0.1:18789`（需鉴权）。
- **注意**：需内置 zstd 解压且离线时严禁触发 sidecar/seal 校验变更（PG/远程 Gateway 模式下退化为 B）。

---

### 4.2 A 级 · 第二梯队（11–26）

#### 11 & 11b. Pi (`pi`) — **A** & OMP / Oh My Pi (`omp`) — **A**
- **Pi (`earendil-works/pi`)**：`${PI_CODING_AGENT_SESSION_DIR:-${PI_CODING_AGENT_DIR:-~/.pi/agent}/sessions}/--<cwd>--/*.jsonl`；`appendFileSync` 实时树形 JSONL；完整 `input, output, cacheRead, cacheWrite, reasoning, cost`；无内置审批事件，无 PID 映射。
- **OMP (`can1357/oh-my-pi`)**：`~/.omp/agent/sessions/<cwd>/*.jsonl`（首行 256B 定长就地覆写 `title` 槽；若已迁至 `$XDG_DATA_HOME/omp` 则用 XDG 路径）+ `~/.omp/run/session-owners/<sid>` 锁文件；`O_APPEND` 长持 fd；原生落盘 **`tool_approval_requested`**（弹窗前先 `flush`）、`tool_execution_start`、`session_exit`；完整 Token。

#### 12. Qwen Code (`qwen`) — 评级：**A**
- **参考资料**：[QwenLM/qwen-code](https://github.com/QwenLM/qwen-code)
- **macOS 路径与覆盖**：`${QWEN_RUNTIME_DIR:-${QWEN_HOME:-~/.qwen}}`：
  - 现已脱离 Gemini 格式，独立落盘 JSONL：`~/.qwen/projects/<sanitizedCwd>/chats/<sid>.jsonl`（实时异步串行追加）。
  - **PID 活跃注册表**：`~/.qwen/sessions/<pid>[-\<8hex\>].json`（启动建、退出删）与 `chats/<sid>.runtime.json` sidecar。
- **状态与 Token**：`type: user | assistant (message.parts[].functionCall) | tool_result | system (turn_result / tool_loop_end / agent_retry)`；`usageMetadata.{promptTokenCount, candidatesTokenCount, cachedContentTokenCount, thoughtsTokenCount}`（注意 Anthropic 适配器将 `cache_creation` 并入 `promptTokenCount`）。审批仅内存态。

#### 13. Kilo Code CLI (`kilo`) — 评级：**A**
- **macOS 路径**：`${XDG_DATA_HOME:-~/.local/share}/kilo/kilo.db`（`KILO_DB` 覆盖；原生 Bun 进程 `kilo`）。
- **复用结论**：OpenCode v1 直接 Fork，表 `session`, `message`, `part`（`pending`/`running`）与全量 `tokens` 字段可 100% 复用 `OpenCodeFamilySQLiteReader`。审批仅内存。

#### 14. Continue CLI (`cn`) — 评级：**B**
- **macOS 路径**：`${CONTINUE_GLOBAL_DIR:-~/.continue}/sessions/<uuid>.json` + `logs/cn.log`。
- **关键细节**：`toolCallStates[].status == "generated"` 代表等待工具审批，`calling` 代表执行中；含完整 `session.usage`（含 `cachedTokens`, `cacheWriteTokens`）；但整文件**非原子 `writeFileSync`** 且顶层报错不入 session JSON，解析需防半写读崩。

#### 15. Block Goose (`goose`) — 评级：**A**
- **macOS 路径**：macOS 同样走 XDG `${XDG_DATA_HOME:-~/.local/share}/goose/sessions/sessions.db`（`GOOSE_PATH_ROOT` 可改为 `<root>/data/sessions/sessions.db`）；原生 Rust 进程 `goose` / `goosed`。
- **亮点**：状态机先落库再弹窗 **`actionRequired`**（`toolConfirmation` / `elicitation`），含 `sessions` 与逐次 `usage_ledger` 双表（含 cache 读写 + cost）。

#### 16. AWS Kiro CLI (`kiro-cli`) — 评级：**B**
- **三代格式**：V3 默认 `~/.kiro/sessions/<hash>/sess_<uuid>/messages.jsonl`（不读 `KIRO_HOME`，含 `pending_interaction` 审批实时落盘，**但 `usage_summary` 仅 `credit` 无真实 Token**）；V2 `${KIRO_HOME:-~/.kiro}/sessions/cli/<uuid>.json[l]`（含 cache Token 但 Auto 常为 0）；V1 `~/Library/Application Support/kiro-cli/data.sqlite3`。进程名 `kiro-cli-chat`。

#### 17. Sourcegraph Amp (`amp`) — 评级：**C**（不深度支持）
- **原因**：现代版采用 Cloud-First（Rivet WS 同步），Thread 与 `usageLedger` 仅存服务端；本地仅 `~/.cache/amp/logs/cli.log` 与 `~/.local/share/amp/history.jsonl`，无法纯被动读取状态流与 Token。

#### 18. Factory Droid (`droid`) — 评级：**B**
- **macOS 路径**：`${FACTORY_HOME_OVERRIDE:-~}/.factory/sessions/<projectKey>/<uuid>.{jsonl,settings.json}`。
- **状态与 Token**：JSONL 含 `session_start`, `message`（`thinking` / `tool_use` / `tool_result`）, `todo_state`, `compaction_state`，**无显式 `waiting_approval`**；`.settings.json` 存累计 `tokenUsage.{inputTokens, outputTokens, cacheCreationTokens, cacheReadTokens, thinkingTokens}`（无逐 turn 拆分）。

#### 19. Meta Muse Code (`muse`) — 评级：**A**
- **macOS 路径**：`${XDG_DATA_HOME:-~/.local/share}/muse/sessions/YYYY/MM/DD/<uuidv7>/session.jsonl`（`subagent/<id>/session.jsonl` + `session-index.db`）。
- **进程名**：bash 包装启动版本化原生二进制 `muse-bin-<version>`（且日志 `route_facts` 含 `pid`）。
- **亮点**：append-only 事件溯源包含 `approval.requested`/`decision_applied` 及 `model_completed.usage.{input_tokens, output_tokens, cached_tokens, cache_read_tokens, cache_write_tokens, reasoning_tokens}`。

#### 20. xAI Grok Build (`grok`) — 评级：**A**
- **参考资料**：[xai-org/grok-build](https://github.com/xai-org/grok-build)（开源 Rust）
- **macOS 路径**：`${GROK_HOME:-~/.grok}/active_sessions.json`（实时 PID 映射）+ `sessions/<enc-cwd>/<uuid>/{events.jsonl, updates.jsonl, summary.json, signals.json}` + `logs/unified.jsonl`。
- **亮点**：`events.jsonl` 无缓冲 `write_all` 实时写入精确 5 态 `phase_changed`（`waiting_for_model`/`streaming_reasoning`/`streaming_text`/`tool_execution`/`permission_prompt`）+ `permission_requested`；`updates.jsonl` 含 `cachedReadTokens` / `reasoningTokens` / `costUsdTicks`。

#### 21. Cognition Devin CLI (`devin`) — 评级：**B**
- **macOS 路径**：`${DEVIN_SESSIONS_DIR:-${XDG_DATA_HOME:-~/.local/share}/devin/cli}`，处于 `sessions.db`（WAL）与 `sessions/<id>/{meta.json,log.jsonl}` 双轨演进中，新版由 `devin daemon` 单进程服务多会话。含逐请求 `metrics.{input_tokens, output_tokens, cache_read_tokens, cache_creation_tokens}`（需按 `request_id` 去重），`tool_call_state` 审批枚举待实机抓包确认后可升 A。

#### 22. DeepSeek Harness (`dsh`) — 评级：**A**
- **参考资料**：[deepseek-ai/deepseek-harness](https://github.com/deepseek-ai/deepseek-harness)
- **macOS 路径**：`${DSH_HOME:-~/.dsh}/sessions/<proj>/<sid>/v<N>.jsonl.zstd`（默认拼接校验 zstd 帧 + `session.lock`，可选 SQLite）。200ms 批刷 fsync，含 `approval/asked`、`tool/call` 及全量 cache/reasoning Token。接入需内置 `libzstd` 增量逐帧解包。

#### 23. ByteDance TRAE CLI (`traecli` 2.0 / 1.x / `trae-agent`) — 评级：2.0 **B** / 开源 **C+**
- **区分**：商业 TRAE CLI 2.0 (`traecli`/`traex`) 为 `codex-rs` 闭源 Rust Fork，写入 `~/.trae/cli/sessions/YYYY/MM/DD/rollout-*.jsonl` + `state_5.sqlite` + `history.jsonl`（可用 `TRAE_HOME`/`TRAECLI_HOME` 覆写），直接复用 Codex 解析器思路并适配 `history_mutation` 与 `task_complete.error`；旧 1.x 写 `~/Library/Caches/coco/sessions/<uuid>/events.jsonl`；开源 `trae-agent` 仅写 `<CWD>/trajectories/*.json`；TRAE IDE 库受 SQLCipher 加密不可读。

#### 24. Moonshot Kimi Code (`kimi`) — 评级：**A**
- **参考资料**：[MoonshotAI/kimi-code](https://github.com/MoonshotAI/kimi-code)
- **macOS 路径**：现行 TS 版写 `${KIMI_CODE_HOME:-~/.kimi-code}/sessions/<cwdKey>/<sid>/agents/main/wire.jsonl` + `locks/sessions/` + `database/session-index-v4.sqlite`；旧归档 Python 版写 `${KIMI_SHARE_DIR:-~/.kimi}/sessions/<hash>/<sid>/wire.jsonl`。
- **亮点**：同步逐行追加 `wire.jsonl`，持久化区分 **`interaction.request`**（`kind: "approval" | "question" | "user_tool"`）与 `turn.ended`（`completed|cancelled|failed|blocked`），含 `usage.record` 全量 cache 读写。

#### 25. Charm Crush (`crush`) — 评级：**B**
- **macOS 路径**：`${CRUSH_GLOBAL_DATA:-${XDG_DATA_HOME:-~/.local/share}/crush}/projects.json` 注册表指向分散的 `<proj>/.crush/crush.db`（WAL）。OpenCode 亲缘结构、`crush` Go 原生，实时写入 `messages`/`parts`（缺审批），但 `sessions` 表每步覆盖写入合集 `prompt_tokens` 无独立 cache 拆分。

#### 26. Mistral Vibe (`vibe` v3.2+) — 评级：**B**
- **macOS 路径**：`${VIBE_HOME:-~/.vibe}/logs/session/.leases/<sid>.lease` + `unified/<sid>/{meta.json, tool-calls.jsonl}`。当前正处于从私有外部包 `mistralai-vibe-harness` 的 `journal/` 向 ADR 0022 `logs/*.jsonl` 迁移期，仅凭公开文件只宜作粗粒度活跃 + `tool-calls.jsonl` 监控。

---

### 4.3 B 级 & C 级 · 第三、四梯队（27–42）

| 工具 | 路径与核心机制 | 关键注意事项 |
|---|---|---|
| **Qoder CLI / CN** (`qodercli`, `qoderclicn`) | `~/.qoder/projects/<slug>/<sid>.jsonl` 与 `~/.qoder-cn/projects/<slug>/<sid>.jsonl` | 国际/中国版路径差一个连字符 `-cn`；Claude JSONL 兼容；Desktop 导入历史写同目录须防误判活跃；第一方模型 Token 默认全 `0`（仅 BYOK 或非公开 `QODERCN_EXPOSE_TOKEN_USAGE=1` 有值），CN `input_tokens` 含 `cache_read` |
| **CodeBuddy** (`codebuddy`) | `${CODEBUDDY_CONFIG_DIR:-~/.codebuddy}/projects/<cwd>/<sid>.jsonl` | Responses 风格实时 JSONL；必须过滤大量宿主注入 `user` 行（`providerData.skipRun/isMeta/isSubAgent`）；**94% usage 在 `function_call` 行**；npm 版进程名为 `node` |
| **Z.ai ZCode** (`zcode`) | `${ZCODE_SESSION_DB_PATH:-~/.zcode/cli/db/db.sqlite}`（WAL） | `OpenCode` 亲缘表（`session`/`message`/`part`）+ 额外 `model_usage`/`turn_usage`（注意扣减 inclusive cache/reasoning）+ **原生 `session_runtime_presence` 活体 PID 表** |
| **MiniMax Code** (`mcode`) | `${MINIMAX_DATA_DIR:-${MAVIS_DATA_DIR:-~/.minimax}}/v2/sqlite/runtime-state.sqlite`（WAL，兼容旧版 `v2/chats/local-runtime.sqlite` 与 `~/.mavis`） | **已接入 (`MiniMaxSQLiteReader`)**：与桌面端共享 V2 WAL 库；`local_runtime_session_locks.owner_id` (`<kind>:<pid>:<inst>.<op>`) 直接解析活体 PID 并按 `owner_kind` 区分 `cli`/`desktop`；`local_runtime_sessions`（支持 V2 列式 + 旧版 `record_json` 回退）+ `local_runtime_turn_ingress`（含 `compaction`）+ **`questionnaire_requests(status='pending')`** + `local_runtime_turn_diff_journal` 活跃工具 + `local_runtime_token_usage` 含 `cache_read_tokens`/`cache_write_tokens`/`reasoning_tokens` 全量计费 |
| **Xiaomi MiMo Code** (`mimo`) | `${MIMOCODE_HOME:-~/.local/share/mimocode}/mimocode.db`（WAL，或 `MIMOCODE_DB`） | OpenCode 二次开发，核心表与 `tokens` 完全兼容，新增 `part(type="elicitation")`（无 `action` 即等待输入）与 `type="retry"`，原生 `mimo` 二进制 |
| **Augment Auggie** (`auggie`) | 1.x 闭源基于 `pi` 重写 JSONL（疑似 `~/.augment/sessions/`）+ `$TMPDIR/augment-log.txt`；0.x 为 `~/.augment/sessions/*.json` | 刚迁至 1.x，闭源精确路径/字段需 macOS 实机跑一次确认 |
| **Atlassian Rovo Dev** (`acli rovodev`) | `~/.rovodev/sessions/<uuid>/{session_context.json, metadata.json}` + `logs/rovodev.log` | 整文件覆写 Pydantic JSON，含完整 `cache_read_tokens`/`cache_write_tokens`；存在流式静默窗与 0 字节文件防错；进程 `atlassian_cli_rovodev` |
| **Nous Hermes** (`hermes`) | `${HERMES_HOME:-~/.hermes}/state.db`（WAL）+ `runtime/active_sessions.json` | 步级 flush `messages` 表 + PID 租约 + 全量 `session_model_usage`；`last_activity_at` 有 60s 节流 |
| **Codebuff / Freebuff** | 共享 `~/.config/manicode/projects/<basename>/chats/<id>/{chat-messages,run-state}.json` + `log.jsonl` | 仅认证存储与原生进程名（`codebuff` vs `freebuff`）不同；~5s 覆写；同名项目目录碰撞；仅 `creditsUsed` 无原始 Token |
| **OpenClaude** (`openclaude`) | `${OPENCLAUDE_CONFIG_DIR:-~/.openclaude}/{sessions/<pid>.json, projects/*/*.jsonl, usage/events/*.jsonl}` | 默认开启 `BG_SESSIONS`，`<pid>.json` 实时写 `status: busy|waiting|idle` + `waitingFor`；全路由独立 Token 账本 |
| **DeepSeek Reasonix** (`reasonix`) | `${REASONIX_HOME:-~/.reasonix}/projects/<slug>/sessions/<stem>.{events,adjudication,execution,wire}.jsonl` + `.lease.json` + `stats/*.jsonl` | `.adjudication.jsonl` 100% 实时落盘 `status:"open"` 审批屏障；注意过滤 7 种后缀 JSONL；`stats/` 按日不带 `session_id` |
| **Prime Agent** (`prime-agent`) | `${PRIME_AGENT_CODING_AGENT_DIR:-~/.prime/agent}/{daemon-workers/*/*.recovery.jsonl, sessions/*.jsonl, usage-ledger/*.jsonl}` | 首轮写完前仅 `recovery.jsonl` 实时 `fsync`；须配对监听 + 过滤 `rlmDepth > 0` 子代理 |
| **Jcode** (`jcode`) | `${JCODE_HOME:-~/.jcode}/{active_pids,streaming_pids,internal_pids}/` + `sessions/<id>.{json,journal.jsonl}` | 原生为 `jcode menubar` 设计的 RAII 毫秒级状态标记目录；须过滤 `internal_pids` 与 `jcode menubar` 进程 |
| **Ante** (`ante`) | `${ANTE_HOME:-~/.ante}/sessions/<ses_ULID>/events.jsonl` + `run/jobs/*/status.json` | `protocol-shape` 开源，核心引擎闭源预览期；协议含 `TurnPause` 与 cache Token，实时 flush 待实机证实 |
| **Autohand Code** (`autohand`) | `${AUTOHAND_HOME:-~/.autohand}/{active-agents/*.json, sessions/<id>/{metadata.json,conversation.jsonl}}` | `active-agents` 含 `status` 与最多 5s 心跳延迟的 `activity.phase`（含 `waiting_input`）；全量 Token |
| **Command Code** (`command-code`) | `~/.commandcode/{session-messages/<uuid>.json, projects/<slug>/<sid>.jsonl}` | 内置 `session-messages` 默认 `≤1s` 原子写 `working`/`waiting_approval`/`waiting_question`/`idle`；`.jsonl` 为每轮结算（含 1h cache） |

---

## 5. `workinonit` 分阶段实施路线图

- **Wave 0（已完成规划并优先推进：基线修复 + 多客户端覆盖）**
  - **Claude Code / Agent Teams**：修复 `assistant.isApiErrorMessage` 漏判，放开 `subagents/agent-*.jsonl`（`(sessionId, agentId)` 隔离 + Warmup 过滤 + `maxDepth: 6`），支持 `~/.claude/teams/*/{config,inboxes/team-lead}.json`。
  - **Google Antigravity**：覆盖 `antigravity-cli` / `antigravity` (Desktop 2.0) / `antigravity-ide` 三根目录 + 只读 SQLite WAL (`conversations/*.db` `steps`) + 修复 `ERROR_MESSAGE`/`SYSTEM_MESSAGE`/`GENERIC`/`WAITING`/`CANCELED`/`CHECKPOINT` + 进程补 `language_server`。
- **Wave 1（已落地：11 个 S/A/B 级头部高频 Agent 一次性接入）**
  - **5 个 JSONL 解析器**：`GitHub Copilot CLI`、`Google Gemini CLI`、`Qwen Code`、`Moonshot Kimi Code`（兼容新旧路径）、`Cursor CLI`。
  - **1 个只读 SQLite WAL 引擎 + 6 个 SQLite/Service 工具**：
    - `OpenCode 2` + `OpenCode v1`（`opencode.db` 自动分流 + `service.json` 本地回环安全轮询）
    - `Kilo Code CLI`、`Xiaomi MiMo Code`、`Z.ai ZCode`（复用 `OpenCodeFamilySQLiteReader`）
    - `Cline CLI`（一库通吃 CLI v3 + VS Code v4）
- **Wave 2（已全部落地：11 个高 ROI 扩展工具）**
  - **MiniMax Code (`mcode`)**（V2 WAL `runtime-state.sqlite`：会话状态 + `local_runtime_session_locks` PID 验活与 CLI/Desktop 识别 + `questionnaire_requests` 等待态 + `local_runtime_turn_ingress` 压缩态 + `local_runtime_turn_diff_journal` 活跃工具 + `local_runtime_token_usage` 含缓存全量 Token）。
  - **Pi (`pi`) / Oh My Pi (`omp`)**（共享 `PiFamilyJSONLParser` + `~/.omp/run/session-owners/` PID 租约）。
  - **Block Goose (`goose`)**（只读 WAL `sessions.db`：`actionRequired` 审批/提问 + `usage_ledger`）。
  - **AWS Kiro CLI (`kiro`)**（V3 `messages.jsonl` `pending_interaction` + V2 Token）、**Factory Droid (`droid`)**（JSONL + `.settings.json` 累计 Token）、**Meta Muse Code (`muse`)**（`approval.requested` + `model_completed`）、**xAI Grok Build (`grok`)**（`active_sessions.json` + 5 态 `events.jsonl` + inclusive `updates.jsonl`）。
  - **ByteDance TRAE CLI 2.0 (`trae`)**（复用 `CodexRolloutParser` + `task_complete.error`）、**Alibaba Qoder CLI / 中国版 (`qoder`)**（复用 `ClaudeTranscriptParser` + CN inclusive cache 兼容）、**Tencent CodeBuddy (`codebuddy`)**（过滤宿主注入行 + `function_call` Token 按 `messageId` 去重）。
- **Wave 3（已落地全部无需第三方压缩依赖的纯被动工具：15 个）**
  - **SQLite 组**：`Nous Hermes`（`state.db` + `active_sessions.json`）、`Cognition Devin CLI`（`sessions.db` + `log.jsonl` `request_id` 去重双轨）、`OpenClaw`（只读 `openclaw.sqlite` `operator_approvals` + `openclaw-agent.sqlite` 元数据，不碰 zstd BLOB）、`Charm Crush`（`projects.json` 自动发现 `<proj>/.crush/crush.db` 复用 `OpenCodeFamilySQLiteReader`）。
  - **JSONL + 活体注册表组**：`OpenClaude`（Claude JSONL + `sessions/<pid>.json`）、`DeepSeek Reasonix`（`.adjudication.jsonl` 审批屏障 + `.events/.execution/.wire.jsonl`）、`Prime Agent`（过滤 `rlmDepth > 0` + `.recovery.jsonl`）、`Jcode`（`active_pids/` + `streaming_pids/` RAII PID 目录 + `.journal.jsonl`）、`Ante`（`TurnPause` + inclusive Token）、`Autohand Code`（`active-agents/*.json` + `metadata.json`）、`Command Code`（`session-messages/*.json` + `projects/*/*.jsonl`）、`Mistral Vibe`（`unified/*/tool-calls.jsonl` + `meta.json`）、`Augment Auggie`（1.x Pi JSONL + 0.x JSON 快照双兼容）。
  - **防御式快照 JSON 组**：`Continue CLI`（防非原子半写 + `generated`/`calling`）、`Atlassian Rovo Dev`（防 0 字节 + Pydantic history + 全量 Token）、`Codebuff / Freebuff`（共享 `~/.config/manicode/` `run-state.json`）。
- **明确不深度支持（3 项）**：`Aider`（C 级，无全局会话目录且流式不落盘）、`Sourcegraph Amp`（C 级，Cloud-First 无本地会话流）、`DeepSeek Harness`（`.jsonl.zstd` 需引入第三方 `libzstd` C 依赖）。
