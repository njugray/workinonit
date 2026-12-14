import Foundation
import XCTest
@testable import WorkinOnItCore

final class AgentProcessMatcherTests: XCTestCase {
    func testNativeBinariesAndDesktopAppsMatchAccurately() {
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 101,
                executableName: "claude",
                executablePath: "/Users/gray/.local/bin/claude",
                arguments: ["claude"]
            )),
            [.claude]
        )
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 102,
                executableName: "mcode",
                executablePath: "/Users/gray/.minimax-code/bin/mcode",
                arguments: ["mcode"]
            )),
            [.minimax]
        )
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 103,
                executableName: "language_server",
                executablePath: "/Applications/Antigravity.app/Contents/Resources/language_server",
                arguments: []
            )),
            [.antigravity]
        )
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 104,
                executableName: "muse-bin-0.9.1",
                executablePath: "/Users/gray/.local/share/muse/muse-bin-0.9.1",
                arguments: []
            )),
            [.muse]
        )
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 105,
                executableName: "acli",
                executablePath: "/opt/homebrew/bin/acli",
                arguments: ["acli", "rovodev", "run"]
            )),
            [.rovodev]
        )
    }

    func testSharedRuntimesMatchViaArgumentsAndAvoidFalsePositives() {
        // Node running MiniMax Code (@minimax-ai/code)
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 201,
                executableName: "node",
                executablePath: "/opt/homebrew/bin/node",
                arguments: ["node", "/Users/gray/.nvm/versions/node/v22/lib/node_modules/@minimax-ai/code/dist/cli.js"]
            )),
            [.minimax]
        )
        // Node running Gemini CLI
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 202,
                executableName: "node",
                executablePath: "/opt/homebrew/bin/node",
                arguments: ["node", "/opt/homebrew/lib/node_modules/@google/gemini-cli/dist/index.js"]
            )),
            [.gemini]
        )
        // Node running Qwen Code
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 203,
                executableName: "node",
                executablePath: "/opt/homebrew/bin/node",
                arguments: ["node", "/usr/local/bin/qwen"]
            )),
            [.qwen]
        )
        // Python running Kimi Code legacy
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 204,
                executableName: "python3.12",
                executablePath: "/usr/bin/python3.12",
                arguments: ["python3.12", "-m", "kimi_cli"]
            )),
            [.kimi]
        )
        // Plain web dev server or WorkinOnIt itself must NEVER match
        XCTAssertTrue(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 205,
                executableName: "node",
                executablePath: "/opt/homebrew/bin/node",
                arguments: ["node", "/Users/gray/web/node_modules/.bin/vite", "dev"]
            )).isEmpty
        )
        XCTAssertTrue(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 206,
                executableName: "WorkinOnIt",
                executablePath: "/Applications/WorkinOnIt.app/Contents/MacOS/WorkinOnIt",
                arguments: ["WorkinOnIt"]
            )).isEmpty
        )
        // jcode menubar helper must be ignored
        XCTAssertTrue(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 207,
                executableName: "jcode",
                executablePath: "/usr/local/bin/jcode",
                arguments: ["jcode", "menubar"]
            )).isEmpty
        )
    }

    func testProcessActivationGateLifecycleAndGraceCooldown() {
        var gate = ProcessActivationGate(graceInterval: 20)
        let t0 = Date(timeIntervalSince1970: 1_765_300_000)

        // 1. Idle start: nothing active
        let r0 = gate.update(liveTools: [], now: t0)
        XCTAssertTrue(r0.activeMonitoredTools.isEmpty)
        XCTAssertTrue(r0.newlyActivatedTools.isEmpty)
        XCTAssertTrue(r0.newlyExpiredTools.isEmpty)

        // 2. MiniMax Code starts at t+2
        let r1 = gate.update(liveTools: [.minimax], now: t0.addingTimeInterval(2))
        XCTAssertEqual(r1.activeMonitoredTools, [.minimax])
        XCTAssertEqual(r1.newlyActivatedTools, [.minimax])
        XCTAssertTrue(r1.newlyExpiredTools.isEmpty)

        // 3. Sustained live at t+6: no longer newly activated
        let r2 = gate.update(liveTools: [.minimax, .codex], now: t0.addingTimeInterval(6))
        XCTAssertEqual(r2.activeMonitoredTools, [.minimax, .codex])
        XCTAssertEqual(r2.newlyActivatedTools, [.codex])
        XCTAssertTrue(r2.newlyExpiredTools.isEmpty)

        // 4. MiniMax exits at t+10 -> still monitored within 20s grace (last seen t+6 -> expires after t+26)
        let r3 = gate.update(liveTools: [.codex], now: t0.addingTimeInterval(10))
        XCTAssertEqual(r3.activeMonitoredTools, [.minimax, .codex])
        XCTAssertTrue(r3.newlyExpiredTools.isEmpty)

        // 5. At t+27 (> 20s since MiniMax last seen at t+6), MiniMax expires while Codex remains active
        let r4 = gate.update(liveTools: [.codex], now: t0.addingTimeInterval(27))
        XCTAssertEqual(r4.activeMonitoredTools, [.codex])
        XCTAssertEqual(r4.newlyExpiredTools, [.minimax])

        // 6. Codex exits -> after grace expires, activeMonitoredTools becomes completely empty (0 watchers)
        _ = gate.update(liveTools: [], now: t0.addingTimeInterval(40))
        let r5 = gate.update(liveTools: [], now: t0.addingTimeInterval(48))
        XCTAssertTrue(r5.activeMonitoredTools.isEmpty)
        XCTAssertEqual(r5.newlyExpiredTools, [.codex])
    }

    func testAntigravityAndAgyCLIMatching() {
        // Direct agy / agy-cli / jetski binaries
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 301,
                executableName: "agy",
                executablePath: "/usr/local/bin/agy",
                arguments: ["agy"]
            )),
            [.antigravity]
        )
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 302,
                executableName: "agy-cli",
                executablePath: "/opt/homebrew/bin/agy-cli",
                arguments: ["agy-cli", "chat"]
            )),
            [.antigravity]
        )
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 303,
                executableName: "jetski",
                executablePath: "/Users/gray/.local/bin/jetski",
                arguments: ["jetski"]
            )),
            [.antigravity]
        )
        // language_server_macos_arm launched by agy cli with --app_data_dir antigravity-cli
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 304,
                executableName: "language_server_macos_arm",
                executablePath: "/Users/gray/.cache/cli/bin/language_server_macos_arm",
                arguments: [
                    "language_server_macos_arm",
                    "--enable_lsp",
                    "--app_data_dir", "antigravity-cli",
                    "--csrf_token", "abc"
                ]
            )),
            [.antigravity]
        )
        // Node wrapper launching agy-cli
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 305,
                executableName: "node",
                executablePath: "/opt/homebrew/bin/node",
                arguments: ["node", "/Users/gray/.npm-global/lib/node_modules/agy-cli/dist/index.js"]
            )),
            [.antigravity]
        )
        // Windsurf / Codeium language_server must match only .windsurf, NEVER .antigravity
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 306,
                executableName: "language_server_macos_arm",
                executablePath: "/Applications/Windsurf.app/Contents/Resources/app/extensions/windsurf/bin/language_server_macos_arm",
                arguments: ["language_server_macos_arm", "--app_data_dir", "windsurf"]
            )),
            [.windsurf]
        )
    }

    func testOpenCodeMatchingRejectsUnrelatedShellAndNodeArgs() {
        XCTAssertTrue(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 401,
                executableName: "zsh",
                executablePath: "/bin/zsh",
                arguments: ["zsh", "-c", "ls /Users/gray/notes/opencode-summary.txt"]
            )).isEmpty
        )
        XCTAssertTrue(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 402,
                executableName: "node",
                executablePath: "/opt/homebrew/bin/node",
                arguments: ["node", "server.js", "--tag=opencode"]
            )).isEmpty
        )
        XCTAssertTrue(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 403,
                executableName: "python3",
                executablePath: "/usr/bin/python3",
                arguments: ["python3", "-c", "print('opencode')"]
            )).isEmpty
        )

        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 404,
                executableName: "opencode",
                executablePath: "/Users/gray/.opencode/bin/opencode",
                arguments: ["/Users/gray/.opencode/bin/opencode"]
            )),
            [.opencode]
        )
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 405,
                executableName: "node",
                executablePath: "/opt/homebrew/bin/node",
                arguments: ["node", "/Users/gray/.opencode/bin/cli.js"]
            )),
            [.opencode]
        )
        XCTAssertEqual(
            AgentProcessMatcher.matchTools(for: ProcessCommandLine(
                pid: 406,
                executableName: "node",
                executablePath: "/opt/homebrew/bin/node",
                arguments: ["node", "/opt/homebrew/lib/node_modules/opencode-ai/dist/index.js"]
            )),
            [.opencode]
        )
    }
}
