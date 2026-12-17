import Foundation
import XCTest
@testable import WorkinOnItCore

final class PassiveLogParsersTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("workinonit-passive-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testIncrementalFileTailerHandlesAppendsPartialLinesAndTruncation() throws {
        let logFile = tempRoot.appendingPathComponent("session.jsonl")
        try "{\"step\":1}\n{\"step\":2".write(to: logFile, atomically: true, encoding: .utf8)

        var tailer = IncrementalFileTailer(initialTailBytes: 1024)
        XCTAssertEqual(tailer.readNewLines(from: logFile), ["{\"step\":1}"])

        // Finish partial line + append a new complete line
        let handle = try FileHandle(forWritingTo: logFile)
        try handle.seekToEnd()
        handle.write(Data("}\n{\"step\":3}\n".utf8))
        try handle.close()

        XCTAssertEqual(tailer.readNewLines(from: logFile), ["{\"step\":2}", "{\"step\":3}"])
        XCTAssertEqual(tailer.readNewLines(from: logFile), [])

        // Truncate and write fresh content
        try "{\"step\":10}\n".write(to: logFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(tailer.readNewLines(from: logFile), ["{\"step\":10}"])
    }

    func testClaudeTranscriptEndToEndLifecycle() throws {
        let file = tempRoot.appendingPathComponent("claude-abc.jsonl")
        let t0 = Date(timeIntervalSince1970: 1_765_100_000)

        let lines = [
            #"{"type":"user","sessionId":"claude-abc","cwd":"/Users/gray/workinonit","timestamp":"2026-12-07T09:40:00.000Z","message":{"role":"user","content":"fix bug"}}"#,
            #"{"type":"assistant","sessionId":"claude-abc","cwd":"/Users/gray/workinonit","timestamp":"2026-12-07T09:40:05.000Z","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file":"secret.swift"}}]}}"#,
            #"{"type":"user","sessionId":"claude-abc","cwd":"/Users/gray/workinonit","timestamp":"2026-12-07T09:40:08.000Z","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}"#,
            #"{"type":"system","sessionId":"claude-abc","subtype":"compact_boundary","timestamp":"2026-12-07T09:40:10.000Z"}"#,
            #"{"type":"assistant","sessionId":"claude-abc","timestamp":"2026-12-07T09:40:12.000Z","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":{}}]}}"#,
            #"{"type":"assistant","sessionId":"claude-abc","timestamp":"2026-12-07T09:40:20.000Z","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"All done"}]}}"#,
        ]

        var tracker = SessionTracker(
            sources: CollectorSourcesStatus(hasConfiguredSource: true, items: [])
        )

        let e0 = try XCTUnwrap(ClaudeTranscriptParser.parse(line: lines[0], fileURL: file, fallbackTimestamp: t0))
        tracker.ingest(e0)
        XCTAssertEqual(tracker.snapshot(now: t0).sessions.first?.state, .working)
        XCTAssertEqual(tracker.snapshot(now: t0).sessions.first?.activity, .thinking)

        let e1 = try XCTUnwrap(ClaudeTranscriptParser.parse(line: lines[1], fileURL: file, fallbackTimestamp: t0))
        tracker.ingest(e1)
        XCTAssertEqual(tracker.snapshot(now: t0).sessions.first?.activity, .toolUse)
        XCTAssertEqual(tracker.snapshot(now: t0).sessions.first?.toolCategory, .edit)

        let e2 = try XCTUnwrap(ClaudeTranscriptParser.parse(line: lines[2], fileURL: file, fallbackTimestamp: t0))
        tracker.ingest(e2)
        XCTAssertEqual(tracker.snapshot(now: t0).sessions.first?.activity, .thinking)

        // Compaction stays working
        let e3 = try XCTUnwrap(ClaudeTranscriptParser.parse(line: lines[3], fileURL: file, fallbackTimestamp: t0))
        tracker.ingest(e3)
        XCTAssertEqual(tracker.snapshot(now: t0).sessions.first?.state, .working)
        XCTAssertEqual(tracker.snapshot(now: t0).sessions.first?.activity, .compacting)

        // Interactive question -> waiting
        let e4 = try XCTUnwrap(ClaudeTranscriptParser.parse(line: lines[4], fileURL: file, fallbackTimestamp: t0))
        tracker.ingest(e4)
        XCTAssertEqual(tracker.snapshot(now: t0).sessions.first?.state, .waiting)

        // End turn -> completed
        let e5 = try XCTUnwrap(ClaudeTranscriptParser.parse(line: lines[5], fileURL: file, fallbackTimestamp: t0))
        tracker.ingest(e5)
        XCTAssertEqual(tracker.snapshot(now: t0).sessions.first?.state, .completed)
    }

    func testCodexRolloutParserHandlesDesktopAndTools() throws {
        let file = tempRoot.appendingPathComponent("rollout-2026-12-07T09-30-00-11111111-2222-3333-4444-555555555555.jsonl")
        let t0 = Date(timeIntervalSince1970: 1_765_100_000)

        let meta = #"{"timestamp":"2026-12-07T09:30:00.000Z","type":"session_meta","payload":{"id":"11111111-2222-3333-4444-555555555555","cwd":"/Users/gray/workinonit","originator":"Codex Desktop"}}"#
        let started = #"{"timestamp":"2026-12-07T09:30:02.000Z","type":"event_msg","payload":{"type":"task_started"}}"#
        let tool = #"{"timestamp":"2026-12-07T09:30:05.000Z","type":"response_item","payload":{"type":"function_call","name":"exec_command"}}"#
        let done = #"{"timestamp":"2026-12-07T09:31:00.000Z","type":"event_msg","payload":{"type":"task_complete"}}"#

        let eMeta = try XCTUnwrap(CodexRolloutParser.parse(line: meta, fileURL: file, fallbackTimestamp: t0))
        XCTAssertEqual(eMeta.surface, .desktop)
        XCTAssertEqual(eMeta.kind, .sessionStarted)

        let eStarted = try XCTUnwrap(CodexRolloutParser.parse(line: started, fileURL: file, fallbackTimestamp: t0))
        XCTAssertEqual(eStarted.key.nativeSessionID, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(eStarted.kind, .turnStarted)

        let eTool = try XCTUnwrap(CodexRolloutParser.parse(line: tool, fileURL: file, fallbackTimestamp: t0))
        XCTAssertEqual(eTool.kind, .toolStarted(.shell))

        let eDone = try XCTUnwrap(CodexRolloutParser.parse(line: done, fileURL: file, fallbackTimestamp: t0))
        XCTAssertEqual(eDone.kind, .turnCompleted)
    }

    func testAntigravityParserAndBackupExclusion() throws {
        let normal = tempRoot
            .appendingPathComponent("brain/conv-42/.system_generated/logs/transcript.jsonl")
        let backup = tempRoot
            .appendingPathComponent("antigravity-backup/brain/conv-42/.system_generated/logs/transcript.jsonl")
        let t0 = Date(timeIntervalSince1970: 1_765_100_000)

        let runningLine = #"{"step_index":1,"type":"RUN_COMMAND","status":"RUNNING","created_at":"2026-12-07T09:42:00.000Z"}"#
        let doneLine = #"{"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-07T09:43:00.000Z"}"#

        // Backup directories must be ignored
        XCTAssertNil(AntigravityTranscriptParser.parse(line: runningLine, fileURL: backup, fallbackTimestamp: t0))

        let running = try XCTUnwrap(AntigravityTranscriptParser.parse(line: runningLine, fileURL: normal, fallbackTimestamp: t0))
        XCTAssertEqual(running.key, CanonicalSessionKey(tool: .antigravity, nativeSessionID: "conv-42"))
        XCTAssertEqual(running.kind, .toolStarted(.shell))

        let done = try XCTUnwrap(AntigravityTranscriptParser.parse(line: doneLine, fileURL: normal, fallbackTimestamp: t0))
        XCTAssertEqual(done.kind, .turnCompleted)
    }

    func testClaudeAssistantIsApiErrorAndAgentTeamsSidechainsAndInboxes() throws {
        let t0 = Date(timeIntervalSince1970: 1_765_200_000)
        let mainURL = tempRoot.appendingPathComponent("projects/repo/lead-1.jsonl")
        let sideURL = tempRoot.appendingPathComponent("projects/repo/lead-1/subagents/agent-a1.jsonl")

        // Fix: isApiErrorMessage appears on type == "assistant"
        let apiErrLine = #"{"type":"assistant","sessionId":"lead-1","isApiErrorMessage":true,"timestamp":"2026-12-08T10:10:00.000Z","message":{"model":"<synthetic>"}}"#
        let errEvent = try XCTUnwrap(ClaudeTranscriptParser.parse(line: apiErrLine, fileURL: mainURL, fallbackTimestamp: t0))
        XCTAssertEqual(errEvent.key, CanonicalSessionKey(tool: .claude, nativeSessionID: "lead-1"))
        XCTAssertEqual(errEvent.kind, .turnFailed(.failed))

        // Sidechain Warmup probe must be filtered
        let warmupLine = #"{"type":"user","isSidechain":true,"sessionId":"lead-1","agentId":"a1","message":{"role":"user","content":"Warmup"}}"#
        XCTAssertNil(ClaudeTranscriptParser.parse(line: warmupLine, fileURL: sideURL, fallbackTimestamp: t0))

        // Sidechain teammate gets isolated composite key without clobbering Lead
        let sideToolLine = #"{"type":"assistant","isSidechain":true,"sessionId":"lead-1","agentId":"a1","timestamp":"2026-12-08T10:10:05.000Z","message":{"role":"assistant","content":[{"type":"tool_use","name":"SendMessage"}]}}"#
        let sideEvent = try XCTUnwrap(ClaudeTranscriptParser.parse(line: sideToolLine, fileURL: sideURL, fallbackTimestamp: t0))
        XCTAssertEqual(sideEvent.key, CanonicalSessionKey(tool: .claude, nativeSessionID: "lead-1::a1"))
        XCTAssertEqual(sideEvent.kind, .toolStarted(.subagent))

        // Team config & inbox events
        let cfgData = Data(#"{"teamName":"alpha","leadSessionId":"lead-1","members":[{"name":"researcher","agentId":"a1"}]}"#.utf8)
        let cfg = try XCTUnwrap(ClaudeAgentTeamsParser.parseTeamConfig(data: cfgData, fallbackTeamName: "fallback"))
        XCTAssertEqual(cfg.leadSessionID, "lead-1")
        XCTAssertEqual(cfg.memberCount, 1)

        let inboxJSON = #"""
        [
          {"from":"researcher","timestamp":"2026-12-08T10:10:06.000Z","text":"{\"type\":\"idle_notification\",\"agent_id\":\"a1\"}"},
          {"from":"researcher","timestamp":"2026-12-08T10:10:07.000Z","text":"{\"type\":\"permission_request\",\"agent_id\":\"a1\",\"tool_name\":\"Bash\"}"},
          {"from":"researcher","timestamp":"2026-12-08T10:10:08.000Z","text":"{\"type\":\"plan_approval_request\",\"agent_id\":\"a1\"}"},
          {"from":"researcher","timestamp":"2026-12-08T10:10:09.000Z","text":"{\"type\":\"shutdown_approved\",\"agent_id\":\"a1\"}"}
        ]
        """#
        let res1 = ClaudeAgentTeamsParser.parseInboxEvents(
            data: Data(inboxJSON.utf8),
            teamName: "alpha",
            leadSessionID: cfg.leadSessionID,
            fallbackTimestamp: t0,
            skipCount: 0
        )
        XCTAssertEqual(res1.totalCount, 4)
        XCTAssertEqual(res1.events.count, 3)
        XCTAssertEqual(res1.events[0].key, CanonicalSessionKey(tool: .claude, nativeSessionID: "lead-1::a1"))
        XCTAssertEqual(res1.events[0].kind, .waitingApproval(.shell))
        XCTAssertEqual(res1.events[1].kind, .waitingInput)
        XCTAssertEqual(res1.events[2].kind, .sessionEnded)

        // Incremental skipCount avoids re-emitting old messages
        let res2 = ClaudeAgentTeamsParser.parseInboxEvents(
            data: Data(inboxJSON.utf8),
            teamName: "alpha",
            leadSessionID: cfg.leadSessionID,
            fallbackTimestamp: t0,
            skipCount: res1.totalCount
        )
        XCTAssertTrue(res2.events.isEmpty)
        XCTAssertEqual(res2.totalCount, 4)
    }

    func testAntigravityWave0FixesAndMultiSurfaceDetection() throws {
        let t0 = Date(timeIntervalSince1970: 1_765_200_000)
        let cliURL = tempRoot.appendingPathComponent("antigravity-cli/brain/conv-1/.system_generated/logs/transcript.jsonl")
        let desktopURL = tempRoot.appendingPathComponent("antigravity/brain/conv-1/.system_generated/logs/transcript.jsonl")
        let ideURL = tempRoot.appendingPathComponent("antigravity-ide/brain/conv-1/.system_generated/logs/transcript.jsonl")

        XCTAssertEqual(AntigravityTranscriptParser.detectSurface(for: cliURL), .cli)
        XCTAssertEqual(AntigravityTranscriptParser.detectSurface(for: desktopURL), .desktop)
        XCTAssertEqual(AntigravityTranscriptParser.detectSurface(for: ideURL), .ide)

        // ERROR_MESSAGE even with status=DONE must emit .turnFailed(.failed)
        let errLine = #"{"type":"ERROR_MESSAGE","status":"DONE","created_at":"2026-12-08T10:15:00.000Z"}"#
        let err = try XCTUnwrap(AntigravityTranscriptParser.parse(line: errLine, fileURL: desktopURL, fallbackTimestamp: t0))
        XCTAssertEqual(err.surface, .desktop)
        XCTAssertEqual(err.kind, .turnFailed(.failed))

        // SYSTEM_MESSAGE & daemon commands must be ignored
        XCTAssertNil(AntigravityTranscriptParser.parse(
            line: #"{"type":"SYSTEM_MESSAGE","status":"DONE"}"#,
            fileURL: cliURL,
            fallbackTimestamp: t0
        ))
        XCTAssertNil(AntigravityTranscriptParser.parse(
            line: #"{"type":"RUN_COMMAND","status":"RUNNING","is_daemon":true}"#,
            fileURL: cliURL,
            fallbackTimestamp: t0
        ))

        // CHECKPOINT -> compacting, WAITING -> waitingApproval, CANCELED -> interrupted
        let ckpt = try XCTUnwrap(AntigravityTranscriptParser.parse(
            line: #"{"type":"CHECKPOINT","status":"RUNNING"}"#,
            fileURL: cliURL,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(ckpt.kind, .compacting)

        let waiting = try XCTUnwrap(AntigravityTranscriptParser.parse(
            line: #"{"type":"RUN_COMMAND","status":"WAITING"}"#,
            fileURL: cliURL,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(waiting.kind, .waitingApproval(nil))

        let canceled = try XCTUnwrap(AntigravityTranscriptParser.parse(
            line: #"{"type":"PLANNER_RESPONSE","status":"CANCELED"}"#,
            fileURL: cliURL,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(canceled.kind, .turnFailed(.interrupted))

        // GENERIC tool step inherits prior PLANNER_RESPONSE tool category
        let generic = try XCTUnwrap(AntigravityTranscriptParser.parse(
            line: #"{"type":"GENERIC","status":"RUNNING"}"#,
            fileURL: ideURL,
            lastToolCategory: .edit,
            fallbackTimestamp: t0
        ))
        XCTAssertEqual(generic.surface, .ide)
        XCTAssertEqual(generic.kind, .toolStarted(.edit))
    }
}
