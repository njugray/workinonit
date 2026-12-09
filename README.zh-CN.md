# workin’ on it（在干着呢）

[English](README.md) | **中文**

> Hey boss, I stepped away. My AI agents are still workin’ on it. A macOS screensaver with installable animations.

短暂离开工位，Mac 上的活儿还在跑。**在干着呢** 是一款面向 macOS 的可定制全屏动画屏保应用：离开时一键亮起动画，远处一眼就能看出电脑还在干活；回来按一下键，立刻无缝接上刚才的工作。

## 产品定位与目标

- **场景**：短暂离开工位，但 Mac 上仍有 AI Agent 或自动化任务在持续执行。相比直接息屏或进入系统锁屏，需要一块既美观又能从远处读出“正在干活”的全屏画面。
- **核心卖点**：把整套全屏动画交给用户自由安装、切换和创作；接入真实 AI 任务状态后，不同动画包共享同一套任务状态数据，却可以用各自完全不同的画面语言来表达。
- **支持 Computer Use 持续工作**：开启屏保后，显示器只显示动画，Mac 保持登录，后台任务继续运行。Codex Computer Use 仍能单独截取被覆盖窗口的实时画面——三屏覆盖时已用秒表实测，两次截图都读到了更新后的时间。
- **产品名**：
  - 英文名：**workin’ on it**
  - 中文名：**在干着呢**
  - 仓库名：`workinonit`

## 核心能力目标

1. **轻量进出与焦点还原**
   - 常驻 macOS 菜单栏，支持全局快捷键一键进入全屏覆盖，并支持默认同键或独立退出键快速返回。
   - 退出时自动将焦点归还给进入前的前台应用，不打断原有工作流。
2. **多屏覆盖与防休眠保亮**
   - 为每块显示器独立建立全屏覆盖窗口，并在外接显示器插拔或分辨率变化时自动适配。
   - 覆盖显示期间保持显示器开启；在手动退出、系统会话切换、休眠或应用失焦时立即关闭覆盖并释放保亮请求（不替代 macOS 系统锁屏）。
3. **可安装、可替换的本地动画包**
   - 动画包以独立文件夹封装（基于 Web 技术渲染），支持内置默认动画与外部动画包的安装、切换与同标识更新。
   - 严格隔离沙箱边界：仅加载包内本地资源，拦截外部网络请求与非法路径访问；动画内容只负责画面呈现，不控制宿主的窗口、快捷键或电源策略。
4. **真实 AI 任务状态驱动（视觉与状态解耦）**
   - 宿主负责对接具体 AI 工具的事件/状态接口、归并多会话并判断状态过期（以真实任务状态为准，而非仅检测进程存在），区分「工作中」「等待用户输入」「已结束」以及无来源/断开状态。
   - 宿主向动画包提供统一、只读的状态快照，让任意动画包都能用自己的视觉风格呈现同一份工作状态——例如用水面涟漪反映整体忙闲，或用像素角色逐个展示每个任务的实时进展。

## 阶段规划

- **阶段一 · 核心体验基线**：完善多屏覆盖、快捷键、保亮与本地动画包管理的 macOS 实机体验验收。
- **阶段二 · 首个 AI 工具状态接入**：打通首个真实 AI 工具（如 Codex / 终端会话等）的状态采集与会话状态机，验证可靠区分工作、等待输入与完成状态。
- **阶段三 · 统一状态协议与多动画包联动**：沉淀面向动画包的只读状态接口，用同一份真实状态同时驱动多套不同风格的动画包，形成可扩展的动画包制作规范与生态。

## 本地构建与运行（macOS）

需要 **macOS 14.0+** 和 **Swift 6.0+**。

```bash
xcrun swift test
/bin/zsh Scripts/build-app.sh "$PWD/.build/WorkinOnIt.app"
/usr/bin/open "$PWD/.build/WorkinOnIt.app"
```

启动后在菜单栏找到闪光图标，点击 **Start Screensaver** 或按 `⌃⌥⌘9` 进入全屏动画，再按一次（或在 **Settings…** 中设置的独立退出键）即可返回。

自定义动画包说明见 [docs/custom-animations.md](docs/custom-animations.md)，47 款 AI Agent 纯被动本地检测调研见 [docs/agent-passive-detection-research.md](docs/agent-passive-detection-research.md)，贡献与开发规范见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 目录结构

```text
.
├── Package.swift                          # Swift 6 包配置
├── Sources/
│   ├── WorkinOnItCore/                    # 核心状态模型、星历计算与纯被动日志/SQLite 解析器
│   └── WorkinOnItApp/                     # macOS 菜单栏应用、快捷键、Metal 渲染器与 FSEvents 监听
├── Resources/
│   └── BuiltInAnimations/                 # 内置视觉资源
├── Tests/
│   └── WorkinOnItCoreTests/               # 核心单元测试
├── Scripts/
│   └── build-app.sh                       # 构建、打包与本地签名脚本
└── docs/
    ├── agent-passive-detection-research.md # 47 款 Agent macOS 纯被动检测调研与 Wave 0-3 路线图
    └── custom-animations.md               # 自定义动画包制作指南
```

## 商标与免责声明

本项目中提及的 Claude、OpenAI、Codex、Antigravity、macOS 等名称及相关标识均为各自所有者的商标。**workin’ on it（在干着呢）** 为独立开源项目，与 Anthropic、OpenAI、Google、Apple 等公司无任何官方关联、赞助或背书关系。内置主题均仅采用原创几何视觉元素与指示性文本标识。
