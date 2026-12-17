import Foundation

/// Read-only snapshot of a running OS process inspected via `libproc` + `KERN_PROCARGS2`.
public struct ProcessCommandLine: Sendable, Equatable {
    public let pid: Int32
    public let executableName: String
    public let executablePath: String
    public let arguments: [String]

    public init(
        pid: Int32,
        executableName: String,
        executablePath: String,
        arguments: [String]
    ) {
        self.pid = pid
        self.executableName = executableName
        self.executablePath = executablePath
        self.arguments = arguments
    }
}

/// Pure, privacy-safe matcher mapping OS process names and launch arguments to `AgentToolKind`.
/// Never retains prompt text or user content; inspects only executable/script identifiers.
public enum AgentProcessMatcher {
    private static let sharedRuntimeNames: Set<String> = [
        "node",
        "nodejs",
        "bun",
        "deno",
        "python",
        "python3",
        "electron",
        "code helper",
        "code helper (plugin)",
        "code helper (renderer)",
        "bash",
        "sh",
        "zsh",
        "ruby",
        "java",
        "uv",
        "npx",
        "pnpm",
        "tsx",
    ]

    public static func matchTools(for process: ProcessCommandLine) -> Set<AgentToolKind> {
        let name = process.executableName.lowercased()
        let path = process.executablePath.lowercased()

        // Never self-match WorkinOnIt or helper menubar viewers.
        if name.contains("workinonit") || path.contains("workinonit") {
            return []
        }

        // Inspect at most the first 12 arguments (executable + script/subcommand flags), avoiding deep user prompts.
        let inspectedArgs = Array(process.arguments.prefix(12)).map { $0.lowercased() }
        let argsJoined = inspectedArgs.joined(separator: " ")

        if name == "jcode", inspectedArgs.contains("menubar") {
            return []
        }

        var matched: Set<AgentToolKind> = []

        // 1. Direct native executable / macOS .app bundle matching
        if name == "claude" || path.contains("/claude-code/") || path.hasSuffix("/claude") {
            matched.insert(.claude)
        }
        if name == "codex" || path.contains("/codex.app/") || path.hasSuffix("/codex") {
            matched.insert(.codex)
        }
        if name == "agy" || name.hasPrefix("agy-") || name.hasPrefix("agy_")
            || name.contains("antigravity") || name.contains("jetski")
            || path.contains("antigravity") || path.contains("/agy") || path.contains("jetski") {
            matched.insert(.antigravity)
        } else if name.contains("language_server") {
            let combined = "\(path) \(argsJoined)"
            let isWindsurfLS = combined.contains("windsurf") || combined.contains("codeium")
            if !isWindsurfLS,
               combined.contains("gemini") || combined.contains("antigravity")
                || combined.contains("agy") || combined.contains("jetski")
                || combined.contains("google") || combined.contains("cascade") {
                matched.insert(.antigravity)
            }
        }
        if name == "cursor-agent" || name == "agent" || path.contains("/cursor.app/") || path.contains("/cursor-agent/") {
            matched.insert(.cursor)
        }
        if name == "copilot" || path.hasSuffix("/copilot") {
            matched.insert(.copilot)
        }
        if name == "gemini" || path.hasSuffix("/gemini") {
            matched.insert(.gemini)
        }
        if name.contains("windsurf") || path.contains("/windsurf.app/") {
            matched.insert(.windsurf)
        }
        if name == "opencode" || name == "opencode2" || path.hasSuffix("/opencode") || path.hasSuffix("/opencode2") {
            matched.insert(.opencode)
        }
        if name == "qwen" || path.hasSuffix("/qwen") {
            matched.insert(.qwen)
        }
        if name == "kimi" || name == "kimi-code" || path.hasSuffix("/kimi") || path.hasSuffix("/kimi-code") {
            matched.insert(.kimi)
        }
        if name == "kilo" || name == "kilocode" || path.hasSuffix("/kilo") || path.hasSuffix("/kilocode") {
            matched.insert(.kilocode)
        }
        if name == "mimo" || name == "mimocode" || path.hasSuffix("/mimo") || path.hasSuffix("/mimocode") {
            matched.insert(.mimocode)
        }
        if name == "zcode" || path.hasSuffix("/zcode") {
            matched.insert(.zcode)
        }
        if name == "cline" || path.hasSuffix("/cline") {
            matched.insert(.cline)
        }
        if name == "mcode" || name.contains("minimax") || path.contains("minimax") || path.hasSuffix("/mcode") {
            matched.insert(.minimax)
        }
        if name == "pi" || path.hasSuffix("/pi") {
            matched.insert(.pi)
        }
        if name == "omp" || name == "oh-my-pi" || path.hasSuffix("/omp") {
            matched.insert(.omp)
        }
        if name == "goose" || name == "goosed" || path.contains("/goose.app/") || path.hasSuffix("/goose") || path.hasSuffix("/goosed") {
            matched.insert(.goose)
        }
        if name == "kiro" || name == "kiro-cli" || name == "kiro-cli-chat" || path.contains("/kiro-cli") {
            matched.insert(.kiro)
        }
        if name == "droid" || name == "factory-droid" || path.hasSuffix("/droid") {
            matched.insert(.droid)
        }
        if name == "muse" || name.hasPrefix("muse-bin-") || path.contains("/muse-bin-") {
            matched.insert(.muse)
        }
        if name == "grok" || name == "grok-build" || path.hasSuffix("/grok") {
            matched.insert(.grok)
        }
        if name == "traecli" || name == "traex" || path.hasSuffix("/traecli") || path.hasSuffix("/traex") {
            matched.insert(.trae)
        }
        if name == "qodercli" || name == "qoderclicn" || name == "qoder" || path.contains("/qoder") {
            matched.insert(.qoder)
        }
        if name == "codebuddy" || path.hasSuffix("/codebuddy") {
            matched.insert(.codebuddy)
        }
        if name == "cn" || path.hasSuffix("/cn") || path.contains("/continue/") {
            matched.insert(.continuecli)
        }
        if name == "devin" || path.hasSuffix("/devin") {
            matched.insert(.devin)
        }
        if name == "crush" || path.hasSuffix("/crush") {
            matched.insert(.crush)
        }
        if name == "vibe" || name == "mistral-vibe" || path.hasSuffix("/vibe") {
            matched.insert(.vibe)
        }
        if name == "auggie" || path.hasSuffix("/auggie") {
            matched.insert(.auggie)
        }
        if name == "atlassian_cli_rovodev" || name == "rovodev"
            || (name == "acli" && inspectedArgs.contains("rovodev")) {
            matched.insert(.rovodev)
        }
        if name == "hermes" || path.hasSuffix("/hermes") {
            matched.insert(.hermes)
        }
        if name == "codebuff" || name == "freebuff" || path.hasSuffix("/codebuff") || path.hasSuffix("/freebuff") {
            matched.insert(.codebuff)
        }
        if name == "openclaude" || path.hasSuffix("/openclaude") {
            matched.insert(.openclaude)
        }
        if name == "reasonix" || path.hasSuffix("/reasonix") {
            matched.insert(.reasonix)
        }
        if name == "prime-agent" || name == "prime_agent" || path.hasSuffix("/prime-agent") {
            matched.insert(.primeagent)
        }
        if name == "jcode" || path.hasSuffix("/jcode") {
            matched.insert(.jcode)
        }
        if name == "ante" || path.hasSuffix("/ante") {
            matched.insert(.ante)
        }
        if name == "autohand" || path.hasSuffix("/autohand") {
            matched.insert(.autohand)
        }
        if name == "command-code" || name == "commandcode" || path.hasSuffix("/command-code") {
            matched.insert(.commandcode)
        }
        if name == "openclaw" || path.hasSuffix("/openclaw") {
            matched.insert(.openclaw)
        }

        // 2. Shared runtimes (node, bun, python3, electron, VS Code extension hosts, wrapper shells)
        let isSharedRuntime = sharedRuntimeNames.contains(name)
            || name.hasPrefix("python3.")
            || name.hasPrefix("code helper")
            || path.contains("/visual studio code.app/")

        if isSharedRuntime, !argsJoined.isEmpty {
            matchSharedRuntimeArguments(inspectedArgs: inspectedArgs, argsJoined: argsJoined, into: &matched)
        }

        return matched
    }

    private static func matchSharedRuntimeArguments(
        inspectedArgs: [String],
        argsJoined: String,
        into matched: inout Set<AgentToolKind>
    ) {
        func hasToken(_ patterns: [String]) -> Bool {
            for arg in inspectedArgs {
                for pattern in patterns {
                    if arg.contains(pattern) { return true }
                }
            }
            return false
        }

        func hasCommandStem(_ stems: [String]) -> Bool {
            for arg in inspectedArgs {
                let last = URL(fileURLWithPath: arg).lastPathComponent
                if stems.contains(last) { return true }
            }
            return false
        }

        if hasToken(["@anthropic-ai/claude-code", "claude-code", "claude-teams"]) || hasCommandStem(["claude"]) {
            matched.insert(.claude)
        }
        if hasToken(["@openai/codex"]) || hasCommandStem(["codex"]) {
            matched.insert(.codex)
        }
        let isWindsurfArgs = argsJoined.contains("windsurf") || argsJoined.contains("codeium")
        if hasToken(["antigravity", "agy-cli", "agy_cli", "/agy", "jetski"])
            || (!isWindsurfArgs && hasToken(["language_server"]))
            || hasCommandStem(["agy", "agy-cli", "antigravity", "antigravity-cli", "jetski"]) {
            matched.insert(.antigravity)
        }
        if hasToken(["cursor-agent"]) {
            matched.insert(.cursor)
        }
        if hasToken(["@github/copilot", "copilot-cli", "cli-main.js"]) || hasCommandStem(["copilot"]) {
            matched.insert(.copilot)
        }
        if hasToken(["@google/gemini-cli", "gemini-cli"]) || hasCommandStem(["gemini"]) {
            matched.insert(.gemini)
        }
        if hasToken(["opencode-ai", "/.opencode/", "/opencode/", "opencode/bin/", "opencode/dist/"])
            || hasCommandStem(["opencode", "opencode2"]) {
            matched.insert(.opencode)
        }
        if hasToken(["@qwen-code/", "qwen-code"]) || hasCommandStem(["qwen"]) {
            matched.insert(.qwen)
        }
        if hasToken(["kimi-code", "kimi_cli"]) || hasCommandStem(["kimi"]) {
            matched.insert(.kimi)
        }
        if hasToken(["@kilocode", "kilocode"]) || hasCommandStem(["kilo", "kilocode"]) {
            matched.insert(.kilocode)
        }
        if hasToken(["mimo-code", "/mimocode/", "@mimocode/", "mimocode-"]) || hasCommandStem(["mimo", "mimocode"]) {
            matched.insert(.mimocode)
        }
        if hasToken(["/zcode/", "/.zcode/", "@zcode/", "zcode-cli"]) || hasCommandStem(["zcode"]) {
            matched.insert(.zcode)
        }
        if hasToken(["saoudrizwan.claude-dev", "/cline", "cline-cli"]) || hasCommandStem(["cline"]) {
            matched.insert(.cline)
        }
        if hasToken(["@minimax-ai/code", "minimax-code", ".minimax-code"]) || hasCommandStem(["mcode"]) {
            matched.insert(.minimax)
        }
        if hasToken(["pi-coding-agent", "@mariozechner/pi-coding-agent"]) || hasCommandStem(["pi"]) {
            matched.insert(.pi)
        }
        if hasToken(["oh-my-pi"]) || hasCommandStem(["omp"]) {
            matched.insert(.omp)
        }
        if hasToken(["goose-cli"]) || hasCommandStem(["goose", "goosed"]) {
            matched.insert(.goose)
        }
        if hasToken(["kiro-cli"]) || hasCommandStem(["kiro", "kiro-cli", "kiro-cli-chat"]) {
            matched.insert(.kiro)
        }
        if hasToken(["factory-droid", "@factory/droid"]) || hasCommandStem(["droid"]) {
            matched.insert(.droid)
        }
        if hasToken(["muse-bin-", "muse-code"]) || hasCommandStem(["muse"]) {
            matched.insert(.muse)
        }
        if hasToken(["grok-build"]) || hasCommandStem(["grok"]) {
            matched.insert(.grok)
        }
        if hasToken(["traecli", "trae-cli"]) || hasCommandStem(["traecli", "traex"]) {
            matched.insert(.trae)
        }
        if hasToken(["qodercli", "qoder-cli"]) || hasCommandStem(["qodercli", "qoderclicn", "qoder"]) {
            matched.insert(.qoder)
        }
        if hasToken(["codebuddy", "@tencent-ai/codebuddy"]) || hasCommandStem(["codebuddy"]) {
            matched.insert(.codebuddy)
        }
        if hasToken(["@continuedev/cli", "continue-cli"]) || hasCommandStem(["cn"]) {
            matched.insert(.continuecli)
        }
        if hasToken(["devin-cli"]) || hasCommandStem(["devin"]) {
            matched.insert(.devin)
        }
        if hasToken(["charmbracelet/crush"]) || hasCommandStem(["crush"]) {
            matched.insert(.crush)
        }
        if hasToken(["mistral-vibe", "vibe-cli"]) || hasCommandStem(["vibe"]) {
            matched.insert(.vibe)
        }
        if hasToken(["@augmentcode/auggie", "augment-cli"]) || hasCommandStem(["auggie"]) {
            matched.insert(.auggie)
        }
        if hasToken(["rovodev"]) || (hasCommandStem(["acli"]) && argsJoined.contains("rovodev")) {
            matched.insert(.rovodev)
        }
        if hasToken(["hermes-agent", "hermes_cli"]) || hasCommandStem(["hermes"]) {
            matched.insert(.hermes)
        }
        if hasToken(["codebuff", "freebuff", "manicode"]) || hasCommandStem(["codebuff", "freebuff"]) {
            matched.insert(.codebuff)
        }
        if hasToken(["/openclaude/", "openclaude-cli", "@openclaude/"]) || hasCommandStem(["openclaude"]) {
            matched.insert(.openclaude)
        }
        if hasToken(["reasonix"]) || hasCommandStem(["reasonix"]) {
            matched.insert(.reasonix)
        }
        if hasToken(["prime-agent", "prime_agent"]) || hasCommandStem(["prime-agent"]) {
            matched.insert(.primeagent)
        }
        if hasCommandStem(["jcode"]), !argsJoined.contains("menubar") {
            matched.insert(.jcode)
        }
        if hasToken(["ante-cli"]) || hasCommandStem(["ante"]) {
            matched.insert(.ante)
        }
        if hasToken(["autohand"]) || hasCommandStem(["autohand"]) {
            matched.insert(.autohand)
        }
        if hasToken(["command-code", "commandcode"]) || hasCommandStem(["command-code", "commandcode"]) {
            matched.insert(.commandcode)
        }
        if hasToken(["/openclaw/", "openclaw-cli", "@openclaw/"]) || hasCommandStem(["openclaw"]) {
            matched.insert(.openclaw)
        }
    }
}

/// Process-gated watcher coordinator with a configurable exit grace cooldown.
/// Keeps file/SQLite monitoring active only while a matching agent process is running
/// or within `graceInterval` after process exit so final `completed` / token flushes are never dropped.
public struct ProcessActivationGate: Sendable {
    public struct UpdateResult: Sendable, Equatable {
        public let liveTools: Set<AgentToolKind>
        public let activeMonitoredTools: Set<AgentToolKind>
        public let newlyActivatedTools: Set<AgentToolKind>
        public let newlyExpiredTools: Set<AgentToolKind>

        public init(
            liveTools: Set<AgentToolKind>,
            activeMonitoredTools: Set<AgentToolKind>,
            newlyActivatedTools: Set<AgentToolKind>,
            newlyExpiredTools: Set<AgentToolKind>
        ) {
            self.liveTools = liveTools
            self.activeMonitoredTools = activeMonitoredTools
            self.newlyActivatedTools = newlyActivatedTools
            self.newlyExpiredTools = newlyExpiredTools
        }
    }

    public let graceInterval: TimeInterval
    private var lastSeenAt: [AgentToolKind: Date] = [:]
    private var monitoredTools: Set<AgentToolKind> = []

    public init(graceInterval: TimeInterval = 20.0) {
        self.graceInterval = max(0, graceInterval)
    }

    public var currentMonitoredTools: Set<AgentToolKind> {
        monitoredTools
    }

    public mutating func update(liveTools: Set<AgentToolKind>, now: Date) -> UpdateResult {
        for tool in liveTools {
            lastSeenAt[tool] = now
        }

        var nextMonitored: Set<AgentToolKind> = []
        var expiredKeys: [AgentToolKind] = []

        for (tool, seenAt) in lastSeenAt {
            if liveTools.contains(tool) || now.timeIntervalSince(seenAt) <= graceInterval {
                nextMonitored.insert(tool)
            } else {
                expiredKeys.append(tool)
            }
        }
        for key in expiredKeys {
            lastSeenAt.removeValue(forKey: key)
        }

        let newlyActivated = nextMonitored.subtracting(monitoredTools)
        let newlyExpired = monitoredTools.subtracting(nextMonitored)
        monitoredTools = nextMonitored

        return UpdateResult(
            liveTools: liveTools,
            activeMonitoredTools: nextMonitored,
            newlyActivatedTools: newlyActivated,
            newlyExpiredTools: newlyExpired
        )
    }

    public mutating func reset() {
        lastSeenAt.removeAll()
        monitoredTools.removeAll()
    }
}
