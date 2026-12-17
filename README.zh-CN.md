# workin’ on it（在干着呢）

[English](README.md) | **中文**

> **人先走开，AI 继续干活。**  
> 一款纯原生 Swift + Metal 打造的 macOS 多屏动态屏保：在不中断后台 Computer Use 自动化的前提下，用实时 3D 太阳系把本地 AI Agent 的运行状态与 Token 航程直观呈现在工位屏幕上。

---

## 为什么做「在干着呢」？

短暂离开工位时，电脑上的 AI Agent 或 Computer Use 任务还在跑：直接系统锁屏会打断 GUI 自动化，任由一堆终端和代码窗口敞开着又杂乱无章，旁人也看不出电脑到底在忙什么。

**workin’ on it（在干着呢）** 用一片深邃克制的 3D 太阳系覆盖桌面——底层会话保持活跃，后台任务照常推进，路过的同事一眼就能读出你的 Agent 正在运转；回来按一下键，立刻无缝回到刚才的工作焦点。

### 核心特性

1. **纯原生 Swift + Metal —— 极小体积，极低开销**
   - 100% 原生 **Swift 6 + AppKit + Metal** 构建，零 Electron、零 WebKit、零浏览器内核负担。
   - 完整公证版 macOS（Apple Silicon）压缩包仅约 **4 MB**（已包含 2K 核心行星贴图、Retina 应用图标、预编译 `.metallib` 着色器与 Sparkle 自动更新框架）。
   - **进程门控式按需监听**：后台仅以轻量进程探测按需拉起 `FSEvents` 与只读 SQLite/日志轮询；当没有 Agent 运行时自动彻底释放全部文件监听句柄，静置状态下 CPU 与内存占用近乎为零。

2. **以屏保代替硬锁屏 —— 让 Computer Use 持续无阻运行**
   - macOS 原生系统锁屏会暂停桌面窗口合成，导致依赖屏幕画面与交互的 Computer Use / GUI Agent 中途卡死。
   - **workin’ on it** 在顶层铺设无边框全屏 Metal 画布，同时保持当前 macOS 登录态与屏幕常亮（`IOPMAssertion` 防休眠 + 豁免 App Nap），让后台 Agent 与 Computer Use 在屏保背后照常读取目标窗口并持续操作（已在三屏环境下通过实时秒表窗口截帧验证）。
   - 截屏不误退出，退出时自动还原进入前的活跃窗口焦点；若忘记退出快捷键，还可在 HUD 中通过 **Touch ID / 系统密码** 兜底解锁。

3. **工位状态一目了然 —— 让同事一眼看清你的 Agent 进度**
   - 将原本藏在终端与后台里的 AI 工作流转化为远处可读的桌面视觉信号：哪些 Agent 正在执行、哪些在等待人工确认、哪些处于后台待机，以及各自跑出了多远，一目了然。
   - **零配置被动检测 40+ 款本地 AI Agent**：原生支持 Claude Code、Codex、Antigravity、Cursor、Gemini CLI、Copilot CLI、OpenCode、Qwen Code、Kimi Code、MiniMax Code、Cline、Oh My Pi、Goose、Kiro 等（完整清单见 [调研文档](docs/agent-passive-detection-research.md)）——严格只读，不注入任何插件、Hook 或改写配置文件。
   - **Token 远航（`1 token = 1 m`）**：每个 Agent 驾驶独立飞船从地球启航驶向深空；鼠标移动唤出自动隐藏的控制栏，在「活动」排行榜中悬停任意 Agent 即可查看其专属飞行轨迹，即使当前空闲也可随时回看。

4. **跨多块外接显示器同步联播**
   - 原生支持**多屏拓扑协同渲染**（已在双 4K + 2K 混合多屏环境实测）。
   - 支持自由指定任意屏幕作为太阳系主视觉中心（Hero Display），其余副屏同步延展深空星野与外环航迹；外接显示器热插拔或排列变化时自动适配重排。

---

## 日常使用体验

- **轻量常驻菜单栏**：菜单栏实时汇总当前 Agent 状态（`working`、`waiting`、`completed`、`idle (N running)`）。
- **一键进出**：默认按 `⌃⌥⌘9` 一键启动或退出（可在 **Settings…** 中自定义独立的启动/退出快捷键），退出自动归还焦点。
- **无打扰自适应 HUD**：视角切换、活动排行与 Touch ID 解锁按钮默认完全透明隐藏，鼠标移动时浮现，静止 3 秒后自动隐去。
- **克制的锁屏文字**：支持低亮度高透明度的自定义标题显示，也可在设置中一键彻底关闭，只留纯净星空。
- **内置自动更新**：已签名并通过 Apple 公证，内置 Sparkle 更新机制（菜单栏点击 **Check for Updates…** 即可升级）。

---

## 快速开始（macOS）

### 运行环境

- **macOS 14.0 (Sonoma)+**（Apple Silicon / 支持 Metal 的 Mac）
- **Swift 6.0+**（仅本地源码构建时需要）

### 下载预编译安装包

前往 [GitHub Releases](https://github.com/njugray/workinonit/releases) 下载最新公证版压缩包，解压后将 `WorkinOnIt.app` 拖入 `/Applications` 即可运行。

### 本地源码构建与运行

```bash
xcrun swift test
/bin/zsh Scripts/build-app.sh "$PWD/.build/WorkinOnIt.app"
/usr/bin/open "$PWD/.build/WorkinOnIt.app"
```

启动后在菜单栏找到 **workin’ on it** 启航轨迹图标，即可一键开启屏保、打开 **Developer Preview…** 预览，或在 **Settings…** 中配置快捷键、主视觉显示器与锁屏文字。

---

## 目录结构

```text
.
├── Package.swift                             # Swift 6 包配置（AppKit + Metal + Sparkle）
├── Sources/
│   ├── WorkinOnItCore/                       # 会话状态机、Token 远航账本、太阳系星历、
│   │                                         # 进程匹配器与 40+ 款纯被动只读解析器
│   └── WorkinOnItApp/                        # 菜单栏主程序、矢量模板状态栏图标、快捷键与 Touch ID 解锁
│       ├── Metal/                            # 纯 Metal 3D 太阳系渲染引擎、着色器与 HUD 叠层
│       ├── PassiveAgentMonitor.swift         # 进程门控 FSEvents + SQLite/快照监听器
│       └── ProcessLivenessWatchdog.swift     # 低开销 macOS 进程与文件句柄看门狗
├── Resources/
│   ├── AppIcon/                              # 1024×1024 原生应用图标母版（构建时生成 AppIcon.icns）
│   └── HeliosTextures/                       # 内置 2K 行星表面贴图资源
├── Tests/
│   └── WorkinOnItCoreTests/                  # 核心单元测试套件
├── Scripts/
│   └── build-app.sh                          # 编译 Swift 与 Metal 着色器、打包 Sparkle 并签名
├── docs/
│   ├── agent-passive-detection-research.md   # 47 款 Agent macOS 纯被动检测调研与架构文档
│   └── release-setup.md                      # 签名、公证与 Sparkle 发布流水线说明
├── CHANGELOG.md                              # 版本更新日志（自动同步至 Sparkle 弹窗与 GitHub Releases）
├── DISCLAIMER.md                             # 安全边界、Computer Use 风险、隐私与商标免责声明
└── CONTRIBUTING.md                           # 贡献与开发规范
```

---

## 免责声明与商标说明

> **重要安全提示**：**workin’ on it（在干着呢）** 是桌面视觉覆盖屏保，**不能替代** macOS 系统锁屏（`⌃⌘Q`）。为保证后台 Agent 与 Computer Use 持续运行，底层系统会话会保持已登录状态；在公共场所或对终端安全有严格要求的环境下离开工位时，请务必使用系统原生锁屏。

本项目中提及的所有第三方产品名、工具名及商标均归各自权利人所有；**workin’ on it（在干着呢）** 为独立开源项目，与任何第三方公司均无官方关联或背书关系。

使用前请完整阅读 [**DISCLAIMER.md**](DISCLAIMER.md)。
