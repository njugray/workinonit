# workin’ on it

**English** | [中文](README.zh-CN.md)

> Hey boss, I stepped away. My AI agents are still workin’ on it. A macOS screensaver with installable animations.

Step away from your desk while your Mac keeps running. **workin’ on it** (Chinese name: **在干着呢**) is a customizable fullscreen screensaver app for macOS: trigger a fullscreen animation with a single shortcut so anyone across the room can tell your machine is still hard at work, then press a key when you’re back to pick up right where you left off.

## Product Positioning & Goals

- **Use Case**: You step away briefly while AI agents or background tasks keep running on your Mac. Instead of letting the screen go dark or dropping straight into the system lock screen, your displays stay awake with an ambient, glanceable fullscreen animation.
- **Core Value**: Users can install, switch, and build their own fullscreen animation packages. Once connected to real AI task states, different animation packages share the same underlying state data while expressing it in completely different visual styles.
- **Compatible with Computer Use & GUI Agents**: While the screensaver is active, your displays show only the animation while macOS stays logged in and background tasks keep running. Codex Computer Use can still capture live frames of individual covered windows underneath—verified across a three-display setup with a running stopwatch, where consecutive captures read updated timestamps.
- **Naming**:
  - English Name: **workin’ on it**
  - Chinese Name: **在干着呢**
  - Repository: `workinonit`

## Core Capability Goals

1. **Effortless Entry, Exit & Focus Restoration**
   - Lives lightly in the macOS menu bar with a global shortcut to enter fullscreen coverage and either the same shortcut or a custom exit key to dismiss.
   - Restores focus to the previously active application on exit so your workflow is never interrupted.
2. **Multi-Display Coverage & Display Awake Assertion**
   - Creates a borderless fullscreen overlay window on every connected display and automatically adapts when external monitors are connected or removed.
   - Requests display sleep prevention while active, and immediately dismisses overlays and releases the power assertion on exit, session switch, system sleep, or app deactivation (without replacing macOS system lock).
3. **Installable, Replaceable Local Animation Packages**
   - Encapsulates each animation as a self-contained local folder rendered via Web technologies, supporting a built-in default animation alongside installing, switching, and updating external packages by ID.
   - Enforces strict sandboxing: loads only local package resources, blocks remote network requests and invalid paths, and keeps host controls (windows, hotkeys, power management) completely isolated from animation content.
4. **Real AI Task State Integration (Decoupled State & Visuals)**
   - The host app handles integrating with AI tools’ real event/state interfaces, merging multiple sessions, and detecting stale states—distinguishing *working*, *waiting for input*, *completed*, and *disconnected/no source* rather than relying on mere process existence.
   - The host exposes a unified, read-only state snapshot to animation packages so any animation can visualize the same live activity in its own way—from calm water ripples reflecting overall load to pixel-art characters showing each task’s progress.

## Roadmap

- **Phase 1 · Core Experience Baseline**: Complete macOS multi-display, hotkey, display-awake, and local animation package verification.
- **Phase 2 · First Real AI Tool Integration**: Connect the first real AI tool (e.g., Codex or terminal agent sessions) with reliable session state tracking across working, waiting, and finished states.
- **Phase 3 · Unified State Protocol & Multi-Package Showcase**: Finalize the read-only state snapshot interface and drive multiple distinct animation packages from the same live state, establishing an open format for custom animations.

## Getting Started (macOS)

Requires **macOS 14.0+** and **Swift 6.0+**.

```bash
xcrun swift test
/bin/zsh Scripts/build-app.sh "$PWD/.build/WorkinOnIt.app"
/usr/bin/open "$PWD/.build/WorkinOnIt.app"
```

Once launched, look for the sparkles icon in the menu bar. Choose **Start Screensaver** or press `⌃⌥⌘9` to enter fullscreen animation, and press it again (or your custom exit key from **Settings…**) to return.

See [docs/custom-animations.md](docs/custom-animations.md) for creating custom animation packages, [docs/agent-passive-detection-research.md](docs/agent-passive-detection-research.md) for passive local AI agent detection notes, and [CONTRIBUTING.md](CONTRIBUTING.md) for development guidelines.

## Project Structure

```text
.
├── Package.swift                          # Swift 6 package manifest
├── Sources/
│   ├── WorkinOnItCore/                    # Core models, ephemeris & passive agent parsers
│   └── WorkinOnItApp/                     # macOS menu bar app, hotkeys, Metal renderer & FSEvents monitor
├── Resources/
│   └── BuiltInAnimations/                 # Built-in assets
├── Tests/
│   └── WorkinOnItCoreTests/               # Core unit tests
├── Scripts/
│   └── build-app.sh                       # Builds, bundles, and ad-hoc signs WorkinOnIt.app
└── docs/
    ├── agent-passive-detection-research.md # 47-agent macOS passive detection research & Wave 0-3 roadmap
    └── custom-animations.md               # Custom animation package guide
```

## Trademarks & Disclaimer

All product names, tool names, and trademarks mentioned in this project (including Claude, OpenAI, Codex, Antigravity, and macOS) belong to their respective owners. **workin’ on it** is an independent open-source project and is not affiliated with, endorsed by, or sponsored by Anthropic, OpenAI, Google, or Apple. Built-in themes use only original geometric visual elements and indicative text abbreviations.
