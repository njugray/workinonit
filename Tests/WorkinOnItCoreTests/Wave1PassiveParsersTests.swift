import Foundation
import XCTest
@testable import WorkinOnItCore

final class Wave1PassiveParsersTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("workinonit-wave1-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testCopilotEventsParserFullLifecycleAndWorkspaceYAML() throws {
        let sessionDir = tempRoot.appendingPathComponent("session-state/11111111-2222-3333-4444-555555555555", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let yamlURL = sessionDir.appendingPathComponent("workspace.yaml")
        try "id: 11111111-2222-3333-4444-555555555555\ncwd: \"/Users/gray/workinonit\"\nbranch: feat/mvp\n"
            .write(to: yamlURL, atomically: true, encoding: .utf8)

        let eventsURL = sessionDir.appendingPathComponent("events.jsonl")
        let workspace = CopilotEventsParser.parseWorkspaceYAML(at: yamlURL)
        XCTAssertEqual(workspace, "/Users/gray/workinonit")
        let t0 = Date(timeIntervalSince1970: 1_765_200_000)

        let start = try XCTUnwrap(CopilotEventsParser.parse(
            line: #"{"type":"session.start","timestamp":"2026-12-08T10:00:00.000Z","data":{"sessionId":"copilot-1","context":{"cwd":"/Users/gray/workinonit"}}}"#,
            fileURL: eventsURL,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(start.key, CanonicalSessionKey(tool: .copilot, nativeSessionID: "copilot-1"))
        XCTAssertEqual(start.kind, .sessionStarted)
        XCTAssertEqual(start.projectPath, "/Users/gray/workinonit")

        let toolStart = try XCTUnwrap(CopilotEventsParser.parse(
            line: #"{"type":"tool.execution_start","timestamp":"2026-12-08T10:00:02.000Z","data":{"toolName":"bash","toolCallId":"call-1"}}"#,
            fileURL: eventsURL,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(toolStart.kind, .toolStarted(.shell))

        // Hook-resolved permission requests must be ignored to avoid false waiting stalls
        XCTAssertNil(CopilotEventsParser.parse(
            line: #"{"type":"permission.requested","timestamp":"2026-12-08T10:00:03.000Z","data":{"resolvedByHook":true,"permissionRequest":{"kind":"shell"}}}"#,
            fileURL: eventsURL,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))

        let permReq = try XCTUnwrap(CopilotEventsParser.parse(
            line: #"{"type":"permission.requested","timestamp":"2026-12-08T10:00:04.000Z","data":{"resolvedByHook":false,"permissionRequest":{"kind":"write"}}}"#,
            fileURL: eventsURL,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(permReq.kind, .waitingApproval(.edit))

        let userInputReq = try XCTUnwrap(CopilotEventsParser.parse(
            line: #"{"type":"user_input.requested","timestamp":"2026-12-08T10:00:05.000Z","data":{}}"#,
            fileURL: eventsURL,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(userInputReq.kind, .waitingInput)

        let turnEnd = try XCTUnwrap(CopilotEventsParser.parse(
            line: #"{"type":"assistant.turn_end","timestamp":"2026-12-08T10:00:08.000Z","data":{}}"#,
            fileURL: eventsURL,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(turnEnd.kind, .turnCompleted)

        let rateLimit = try XCTUnwrap(CopilotEventsParser.parse(
            line: #"{"type":"session.error","timestamp":"2026-12-08T10:00:09.000Z","data":{"errorType":"rate_limit"}}"#,
            fileURL: eventsURL,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(rateLimit.kind, .turnFailed(.rateLimited))

        let usageEvent = CopilotEventsParser.parse(
            line: #"{"type":"session.usage_record","timestamp":"2026-12-08T10:00:10.000Z","data":{"usage":{"inputTokens":100}}}"#,
            fileURL: eventsURL,
            workspacePath: workspace,
            fallbackTimestamp: t0
        )
        XCTAssertNil(usageEvent)
    }

    func testGeminiTranscriptParserAndProjectRoot() throws {
        let slugDir = tempRoot.appendingPathComponent("tmp/workinonit", isDirectory: true)
        let chatsDir = slugDir.appendingPathComponent("chats", isDirectory: true)
        try FileManager.default.createDirectory(at: chatsDir, withIntermediateDirectories: true)
        try "/Users/gray/workinonit\n".write(
            to: slugDir.appendingPathComponent(".project_root"),
            atomically: true,
            encoding: .utf8
        )

        let sessionURL = chatsDir.appendingPathComponent("session-2026-12-08T10-00-abcd1234.jsonl")
        let workspace = GeminiTranscriptParser.loadProjectRoot(for: sessionURL)
        XCTAssertEqual(workspace, "/Users/gray/workinonit")
        let t0 = Date(timeIntervalSince1970: 1_765_200_000)

        let meta = try XCTUnwrap(GeminiTranscriptParser.parse(
            line: #"{"sessionId":"gem-session-1","startTime":"2026-12-08T10:00:00.000Z"}"#,
            fileURL: sessionURL,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(meta.key, CanonicalSessionKey(tool: .gemini, nativeSessionID: "gem-session-1"))
        XCTAssertEqual(meta.kind, .sessionStarted)

        XCTAssertNil(GeminiTranscriptParser.parse(
            line: #"{"$set":{"lastUpdated":"2026-12-08T10:00:01.000Z"}}"#,
            fileURL: sessionURL,
            knownSessionID: meta.key.nativeSessionID,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))

        let userTurn = try XCTUnwrap(GeminiTranscriptParser.parse(
            line: #"{"id":"m1","type":"user","timestamp":"2026-12-08T10:00:02.000Z","content":"run tests"}"#,
            fileURL: sessionURL,
            knownSessionID: meta.key.nativeSessionID,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(userTurn.kind, .turnStarted)

        let toolScheduled = try XCTUnwrap(GeminiTranscriptParser.parse(
            line: #"{"id":"m2","type":"gemini","timestamp":"2026-12-08T10:00:03.000Z","toolCalls":[{"id":"tc1","name":"run_shell_command","status":"scheduled"}]}"#,
            fileURL: sessionURL,
            knownSessionID: meta.key.nativeSessionID,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(toolScheduled.kind, .toolStarted(.other))

        let mcpScheduled = try XCTUnwrap(GeminiTranscriptParser.parse(
            line: #"{"id":"m2b","type":"gemini","timestamp":"2026-12-08T10:00:03.500Z","toolCalls":[{"id":"tc1","name":"mcp__github__list_prs","status":"scheduled"}]}"#,
            fileURL: sessionURL,
            knownSessionID: meta.key.nativeSessionID,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(mcpScheduled.kind, .toolStarted(.mcp))

        let toolDone = try XCTUnwrap(GeminiTranscriptParser.parse(
            line: #"{"id":"m2b","type":"gemini","timestamp":"2026-12-08T10:00:05.000Z","toolCalls":[{"id":"tc1","name":"mcp__github__list_prs","status":"success"}]}"#,
            fileURL: sessionURL,
            knownSessionID: meta.key.nativeSessionID,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(toolDone.kind, .toolCompleted)

        let finalReply = try XCTUnwrap(GeminiTranscriptParser.parse(
            line: #"{"id":"m3","type":"gemini","timestamp":"2026-12-08T10:00:08.000Z","content":"Done"}"#,
            fileURL: sessionURL,
            knownSessionID: meta.key.nativeSessionID,
            workspacePath: workspace,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(finalReply.kind, .turnCompleted)
    }

    func testQwenTranscriptParserAndPIDRegistry() throws {
        let chatsURL = tempRoot.appendingPathComponent("projects/repo/chats/qwen-1.jsonl")
        let t0 = Date(timeIntervalSince1970: 1_765_200_000)

        let userEvent = try XCTUnwrap(QwenTranscriptParser.parse(
            line: #"{"type":"user","sessionId":"qwen-1","cwd":"/Users/gray/workinonit","timestamp":"2026-12-08T10:01:00.000Z"}"#,
            fileURL: chatsURL,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(userEvent.key, CanonicalSessionKey(tool: .qwen, nativeSessionID: "qwen-1"))
        XCTAssertEqual(userEvent.kind, .turnStarted)

        let toolEvent = try XCTUnwrap(QwenTranscriptParser.parse(
            line: #"{"type":"assistant","sessionId":"qwen-1","timestamp":"2026-12-08T10:01:02.000Z","message":{"parts":[{"functionCall":{"name":"write_file"}}]}}"#,
            fileURL: chatsURL,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(toolEvent.kind, .toolStarted(.edit))

        let toolResult = try XCTUnwrap(QwenTranscriptParser.parse(
            line: #"{"type":"tool_result","sessionId":"qwen-1","timestamp":"2026-12-08T10:01:04.000Z","toolCallResult":{"status":"success"}}"#,
            fileURL: chatsURL,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(toolResult.kind, .toolCompleted)

        let turnResult = try XCTUnwrap(QwenTranscriptParser.parse(
            line: #"{"type":"system","subtype":"turn_result","sessionId":"qwen-1","timestamp":"2026-12-08T10:01:06.000Z","status":"success"}"#,
            fileURL: chatsURL,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(turnResult.kind, .turnCompleted)

        XCTAssertNil(QwenTranscriptParser.parse(
            line: #"{"type":"system","subtype":"telemetry_heartbeat","sessionId":"qwen-1"}"#,
            fileURL: chatsURL,
            fallbackTimestamp: t0
        ))

        let pidData = Data(#"{"pid":4242,"sessionId":"qwen-1","cwd":"/Users/gray/workinonit","kind":"tui"}"#.utf8)
        let pidRec = try XCTUnwrap(QwenTranscriptParser.parseActiveSessionRegistry(data: pidData))
        XCTAssertEqual(pidRec.pid, 4242)
        XCTAssertEqual(pidRec.sessionID, "qwen-1")
        XCTAssertEqual(pidRec.surface, .cli)
    }

    func testKimiWireParserModernAndLegacy() throws {
        let modernMain = tempRoot.appendingPathComponent("sessions/cwdKey/kimi-s1/agents/main/wire.jsonl")
        let modernSub = tempRoot.appendingPathComponent("sessions/cwdKey/kimi-s1/agents/worker-a/wire.jsonl")
        let legacyURL = tempRoot.appendingPathComponent("sessions/hash99/kimi-legacy-1/wire.jsonl")
        let t0 = Date(timeIntervalSince1970: 1_765_200_000)

        let mPrompt = try XCTUnwrap(KimiWireParser.parse(
            line: #"{"type":"turn.prompt","timestamp":1765200010,"payload":{"origin":"tui"}}"#,
            fileURL: modernMain,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(mPrompt.key, CanonicalSessionKey(tool: .kimi, nativeSessionID: "kimi-s1"))
        XCTAssertEqual(mPrompt.kind, .turnStarted)

        let mTool = try XCTUnwrap(KimiWireParser.parse(
            line: #"{"type":"context.append_loop_event","timestamp":1765200012,"payload":{"event":"tool.call","name":"grep_search"}}"#,
            fileURL: modernSub,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(mTool.key, CanonicalSessionKey(tool: .kimi, nativeSessionID: "kimi-s1::worker-a"))
        XCTAssertEqual(mTool.kind, .toolStarted(.search))

        let mApprove = try XCTUnwrap(KimiWireParser.parse(
            line: #"{"type":"interaction.request","timestamp":1765200013,"payload":{"kind":"approval","toolName":"bash"}}"#,
            fileURL: modernMain,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(mApprove.kind, .waitingApproval(.shell))

        let mQuestion = try XCTUnwrap(KimiWireParser.parse(
            line: #"{"type":"interaction.request","timestamp":1765200014,"payload":{"kind":"question"}}"#,
            fileURL: modernMain,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(mQuestion.kind, .waitingInput)

        let mEnded = try XCTUnwrap(KimiWireParser.parse(
            line: #"{"type":"turn.ended","timestamp":1765200015,"payload":{"reason":"completed"}}"#,
            fileURL: modernMain,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(mEnded.kind, .turnCompleted)

        let lApprove = try XCTUnwrap(KimiWireParser.parse(
            line: #"{"timestamp":1765200020,"message":{"type":"ApprovalRequest","payload":{"tool_name":"edit_file"}}}"#,
            fileURL: legacyURL,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(lApprove.key, CanonicalSessionKey(tool: .kimi, nativeSessionID: "kimi-legacy-1"))
        XCTAssertEqual(lApprove.kind, .waitingApproval(.edit))
    }

    func testCursorTranscriptParserLifecycle() throws {
        let cursorMain = tempRoot.appendingPathComponent("projects/repo/agent-transcripts/cur-1/cur-1.jsonl")
        let cursorSub = tempRoot.appendingPathComponent("projects/repo/agent-transcripts/cur-1/subagents/sub-9.jsonl")
        let t0 = Date(timeIntervalSince1970: 1_765_200_000)

        let user = try XCTUnwrap(CursorTranscriptParser.parse(
            line: #"{"role":"user","message":{"content":[{"type":"text","text":"refactor"}]}}"#,
            fileURL: cursorMain,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(user.key, CanonicalSessionKey(tool: .cursor, nativeSessionID: "cur-1"))
        XCTAssertEqual(user.kind, .turnStarted)

        let tool = try XCTUnwrap(CursorTranscriptParser.parse(
            line: #"{"role":"assistant","message":{"content":[{"type":"tool_use","name":"StrReplace"}]}}"#,
            fileURL: cursorSub,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(tool.key, CanonicalSessionKey(tool: .cursor, nativeSessionID: "cur-1::sub-9"))
        XCTAssertEqual(tool.kind, .toolStarted(.edit))

        let done = try XCTUnwrap(CursorTranscriptParser.parse(
            line: #"{"type":"turn_ended","status":"success"}"#,
            fileURL: cursorMain,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(done.kind, .turnCompleted)

        let err = try XCTUnwrap(CursorTranscriptParser.parse(
            line: #"{"type":"turn_ended","status":"error"}"#,
            fileURL: cursorMain,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(err.kind, .turnFailed(.failed))
    }

    func testVesselMappingSupportsAllWave1ToolsAndExpandedSlots() {
        let now = Date(timeIntervalSince1970: 1_765_200_000)
        var tracker = SessionTracker(
            sources: CollectorSourcesStatus(hasConfiguredSource: true, items: [])
        )

        let waveTools: [AgentToolKind] = [.claude, .codex, .copilot, .gemini, .opencode, .qwen, .kimi, .cline]
        for (i, tool) in waveTools.enumerated() {
            let color = AgentVesselMath.linearColor(for: tool)
            XCTAssertGreaterThan(color.x + color.y + color.z, 0.01)
            tracker.ingest(RawAgentEvent(
                key: CanonicalSessionKey(tool: tool, nativeSessionID: "s-\(i)"),
                surface: .cli,
                kind: .toolStarted(.edit),
                timestamp: now.addingTimeInterval(Double(i)),
                hasLiveProcessHandle: true
            ))
        }

        for tool in AgentToolKind.allCases {
            let sample = AgentSessionSnapshot(
                id: "id-\(tool.rawValue)",
                tool: tool,
                surface: .cli,
                displayName: tool.defaultDisplayName,
                state: .working,
                activity: .toolUse,
                toolCategory: .edit,
                projectLabel: nil,
                subagentCount: 0,
                startedAt: now,
                stateChangedAt: now,
                updatedAt: now,
                expiresAt: nil,
                signalOrigin: .passive
            )
            XCTAssertFalse(AgentVesselMath.singleWordLabel(for: sample).isEmpty)
        }

        let states = SolarSystemEphemeris.planetStates(at: now, animTime: 12.0, isMultiDisplay: true)
        let poses = AgentVesselMath.activeVessels(
            snapshot: tracker.snapshot(now: now),
            planets: states,
            beltRadius: SolarSystemLayout.multiDisplay.beltRadius,
            wallSec: 12.0
        )
        XCTAssertEqual(poses.count, 8)
        XCTAssertEqual(AgentVesselSlot.slots.count, 8)
    }
}
