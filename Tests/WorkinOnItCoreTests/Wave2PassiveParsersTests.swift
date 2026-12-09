import Foundation
import SQLite3
import XCTest
@testable import WorkinOnItCore

final class Wave2PassiveParsersTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("workinonit-wave2-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    private func createDatabase(named fileName: String, statements: [String]) throws -> URL {
        let dbURL = tempRoot.appendingPathComponent(fileName)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        defer { if let handle { sqlite3_close(handle) } }
        XCTAssertEqual(sqlite3_exec(handle, "PRAGMA journal_mode = WAL;", nil, nil, nil), SQLITE_OK)
        for sql in statements {
            var errMsg: UnsafeMutablePointer<CChar>?
            let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
            if rc != SQLITE_OK {
                let msg = errMsg.map { String(cString: $0) } ?? "unknown"
                sqlite3_free(errMsg)
                XCTFail("SQLite exec failed (\(msg)): \(sql)")
            }
        }
        return dbURL
    }

    func testFamilyReuseTRAEQoderOpenClaude() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)

        // TRAE CLI 2.0 reuses CodexRolloutParser with task_complete.error support
        let traeURL = URL(fileURLWithPath: "/Users/gray/.trae/cli/sessions/2026/12/09/rollout-2026-12-09-11111111-2222-3333-4444-555555555555.jsonl")
        let traeFail = try XCTUnwrap(CodexRolloutParser.parse(
            line: #"{"type":"event_msg","payload":{"type":"task_complete","error":"context limit exceeded"}}"#,
            fileURL: traeURL,
            fallbackTimestamp: now,
            tool: .trae
        ))
        XCTAssertEqual(traeFail.key.tool, .trae)
        XCTAssertEqual(traeFail.kind, .turnFailed(.failed))

        let traeUsage = try XCTUnwrap(CodexRolloutParser.parseTokenUsage(
            line: #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":42000}}}}"#,
            fileURL: traeURL,
            fallbackTimestamp: now,
            tool: .trae
        ))
        XCTAssertEqual(traeUsage.tool, .trae)
        XCTAssertEqual(traeUsage.observedTotalTokens, 42_000)

        // Qoder CLI CN inclusive cache_read_input_tokens does not double count
        let qoderURL = URL(fileURLWithPath: "/Users/gray/.qoder-cn/projects/proj/sess-1.jsonl")
        let qoderLine = #"{"type":"assistant","sessionId":"sess-1","message":{"id":"m1","stop_reason":"end_turn","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":10000,"cache_read_input_tokens":8000,"cache_creation_input_tokens":500,"output_tokens":400}}}"#
        let qoderEvent = try XCTUnwrap(ClaudeTranscriptParser.parse(line: qoderLine, fileURL: qoderURL, fallbackTimestamp: now, tool: .qoder))
        XCTAssertEqual(qoderEvent.key.tool, .qoder)
        XCTAssertEqual(qoderEvent.kind, .turnCompleted)
        let qoderCNUsage = try XCTUnwrap(ClaudeTranscriptParser.parseTokenUsage(line: qoderLine, fileURL: qoderURL, fallbackTimestamp: now, tool: .qoder, inputIncludesCacheRead: true))
        XCTAssertEqual(qoderCNUsage.observedTotalTokens, 10_900) // max(10000,8000) + 500 + 400

        // OpenClaude PID status JSON
        let ocURL = URL(fileURLWithPath: "/Users/gray/.openclaude/sessions/3456.json")
        let ocParsed = try XCTUnwrap(OpenClaudeStatusParser.parsePIDStatusJSON(
            data: Data(#"{"pid":3456,"sessionId":"oc-s1","status":"waiting","waitingFor":"tool_approval"}"#.utf8),
            fileURL: ocURL,
            fallbackTimestamp: now,
            pidAlive: { $0 == 3456 }
        ))
        XCTAssertEqual(ocParsed.event.key, CanonicalSessionKey(tool: .openclaude, nativeSessionID: "oc-s1"))
        XCTAssertEqual(ocParsed.event.kind, .waitingApproval(nil))
        XCTAssertEqual(ocParsed.pid, 3456)
    }

    func testPiOMPAndAuggieFamilyParser() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)
        let piURL = URL(fileURLWithPath: "/Users/gray/.pi/agent/sessions/--repo--/pi-1.jsonl")

        let approval = try XCTUnwrap(PiFamilyJSONLParser.parse(
            line: #"{"type":"tool_approval_requested","toolName":"bash"}"#,
            fileURL: piURL,
            tool: .omp,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(approval.key.tool, .omp)
        XCTAssertEqual(approval.kind, .waitingApproval(.shell))

        let assistantLine = #"{"type":"message","id":"e2","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"done"}],"usage":{"input":1000,"output":300,"cacheRead":5000,"cacheWrite":200,"reasoning":100}}}"#
        let done = try XCTUnwrap(PiFamilyJSONLParser.parse(line: assistantLine, fileURL: piURL, tool: .pi, fallbackTimestamp: now))
        XCTAssertEqual(done.kind, .turnCompleted)
        let usage = try XCTUnwrap(PiFamilyJSONLParser.parseTokenUsage(line: assistantLine, fileURL: piURL, tool: .pi, fallbackTimestamp: now))
        XCTAssertEqual(usage.observedTotalTokens, 6_600)

        XCTAssertEqual(PiFamilyJSONLParser.parseOMPOwnerPID(data: Data("8123\n".utf8)), 8123)
    }

    func testGrokMuseCodeBuddyKiroDroidParsers() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)

        // Grok Build: 5-phase + inclusive inputTokens
        let grokEventsURL = URL(fileURLWithPath: "/Users/gray/.grok/sessions/proj/g-1/events.jsonl")
        let grokWait = try XCTUnwrap(GrokBuildParser.parseEventLine(
            line: #"{"type":"phase_changed","phase":"permission_prompt","tool":"bash"}"#,
            fileURL: grokEventsURL,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(grokWait.kind, .waitingApproval(.shell))
        let grokUsage = try XCTUnwrap(GrokBuildParser.parseTokenUsage(
            line: #"{"turn_id":"t1","usage":{"inputTokens":12000,"cachedReadTokens":9000,"outputTokens":800,"reasoningTokens":200}}"#,
            fileURL: grokEventsURL,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(grokUsage.observedTotalTokens, 13_000) // inclusive inputTokens!
        let grokActive = GrokBuildParser.parseActiveSessions(data: Data(#"{"g-1":{"pid":5512,"cwd":"/repo"}}"#.utf8))
        XCTAssertEqual(grokActive.first?.pid, 5512)

        // Meta Muse Code
        let museURL = URL(fileURLWithPath: "/Users/gray/.local/share/muse/sessions/2026/12/09/m-1/session.jsonl")
        let museWait = try XCTUnwrap(MuseCodeParser.parse(
            line: #"{"type":"approval.requested","payload":{"tool":"edit_file"}}"#,
            fileURL: museURL,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(museWait.kind, .waitingApproval(.edit))
        let museUsage = try XCTUnwrap(MuseCodeParser.parseTokenUsage(
            line: #"{"type":"model_completed","id":"ev1","payload":{"usage":{"input_tokens":500,"output_tokens":200,"cache_read_tokens":3000,"cache_write_tokens":100,"reasoning_tokens":50}}}"#,
            fileURL: museURL,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(museUsage.observedTotalTokens, 3_850)

        // Tencent CodeBuddy: filters host-injected user rows & captures usage on function_call
        let cbURL = URL(fileURLWithPath: "/Users/gray/.codebuddy/projects/repo/cb-1.jsonl")
        XCTAssertNil(CodeBuddyParser.parse(
            line: #"{"role":"user","providerData":{"skipRun":true}}"#,
            fileURL: cbURL,
            fallbackTimestamp: now
        ))
        let cbToolLine = #"{"type":"function_call","name":"bash","providerData":{"messageId":"cb-m1","usage":{"input_tokens":1500,"output_tokens":300,"cache_read_input_tokens":4000}}}"#
        XCTAssertEqual(CodeBuddyParser.parse(line: cbToolLine, fileURL: cbURL, fallbackTimestamp: now)?.kind, .toolStarted(.shell))
        let cbUsage = try XCTUnwrap(CodeBuddyParser.parseTokenUsage(line: cbToolLine, fileURL: cbURL, fallbackTimestamp: now))
        XCTAssertEqual(cbUsage.scopeKey, "codebuddy:cb-1:cb-m1")
        XCTAssertEqual(cbUsage.observedTotalTokens, 5_800)

        // AWS Kiro CLI V3 pending_interaction
        let kiroURL = URL(fileURLWithPath: "/Users/gray/.kiro/sessions/h1/sess_k1/messages.jsonl")
        let kiroWait = try XCTUnwrap(KiroCLIParser.parse(
            line: #"{"type":"pending_interaction","kind":"tool_approval","tool":"bash"}"#,
            fileURL: kiroURL,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(kiroWait.kind, .waitingApproval(.shell))

        // Factory Droid settings.json token usage
        let droidSample = try XCTUnwrap(FactoryDroidParser.parseSettingsTokenUsage(
            data: Data(#"{"tokenUsage":{"inputTokens":2000,"outputTokens":500,"cacheCreationTokens":300,"cacheReadTokens":7000,"thinkingTokens":200}}"#.utf8),
            sessionID: "d-1",
            timestamp: now
        ))
        XCTAssertEqual(droidSample.observedTotalTokens, 10_000)
    }

    func testReasonixPrimeJcodeAnteAutohandCommandCodeVibeDevinJSONL() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)

        // Reasonix adjudication barrier
        let adjURL = URL(fileURLWithPath: "/Users/gray/.reasonix/projects/p/sessions/s1.adjudication.jsonl")
        let adjWait = try XCTUnwrap(ReasonixParser.parse(line: #"{"status":"open","tool":"bash"}"#, fileURL: adjURL, fallbackTimestamp: now))
        XCTAssertEqual(adjWait.kind, .waitingApproval(.shell))

        // Prime Agent filters rlmDepth > 0
        let primeURL = URL(fileURLWithPath: "/Users/gray/.prime/agent/sessions/p1.jsonl")
        XCTAssertNil(PrimeAgentParser.parse(line: #"{"rlmDepth":1,"type":"message","message":{"role":"user"}}"#, fileURL: primeURL, fallbackTimestamp: now))
        XCTAssertEqual(PrimeAgentParser.parse(line: #"{"rlmDepth":0,"type":"message","message":{"role":"user"}}"#, fileURL: primeURL, fallbackTimestamp: now)?.kind, .turnStarted)

        // Jcode ask_user
        let jcodeURL = URL(fileURLWithPath: "/Users/gray/.jcode/sessions/j1.journal.jsonl")
        XCTAssertEqual(JcodeParser.parseJournalLine(line: #"{"type":"ask_user"}"#, fileURL: jcodeURL, fallbackTimestamp: now)?.kind, .waitingInput)

        // Ante TurnPause & inclusive input_tokens
        let anteURL = URL(fileURLWithPath: "/Users/gray/.ante/sessions/ses_1/events.jsonl")
        XCTAssertEqual(AnteParser.parse(line: #"{"type":"TurnPause"}"#, fileURL: anteURL, fallbackTimestamp: now)?.kind, .waitingInput)
        XCTAssertEqual(AnteParser.parseTokenUsage(line: #"{"id":"1","usage":{"input_tokens":5000,"cache_read_tokens":4000,"output_tokens":500}}"#, fileURL: anteURL, fallbackTimestamp: now)?.observedTotalTokens, 5_500)

        // Autohand active-agents JSON
        let ahURL = URL(fileURLWithPath: "/Users/gray/.autohand/active-agents/a1.json")
        let ahObs = try XCTUnwrap(AutohandParser.parseActiveAgentJSON(
            data: Data(#"{"sessionId":"a1","pid":6001,"status":"working","activity":{"phase":"waiting_input"}}"#.utf8),
            fileURL: ahURL,
            fallbackTimestamp: now,
            pidAlive: { $0 == 6001 }
        ))
        XCTAssertEqual(ahObs.event.kind, .waitingInput)

        // Command Code status JSON
        let ccURL = URL(fileURLWithPath: "/Users/gray/.commandcode/session-messages/c1.json")
        let ccObs = try XCTUnwrap(CommandCodeParser.parseSessionStatusJSON(
            data: Data(#"{"sessionId":"c1","status":"waiting_question"}"#.utf8),
            fileURL: ccURL,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(ccObs.event.kind, .waitingInput)

        // Mistral Vibe tool-calls.jsonl
        let vibeURL = URL(fileURLWithPath: "/Users/gray/.vibe/logs/session/unified/v1/tool-calls.jsonl")
        XCTAssertEqual(MistralVibeParser.parseToolCallLine(line: #"{"tool":"grep","status":"running"}"#, fileURL: vibeURL, fallbackTimestamp: now)?.kind, .toolStarted(.search))

        // Devin CLI JSONL request_id deduplication
        let devinURL = URL(fileURLWithPath: "/Users/gray/.local/share/devin/cli/sessions/dv1/log.jsonl")
        let devinUsage = try XCTUnwrap(DevinJSONLParser.parseTokenUsage(
            line: #"{"metadata":{"request_id":"req-9"},"metrics":{"input_tokens":1000,"output_tokens":400,"cache_read_tokens":6000,"cache_creation_tokens":200}}"#,
            fileURL: devinURL,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(devinUsage.scopeKey, "devin:dv1:req-9")
        XCTAssertEqual(devinUsage.observedTotalTokens, 7_600)
    }

    func testWave2SQLiteReadersGooseHermesDevinOpenClawCrush() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000.0)
        let cutoff = now.addingTimeInterval(-600)

        // Block Goose
        let gooseDB = try createDatabase(named: "goose.db", statements: [
            "CREATE TABLE sessions (id TEXT PRIMARY KEY, working_dir TEXT, updated_at INTEGER);",
            "CREATE TABLE messages (session_id TEXT, role TEXT, content_json TEXT);",
            "CREATE TABLE usage_ledger (session_id TEXT, input_tokens INTEGER, output_tokens INTEGER, cache_read_tokens INTEGER, cache_write_tokens INTEGER);",
            "INSERT INTO sessions VALUES ('g1', '/Users/gray/repo', \(nowMs));",
            "INSERT INTO messages VALUES ('g1', 'assistant', '[{\"type\":\"actionRequired\",\"data\":{\"type\":\"toolConfirmation\",\"toolName\":\"bash\"}}]');",
            "INSERT INTO usage_ledger VALUES ('g1', 1000, 300, 5000, 200);",
        ])
        let gooseObs = GooseSQLiteReader.readObservations(dbURL: gooseDB, since: cutoff, now: now)
        XCTAssertEqual(gooseObs.count, 1)
        XCTAssertEqual(gooseObs[0].event.kind, .waitingApproval(.shell))
        XCTAssertEqual(gooseObs[0].tokenUsage?.observedTotalTokens, 6_500)

        // Nous Hermes
        let hermesDB = try createDatabase(named: "hermes.db", statements: [
            "CREATE TABLE sessions (id TEXT PRIMARY KEY, status TEXT, last_activity_at INTEGER);",
            "CREATE TABLE session_model_usage (session_id TEXT, input_tokens INTEGER, output_tokens INTEGER, cache_read_tokens INTEGER);",
            "INSERT INTO sessions VALUES ('h1', 'running', \(nowMs));",
            "INSERT INTO session_model_usage VALUES ('h1', 2000, 500, 3000);",
        ])
        let hermesObs = HermesSQLiteReader.readObservations(dbURL: hermesDB, activePIDs: ["h1": 9001], since: cutoff, now: now, pidAlive: { $0 == 9001 })
        XCTAssertEqual(hermesObs.first?.event.kind, .turnStarted)
        XCTAssertEqual(hermesObs.first?.ownerPID, 9001)
        XCTAssertEqual(hermesObs.first?.tokenUsage?.observedTotalTokens, 5_500)

        // OpenClaw operator_approvals + session_nodes
        let ocStateDB = try createDatabase(named: "openclaw.sqlite", statements: [
            "CREATE TABLE operator_approvals (id TEXT PRIMARY KEY, session_id TEXT, tool_name TEXT, status TEXT, created_at INTEGER);",
            "INSERT INTO operator_approvals VALUES ('ap-1', 'oc-s1', 'exec_command', 'pending', \(nowMs));",
        ])
        let ocApprovals = OpenClawSQLiteReader.readApprovalObservations(stateDBURL: ocStateDB, since: cutoff, now: now)
        XCTAssertEqual(ocApprovals.first?.event.kind, .waitingApproval(.shell))

        // Crush projects.json discovery
        let projectsFile = tempRoot.appendingPathComponent("projects.json")
        try Data(#"{"projects":[{"path":"/Users/gray/demo"}]}"#.utf8).write(to: projectsFile)
        let crushDBs = CrushProjectsDiscovery.discoverDatabaseURLs(fromProjectsJSON: projectsFile)
        XCTAssertEqual(crushDBs.first?.path, "/Users/gray/demo/.crush/crush.db")
    }

    func testWave2SnapshotReadersContinueRovoDevCodebuffAuggie() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)

        // Continue CLI: generated -> waitingApproval, half-written -> nil
        let contURL = URL(fileURLWithPath: "/Users/gray/.continue/sessions/ct-1.json")
        XCTAssertNil(ContinueSnapshotReader.parse(data: Data("{broken".utf8), fileURL: contURL, fallbackTimestamp: now))
        let contObs = try XCTUnwrap(ContinueSnapshotReader.parse(
            data: Data(#"{"sessionId":"ct-1","history":[{"toolCallStates":[{"status":"generated","toolCall":{"function":{"name":"bash"}}}]}],"usage":{"promptTokens":1000,"generatedTokens":200,"cachedTokens":3000,"cacheWriteTokens":100}}"#.utf8),
            fileURL: contURL,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(contObs.event.kind, .waitingApproval(.shell))
        XCTAssertEqual(contObs.tokenUsage?.observedTotalTokens, 4_300)

        // Rovo Dev: 0-byte -> nil, valid context -> toolStarted + tokens
        let rovoURL = URL(fileURLWithPath: "/Users/gray/.rovodev/sessions/rv-1/session_context.json")
        XCTAssertNil(RovoDevSnapshotReader.parse(data: Data(), fileURL: rovoURL, fallbackTimestamp: now))
        let rovoObs = try XCTUnwrap(RovoDevSnapshotReader.parse(
            data: Data(#"{"message_history":[{"parts":[{"part_kind":"tool-call","tool_name":"edit_file"}]}],"usage":{"input_tokens":800,"output_tokens":200,"cache_read_tokens":2000,"cache_write_tokens":100}}"#.utf8),
            fileURL: rovoURL,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(rovoObs.event.kind, .toolStarted(.edit))
        XCTAssertEqual(rovoObs.tokenUsage?.observedTotalTokens, 3_100)

        // Codebuff / Freebuff run-state.json
        let cbURL = URL(fileURLWithPath: "/Users/gray/.config/manicode/projects/app/chats/c1/run-state.json")
        let cbObs = try XCTUnwrap(CodebuffSnapshotReader.parseRunState(
            data: Data(#"{"status":"ask-user"}"#.utf8),
            fileURL: cbURL,
            fallbackTimestamp: now
        ))
        XCTAssertEqual(cbObs.event.kind, .waitingInput)
        XCTAssertEqual(cbObs.event.key.tool, .codebuff)

        // All 42 AgentToolKind cases have non-zero colors, labels, and display names
        for tool in AgentToolKind.allCases {
            let color = AgentVesselMath.linearColor(for: tool)
            XCTAssertGreaterThan(color.x + color.y + color.z, 0.01)
            XCTAssertFalse(AgentVesselMath.singleWordLabel(for: tool).isEmpty)
            XCTAssertFalse(tool.defaultDisplayName.isEmpty)
        }
    }
}
