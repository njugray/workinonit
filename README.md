# workin’ on it

**English** | [中文](README.zh-CN.md)

> **Step away from your desk. Let your AI agents keep flying.**  
> A pure-native Swift & Metal multi-display ambient screensaver for macOS that keeps Computer Use alive and visualizes live AI agent activity across a real-time 3D Solar System.

---

## Why workin’ on it?

When you step away from your Mac while AI coding agents or Computer Use workflows are mid-flight, locking the screen breaks GUI automation—while leaving raw terminals open looks messy and gives zero high-level signal.

**workin’ on it** (Chinese name: **在干着呢**) turns your displays into a calm, glanceable 3D Solar System powered by your real local AI agents, keeping your desktop awake underneath and ready to resume in one keystroke.

### Key Highlights

1. **Pure Native Swift & Metal — Tiny Footprint, Minimal Overhead**
   - Built 100% natively with **Swift 6, AppKit, and Metal**—no Electron, no WebKit, and no bundled browser runtime.
   - **~4 MB** notarized macOS arm64 distribution (including 2K hero planetary textures, Retina app icon, precompiled `.metallib` shaders, and Sparkle auto-updates).
   - **Process-Gated Resource Efficiency**: A lightweight background watchdog activates `FSEvents` and read-only SQLite/log pollers *only* while matching agent processes are actually running, and releases all file watchers automatically after exit—leaving zero open watcher handles and near-zero idle CPU/memory footprint.

2. **Ambient Screensaver Instead of Hard Lock — Built for Computer Use**
   - Standard macOS Lock Screen suspends live window compositing and interrupts GUI/Computer Use agents.
   - **workin’ on it** drapes borderless fullscreen Metal canvases over your displays while keeping macOS logged in and awake (`IOPMAssertion` display-awake + App Nap exemption), allowing Computer Use tools to keep capturing individual underlying windows and driving workflows uninterrupted (verified on a 3-display setup with live ticking window captures underneath).
   - Screenshot-safe (taking a screenshot won't dismiss the screensaver), instant focus restoration on exit, plus an optional **Touch ID / system password** fallback unlock in the HUD if you forget your exit shortcut.

3. **Glanceable Agent Telemetry for Your Desk & Team**
   - Makes invisible background AI work immediately legible from across the room—teammates can see at a glance that your machine is actively working, which agents are busy, waiting for input, or standing by, and how much progress they've logged.
   - **Zero-Touch Passive Detection for 40+ Local AI Agents**: Automatically detects Claude Code, Codex, Antigravity, Cursor, Gemini CLI, Copilot CLI, OpenCode, Qwen Code, Kimi Code, MiniMax Code, Cline, Oh My Pi, Goose, Kiro, and [many more](docs/agent-passive-detection-research.md)—strictly read-only, with no plugins, shell hooks, or config changes.
   - **Token Voyage (`1 token = 1 meter`)**: Each agent pilots its own spacecraft outward from Earth along a live ephemeris Solar System trajectory; hover any agent in the auto-hiding **Activity** leaderboard to inspect its flight path, even when idle.

4. **Synchronized Multi-Display Choreography**
   - Spans **all connected monitors** as one cohesive cosmic stage—tested on mixed dual-4K + 2K setups.
   - Designate any monitor as your **Hero Display** for the Solar System centerpiece while side screens extend deep-space starfields and outer trajectories in lockstep, automatically adapting whenever external displays are connected, disconnected, or rearranged.

---

## Everyday Experience

- **Menu Bar Native**: Lives quietly in the macOS menu bar with a live status summary (`working`, `waiting`, `completed`, `idle (N running)`).
- **One-Key Toggle**: Press `⌃⌥⌘9` (customizable in **Settings…**) to enter or exit, with automatic focus restoration to your previous app.
- **Auto-Hiding Controls**: Camera presets, the Activity voyage leaderboard, and the Touch ID unlock trigger stay completely invisible until you move the cursor, then fade out after 3 seconds of stillness.
- **Subtle Custom Typography**: Optionally display a low-luminance translucent lock-screen message—or hide it completely for an unobstructed Solar System view.
- **Built-In Auto-Updates**: Signed, notarized releases with Sparkle in-app updates (**Check for Updates…**).

---

## Getting Started (macOS)

### Requirements

- **macOS 14.0 (Sonoma)+** (Apple Silicon / Metal-capable Mac)
- **Swift 6.0+** (only needed when building from source)

### Download Prebuilt App

Download the latest notarized build from [GitHub Releases](https://github.com/njugray/workinonit/releases), unzip `WorkinOnIt.app`, and move it to `/Applications`.

### Build & Run from Source

```bash
xcrun swift test
/bin/zsh Scripts/build-app.sh "$PWD/.build/WorkinOnIt.app"
/usr/bin/open "$PWD/.build/WorkinOnIt.app"
```

Once launched, click the **workin’ on it** orbital icon in the menu bar to start the screensaver, open **Developer Preview…**, or customize shortcuts, hero display, and headline visibility in **Settings…**.

---

## Project Structure

```text
.
├── Package.swift                             # Swift 6 package manifest (AppKit + Metal + Sparkle)
├── Sources/
│   ├── WorkinOnItCore/                       # Session tracker, Token Voyage ledger, Solar System ephemeris,
│   │                                         # process matcher & 40+ read-only passive agent parsers
│   └── WorkinOnItApp/                        # Menu bar app, custom vector status icon, global hotkeys & Touch ID
│       ├── Metal/                            # Pure Metal 3D Solar System renderer, shaders & HUD overlay
│       ├── PassiveAgentMonitor.swift         # Process-gated FSEvents + SQLite/snapshot observer
│       └── ProcessLivenessWatchdog.swift     # Low-overhead macOS process & open-file watchdog
├── Resources/
│   ├── AppIcon/                              # Master 1024×1024 macOS app icon (compiled to AppIcon.icns)
│   └── HeliosTextures/                       # Bundled 2K planetary surface textures
├── Tests/
│   └── WorkinOnItCoreTests/                  # Core unit test suite
├── Scripts/
│   └── build-app.sh                          # Compiles Swift + Metal shaders, bundles Sparkle & signs .app
├── docs/
│   ├── agent-passive-detection-research.md   # 47-agent macOS passive detection research & architecture
│   └── release-setup.md                      # Signing, notarization & Sparkle release pipeline guide
├── CHANGELOG.md                              # Release changelog (synced to Sparkle update notes & GitHub Releases)
├── DISCLAIMER.md                             # Security, Computer Use, privacy & trademark notices
└── CONTRIBUTING.md                           # Contribution guidelines
```

---

## Disclaimer & Trademarks

> **Important Security Notice**: **workin’ on it** is a visual screensaver overlay—**not** a replacement for macOS Lock Screen (`⌃⌘Q`). Because your macOS session intentionally stays unlocked underneath so background agents and Computer Use can keep running, do not rely on this app to protect unattended devices in untrusted or high-security environments.

All third-party product names and trademarks mentioned in this project belong to their respective owners; **workin’ on it** is an independent open-source project with no affiliation or endorsement.

Please read the full [**DISCLAIMER.md**](DISCLAIMER.md) before use.
