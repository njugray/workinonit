# Changelog

All notable changes to **workin’ on it（在干着呢）** are documented in this file.  
本文件记录 **workin’ on it（在干着呢）** 的主要版本更新内容，自动更新弹窗（Sparkle）与 GitHub Releases 均直接从此文件同步展示。

---

## [0.5.0-b24] - 2026-12-10

### 新增
- **应用内更新日志**：新增仓库 [CHANGELOG.md](CHANGELOG.md)，Sparkle 自动更新窗口直接内联渲染更新日志（原生自适应深/浅色模式，秒开无加载转圈）。

### 优化
- **跨多屏深空画质与星点精细度全面升级**：
  - 银河背景由 2K 贴图升级为**无限分辨率 3D 过程化星云与暗尘带着色器**，彻底消除多屏副屏大视角放大导致的贴图色块与模糊光斑；
  - 星空加密至 **14,000 颗天文级针尖星点**（严格锚定相机光学无穷远），以紧致艾里斑核 + 稀有亮星微衍射取代原先偏粗的模糊圆斑；
  - 为近镜头及偏轴副屏上的柯伊伯带/小行星带加入近场淡出与偏轴透视拉伸上限，同时将外行星轨道细分提升至 256 段，副屏边缘不再出现粗糙低模块或折线感。

---

## [0.5.0-b23] - 2026-12-10

### 优化
- **应用体积极致瘦身（`9.09 MB → 3.93 MB`，缩减 57%）**：
  - `AppIcon.icns` 采用无损 32-bit RGBA 最高 `256pt@2x (512px)` Retina 规格，去除冗余超大尺寸重复封装；
  - `HeliosTextures` 保留地球、太阳、木星、土星、银河完整 2K 画质，并对月球、水星、火星等小占比星体按屏显比例优化为渐进式 1024×512 JPEG；
  - 发布构建自动执行 `strip -x` 裁剪局部调试符号。

---

## [0.5.0-b22] - 2026-12-10

### 新增
- **全新应用图标（地球启航轨迹）**：新增符合 Apple HIG 连续超椭圆规范的 `AppIcon.icns`，涵盖 Finder、Dock、Spotlight 与更新弹窗。
- **动态矢量状态栏图标**：纯原生 CoreGraphics 绘制 `18×18pt` 单色模板图标，自动适配深/浅色菜单栏，并随 Agent 实时状态切换 **待机 / 运行中 / 待确认** 视觉形态。
- **完善文档与免责声明**：新增中英双语 `DISCLAIMER.md`，重写 `README.md` 与 `README.zh-CN.md`。

---

## [0.5.0-b21] - 2026-12-10

### 新增
- **存活待机轨迹**：检测到本地 AI Agent 进程存活但暂无活跃会话时，以柔和半透明轨迹与微弱信标展示其待机状态；菜单栏空闲态同步显示 `Agents: Idle (N running)`。

### 修复
- **修复 Token 远航轨迹长度错觉**：移除 `departureOffsetRad` 对扫描角 `totalSweep` 的叠加，确保远航弧长严格随行驶距离单调递增。
- **修复截屏导致屏保退出**：不再在 `applicationDidResignActive` 时退出屏保，并在屏保激活期间临时全局注册退出快捷键，兼顾截屏体验与随时可靠退出。
- **增强 `agy cli` 后台检测**：扩展命令行参数检查、新增 `jetski` 根目录与嵌套 `transcript.jsonl` 递归发现，兼容字符串状态列并排除 Windsurf 误匹配。

---

## [0.5.0-b20] - 2026-12-09

### 优化
- **进程门控按需监听**：仅在检测到对应 AI Agent 存活进程时开启 `FSEvents` 与只读 SQLite/快照轮询，进程退出 20 秒宽限期后彻底释放全部文件监听句柄，静置零句柄零空转。

---

## [0.5.0-b19] - 2026-12-09

### 新增
- **40+ 款本地 AI Agent 零配置被动检测**：覆盖 Wave 0–3 全部可被动检测的 Agent（含 Claude Code、Codex、Antigravity、Cursor、Gemini CLI、Copilot CLI、OpenCode、Qwen Code、Kimi Code、MiniMax Code、Cline、Oh My Pi、Goose、Kiro 等）及 Token 远航统计。

---

## [0.5.0-beta] - 2026-12-08

### 新增
- **纯原生 Swift 6 + Metal 3D 太阳系屏保（Helios）**：彻底移除 WebKit 依赖，支持多屏拓扑协同联播（混合 4K + 2K 实测）。
- **Token 远航（`1 token = 1 m`）与「活动」排行榜**：自动隐藏底部 HUD 控制栏（鼠标静止 3 秒隐去），悬停任意历史 Agent 即可高亮展示其远航轨迹。
- **Touch ID / 系统密码兜底解锁**：屏保 HUD 内置本地生物识别解锁入口，防止忘记退出快捷键。
- **低亮度透明锁屏文字与开关**：支持自定义显示文案或彻底隐藏。
- **Sparkle 自动更新通道**：全流程 Apple Developer ID 签名与公证，支持应用内一键检测升级。
