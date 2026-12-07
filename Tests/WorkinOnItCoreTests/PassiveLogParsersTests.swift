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
}
