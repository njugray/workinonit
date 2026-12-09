import Foundation
import SQLite3
import XCTest
import simd
@testable import WorkinOnItCore

final class VoyageLedgerTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("workinonit-voyage-tests-\(UUID().uuidString)", isDirectory: true)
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
        let rc = sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        XCTAssertEqual(rc, SQLITE_OK)
        defer { if let handle { sqlite3_close(handle) } }

        let pragmaRC = sqlite3_exec(handle, "PRAGMA journal_mode = WAL;", nil, nil, nil)
        XCTAssertEqual(pragmaRC, SQLITE_OK)

        for sql in statements {
            var errMsg: UnsafeMutablePointer<CChar>?
            let execRC = sqlite3_exec(handle, sql, nil, nil, &errMsg)
            if execRC != SQLITE_OK {
                let msg = errMsg.map { String(cString: $0) } ?? "unknown error"
                sqlite3_free(errMsg)
                XCTFail("SQLite exec failed (\(msg)): \(sql)")
            }
        }
        return dbURL
    }

    func testDistanceFormatter() {
        XCTAssertEqual(VoyageDistanceFormatter.format(meters: 0), "0 m")
        XCTAssertEqual(VoyageDistanceFormatter.format(meters: 999), "999 m")
        XCTAssertEqual(VoyageDistanceFormatter.format(meters: 1_500), "1.5 km")
        XCTAssertEqual(VoyageDistanceFormatter.format(meters: 384_400_000), "384,400 km")
        XCTAssertEqual(VoyageDistanceFormatter.format(meters: 54_600_000_000), "54.60M km")
        XCTAssertEqual(VoyageDistanceFormatter.format(meters: 149_597_870_700), "1.00 AU")
    }

    func testMilestoneResolutionAndProgressClamping() {
        let r0 = VoyageMilestone.resolve(forMeters: 0)
        XCTAssertEqual(r0.current, .earthDock)
        XCTAssertEqual(r0.next, .karmanLine)
        XCTAssertEqual(r0.progress, 0.0, accuracy: 1e-6)

        let rKarman = VoyageMilestone.resolve(forMeters: 100_000)
        XCTAssertEqual(rKarman.current, .karmanLine)
        XCTAssertEqual(rKarman.next, .leoISS)
        XCTAssertEqual(rKarman.progress, 0.0, accuracy: 1e-6)

        let rMid = VoyageMilestone.resolve(forMeters: 200_000)
        XCTAssertEqual(rMid.current, .karmanLine)
        XCTAssertEqual(rMid.next, .leoISS)
        XCTAssertGreaterThan(rMid.progress, 0.0)
        XCTAssertLessThan(rMid.progress, 1.0)

        let rLunar = VoyageMilestone.resolve(forMeters: 384_400_000)
        XCTAssertEqual(rLunar.current, .lunarOrbit)
        XCTAssertEqual(rLunar.next, .sunEarthL2)

        let rInterstellar = VoyageMilestone.resolve(forMeters: 99_000_000_000_000)
        XCTAssertEqual(rInterstellar.current, .heliopause)
        XCTAssertNil(rInterstellar.next)
        XCTAssertEqual(rInterstellar.progress, 1.0, accuracy: 1e-6)
    }

    func testVoyageLedgerStrict1To1ColdStartMonotonicPersistenceAndPruning() throws {
        let t0 = Date(timeIntervalSince1970: 1_765_200_000)
        var ledger = VoyageLedger()

        // Cold-start historical scope initializes watermark without crediting pre-launch distance.
        let baselined = ledger.record(
            TokenUsageSample(tool: .codex, scopeKey: "codex:old-session", observedTotalTokens: 1_000_000, timestamp: t0),
            baselineOnly: true
        )
        XCTAssertFalse(baselined)
        XCTAssertEqual(ledger.snapshot().ships.count, 0)

        // Incrementing on the same session credits only the delta (1 token = 1 m).
        let incremented = ledger.record(
            TokenUsageSample(tool: .codex, scopeKey: "codex:old-session", observedTotalTokens: 1_250_000, timestamp: t0.addingTimeInterval(15)),
            baselineOnly: false
        )
        XCTAssertTrue(incremented)
        XCTAssertEqual(ledger.snapshot().ships.first?.distanceMeters, 250_000)

        // Non-monotonic smaller sample must not regress or double-count.
        let regressed = ledger.record(
            TokenUsageSample(tool: .codex, scopeKey: "codex:old-session", observedTotalTokens: 1_200_000, timestamp: t0.addingTimeInterval(20)),
            baselineOnly: false
        )
        XCTAssertFalse(regressed)
        XCTAssertEqual(ledger.snapshot().ships.first?.distanceMeters, 250_000)

        // Live brand-new session on another agent credits full amount and sorts descending.
        XCTAssertTrue(ledger.record(
            TokenUsageSample(tool: .claude, scopeKey: "claude:msg1:req1", observedTotalTokens: 800_000, timestamp: t0.addingTimeInterval(25)),
            baselineOnly: false
        ))
        let snap = ledger.snapshot()
        XCTAssertEqual(snap.ships.map(\.tool), [.claude, .codex])
        XCTAssertEqual(snap.totalDistanceMeters, 1_050_000)

        // Persist and reload round-trip.
        let ledgerURL = tempRoot.appendingPathComponent("WorkinOnIt/voyage-ledger.json")
        try ledger.save(to: ledgerURL)
        var reloaded = VoyageLedger.load(from: ledgerURL)
        XCTAssertEqual(reloaded, ledger)

        // Pruning old watermarks clears stale watermarks while preserving recent watermarks and ship totals.
        let freshSample = TokenUsageSample(tool: .gemini, scopeKey: "gemini:fresh", observedTotalTokens: 42_000, timestamp: t0.addingTimeInterval(100))
        XCTAssertTrue(reloaded.record(freshSample, baselineOnly: false))
        reloaded.pruneWatermarks(olderThan: t0.addingTimeInterval(50))
        XCTAssertNil(reloaded.watermarks["codex:old-session"])
        XCTAssertNil(reloaded.watermarks["claude:msg1:req1"])
        XCTAssertNotNil(reloaded.watermarks["gemini:fresh"])
        XCTAssertEqual(reloaded.ships[AgentToolKind.codex.rawValue]?.totalTokens, 250_000)
    }

    func testAgentStatusSnapshotBackwardCompatibleDecodingAndSessionTracker() throws {
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "revision": 7,
          "updatedAt": "2026-12-08T10:00:00Z",
          "privacyLevel": "strict",
          "summary": {
            "overallState": "idle",
            "intensity": 0.0,
            "counts": { "working": 0, "waiting": 0, "completed": 0, "error": 0 },
            "activeTools": []
          },
          "sources": { "hasConfiguredSource": true, "items": [] },
          "sessions": []
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(AgentStatusSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.revision, 7)
        XCTAssertEqual(decoded.voyage, .empty)

        var tracker = SessionTracker(privacyLevel: .strict)
        let beforeRev = tracker.snapshot(now: .now).revision
        let voyage = VoyageSnapshot(ships: [VoyageShipSnapshot(tool: .codex, totalTokens: 50_000, lastBurnAt: .now)])
        tracker.setVoyage(voyage)
        let after = tracker.snapshot(now: .now)
        XCTAssertEqual(after.revision, beforeRev + 1)
        XCTAssertEqual(after.voyage, voyage)
    }

    func testWave0AndWave1TokenParsers() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)

        // 1. Codex rollout token_count (explicit total_tokens & fallback input+output)
        let codexURL = tempRoot.appendingPathComponent("rollout-2026-12-08T10-00-00-11111111-1111-1111-1111-111111111111.jsonl")
        let codexLine = #"{"timestamp":"2026-12-08T10:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1200,"cached_input_tokens":800,"output_tokens":300,"total_tokens":1500}}}}"#
        let codexSample = try XCTUnwrap(CodexRolloutParser.parseTokenUsage(line: codexLine, fileURL: codexURL, fallbackTimestamp: now))
        XCTAssertEqual(codexSample.tool, .codex)
        XCTAssertEqual(codexSample.scopeKey, "codex:11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(codexSample.observedTotalTokens, 1_500)

        let codexFallbackLine = #"{"timestamp":"2026-12-08T10:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":900,"output_tokens":450}}}}"#
        let codexFallback = try XCTUnwrap(CodexRolloutParser.parseTokenUsage(line: codexFallbackLine, fileURL: codexURL, fallbackTimestamp: now))
        XCTAssertEqual(codexFallback.observedTotalTokens, 1_350)

        // 2. Claude transcript (main + isSidechain subagent + msg/req dedup)
        let claudeURL = tempRoot.appendingPathComponent("claude-sess.jsonl")
        let claudeStreamChunk = #"{"timestamp":"2026-12-08T10:00:01Z","type":"assistant","sessionId":"s1","requestId":"req_9","message":{"id":"msg_9","usage":{"input_tokens":100,"cache_creation_input_tokens":400,"cache_read_input_tokens":2000,"output_tokens":50}}}"#
        let claudeFinalChunk = #"{"timestamp":"2026-12-08T10:00:02Z","type":"assistant","isSidechain":true,"sessionId":"s1","agentId":"sub1","requestId":"req_9","message":{"id":"msg_9","usage":{"input_tokens":100,"cache_creation_input_tokens":400,"cache_read_input_tokens":2000,"output_tokens":250}}}"#
        let c1 = try XCTUnwrap(ClaudeTranscriptParser.parseTokenUsage(line: claudeStreamChunk, fileURL: claudeURL, fallbackTimestamp: now))
        let c2 = try XCTUnwrap(ClaudeTranscriptParser.parseTokenUsage(line: claudeFinalChunk, fileURL: claudeURL, fallbackTimestamp: now))
        XCTAssertEqual(c1.scopeKey, "claude:msg_9:req_9")
        XCTAssertEqual(c1.observedTotalTokens, 2_550)
        XCTAssertEqual(c2.scopeKey, "claude:msg_9:req_9")
        XCTAssertEqual(c2.observedTotalTokens, 2_750)

        // Streaming dedup keeps only delta (2750 total, NOT 2550 + 2750).
        var claudeLedger = VoyageLedger()
        XCTAssertTrue(claudeLedger.record(c1, baselineOnly: false))
        XCTAssertTrue(claudeLedger.record(c2, baselineOnly: false))
        XCTAssertEqual(claudeLedger.snapshot().ships.first?.distanceMeters, 2_750)

        // 3. Antigravity PLANNER_RESPONSE
        let agyURL = tempRoot.appendingPathComponent("brain/conv-42/.system_generated/logs/transcript.jsonl")
        let agyLine = #"{"type":"PLANNER_RESPONSE","step_index":3,"input_tokens":600,"output_tokens":120,"cache_read_tokens":3400,"created_at":"2026-12-08T10:02:00Z"}"#
        let agySample = try XCTUnwrap(AntigravityTranscriptParser.parseTokenUsage(line: agyLine, fileURL: agyURL, fallbackTimestamp: now))
        XCTAssertEqual(agySample.tool, .antigravity)
        XCTAssertEqual(agySample.scopeKey, "agy:conv-42:3")
        XCTAssertEqual(agySample.observedTotalTokens, 4_120)

        // 4. GitHub Copilot session.usage_record (inputTokens + outputTokens only; never double-add cacheReadTokens)
        let copilotURL = tempRoot.appendingPathComponent("session-state/cop-1/events.jsonl")
        let copilotLine = #"{"type":"session.usage_record","id":"evt-7","timestamp":"2026-12-08T10:03:00Z","data":{"sessionId":"cop-1","usage":{"inputTokens":5000,"outputTokens":400,"cacheReadTokens":4200,"cacheWriteTokens":100}}}"#
        let copilotSample = try XCTUnwrap(CopilotEventsParser.parseTokenUsage(line: copilotLine, fileURL: copilotURL, fallbackTimestamp: now))
        XCTAssertEqual(copilotSample.tool, .copilot)
        XCTAssertEqual(copilotSample.scopeKey, "copilot:cop-1:evt-7")
        XCTAssertEqual(copilotSample.observedTotalTokens, 5_400)

        // 5. Gemini transcript (skip mutation patch; parse gemini tokens)
        let geminiURL = tempRoot.appendingPathComponent("chats/session-gem.jsonl")
        let patchLine = #"{"$set":{"tokens":{"total":999}}}"#
        XCTAssertNil(GeminiTranscriptParser.parseTokenUsage(line: patchLine, fileURL: geminiURL, fallbackTimestamp: now))
        let geminiLine = #"{"type":"gemini","id":"gmsg-1","sessionId":"gem-7","timestamp":"2026-12-08T10:04:00Z","tokens":{"input":1000,"output":250,"cached":3000,"thoughts":150,"tool":50}}"#
        let geminiSample = try XCTUnwrap(GeminiTranscriptParser.parseTokenUsage(line: geminiLine, fileURL: geminiURL, fallbackTimestamp: now))
        XCTAssertEqual(geminiSample.tool, .gemini)
        XCTAssertEqual(geminiSample.scopeKey, "gemini:gem-7:gmsg-1")
        XCTAssertEqual(geminiSample.observedTotalTokens, 4_450)

        // 6. Qwen transcript usageMetadata
        let qwenURL = tempRoot.appendingPathComponent("chats/qwen-1.jsonl")
        let qwenLine = #"{"type":"assistant","uuid":"qu-1","sessionId":"qw-9","timestamp":"2026-12-08T10:05:00Z","usageMetadata":{"promptTokenCount":1200,"candidatesTokenCount":300,"thoughtsTokenCount":100}}"#
        let qwenSample = try XCTUnwrap(QwenTranscriptParser.parseTokenUsage(line: qwenLine, fileURL: qwenURL, fallbackTimestamp: now))
        XCTAssertEqual(qwenSample.tool, .qwen)
        XCTAssertEqual(qwenSample.scopeKey, "qwen:qw-9:qu-1")
        XCTAssertEqual(qwenSample.observedTotalTokens, 1_600)

        // 7. Kimi wire.jsonl modern usage.record & legacy StatusUpdate.token_usage
        let kimiURL = tempRoot.appendingPathComponent("sessions/kimi-1/agents/main/wire.jsonl")
        let kimiModernLine = #"{"type":"usage.record","timestamp":1765200300,"payload":{"id":"kr-1","inputOther":700,"output":200,"inputCacheRead":3100,"inputCacheCreation":50}}"#
        let kimiModern = try XCTUnwrap(KimiWireParser.parseTokenUsage(line: kimiModernLine, fileURL: kimiURL, fallbackTimestamp: now))
        XCTAssertEqual(kimiModern.tool, .kimi)
        XCTAssertEqual(kimiModern.scopeKey, "kimi:kimi-1:kr-1")
        XCTAssertEqual(kimiModern.observedTotalTokens, 4_050)

        let kimiLegacyLine = #"{"timestamp":1765200310,"message":{"type":"StatusUpdate","id":"ks-2","payload":{"token_usage":{"input_other":500,"output":100,"input_cache_read":900,"input_cache_creation":25}}}}"#
        let kimiLegacy = try XCTUnwrap(KimiWireParser.parseTokenUsage(line: kimiLegacyLine, fileURL: kimiURL, fallbackTimestamp: now))
        XCTAssertEqual(kimiLegacy.tool, .kimi)
        XCTAssertEqual(kimiLegacy.scopeKey, "kimi:kimi-1:ks-2")
        XCTAssertEqual(kimiLegacy.observedTotalTokens, 1_525)
    }

    func testSQLiteTokenReaders() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)
        let updatedMs = Int64(now.timeIntervalSince1970 * 1000.0)
        let cutoff = now.addingTimeInterval(-600)

        // OpenCode V2
        let v2DB = try createDatabase(named: "opencode-v2.db", statements: [
            "CREATE TABLE session_v2 (id TEXT PRIMARY KEY, directory TEXT, time_updated INTEGER, time_busy INTEGER, time_idle INTEGER, idle_outcome TEXT, tokens_input INTEGER, tokens_output INTEGER, tokens_reasoning INTEGER, tokens_cache_read INTEGER, tokens_cache_write INTEGER);",
            "INSERT INTO session_v2 VALUES ('oc-2', '/tmp/proj', \(updatedMs), 0, \(updatedMs), 'succeeded', 1200, 300, 100, 4000, 200);",
        ])
        let v2Obs = OpenCodeFamilySQLiteReader.readObservations(dbURL: v2DB, tool: .opencode, since: cutoff, now: now)
        XCTAssertEqual(v2Obs.first?.tokenUsage?.observedTotalTokens, 5_800)
        XCTAssertEqual(v2Obs.first?.tokenUsage?.scopeKey, "opencode:db:oc-2")

        // ZCode V1 + turn_usage fallback
        let zcodeDB = try createDatabase(named: "zcode.db", statements: [
            "CREATE TABLE session (id TEXT PRIMARY KEY, cwd TEXT, time_updated INTEGER);",
            "INSERT INTO session VALUES ('zc-1', '/tmp/proj', \(updatedMs));",
            "CREATE TABLE turn_usage (id INTEGER PRIMARY KEY, session_id TEXT, input_tokens INTEGER, output_tokens INTEGER, cache_read_tokens INTEGER);",
            "INSERT INTO turn_usage VALUES (1, 'zc-1', 800, 200, 1000);",
            "INSERT INTO turn_usage VALUES (2, 'zc-1', 400, 150, 500);",
        ])
        let zObs = OpenCodeFamilySQLiteReader.readObservations(dbURL: zcodeDB, tool: .zcode, since: cutoff, now: now)
        XCTAssertEqual(zObs.first?.tokenUsage?.tool, .zcode)
        XCTAssertEqual(zObs.first?.tokenUsage?.scopeKey, "zcode:db:zc-1")
        XCTAssertEqual(zObs.first?.tokenUsage?.observedTotalTokens, 3_050)

        // Cline SQLite metadata_json aggregateUsage
        let clineDB = try createDatabase(named: "cline.db", statements: [
            "CREATE TABLE sessions (id TEXT PRIMARY KEY, status TEXT, updated_at INTEGER, cwd TEXT, metadata_json TEXT);",
            #"INSERT INTO sessions VALUES ('cl-1', 'completed', \#(updatedMs), '/tmp/proj', '{"aggregateUsage":{"inputTokens":1500,"outputTokens":350,"cacheReadTokens":6000,"cacheWriteTokens":250}}');"#,
        ])
        let cObs = ClineSQLiteReader.readObservations(dbURL: clineDB, since: cutoff, now: now)
        XCTAssertEqual(cObs.first?.tokenUsage?.tool, .cline)
        XCTAssertEqual(cObs.first?.tokenUsage?.scopeKey, "cline:db:cl-1")
        XCTAssertEqual(cObs.first?.tokenUsage?.observedTotalTokens, 8_100)
    }

    func testTrajectoryMathAndInactiveHoverSynthesis() throws {
        let now = Date(timeIntervalSince1970: 1_796_745_600)
        let layout = SolarSystemLayout.singleDisplay
        let planets = SolarSystemEphemeris.planetStates(at: now, animTime: 12.0, isMultiDisplay: false)
        let earth = planets[PlanetBodyID.earth.rawValue]

        // Radius monotonically increases with voyage distance
        let distances: [UInt64] = [
            0, 50_000, 408_000, 384_400_000, 54_600_000_000,
            300_000_000_000, 1_275_000_000_000, 25_000_000_000_000, 100_000_000_000_000,
        ]
        var prevR: Float = 0
        for dist in distances {
            let r = VoyageTrajectoryMath.targetHeliocentricRadius(distanceMeters: dist, layout: layout)
            XCTAssertGreaterThanOrEqual(r, prevR)
            prevR = r
        }

        let path = VoyageTrajectoryMath.sampleFlightPath(
            tool: .gemini,
            distanceMeters: 384_400_000,
            earth: earth,
            layout: layout,
            sampleCount: 64
        )
        XCTAssertEqual(path.count, 65)
        let firstXZ = hypot(path.first!.x, path.first!.z)
        let lastXZ = hypot(path.last!.x, path.last!.z)
        XCTAssertGreaterThan(lastXZ, firstXZ)

        // Inactive historical agent (Gemini) is synthesized & highlighted when hovered, while active Codex is dimmed.
        let snapshot = AgentStatusSnapshot(
            revision: 1,
            updatedAt: now,
            privacyLevel: .strict,
            summary: StatusSummary(
                overallState: .working,
                intensity: 0.7,
                counts: StatusCounts(working: 1, waiting: 0, completed: 0, error: 0),
                activeTools: [.codex]
            ),
            sources: CollectorSourcesStatus(hasConfiguredSource: true, items: []),
            sessions: [
                AgentSessionSnapshot(
                    sessionKey: "codex-1",
                    tool: .codex,
                    displayName: "Codex",
                    surface: .cli,
                    state: .working,
                    activeToolCategory: .shell,
                    updatedAt: now,
                    activityScore: 0.9
                ),
            ],
            voyage: VoyageSnapshot(ships: [
                VoyageShipSnapshot(tool: .codex, totalTokens: 142_850_000, lastBurnAt: now),
                VoyageShipSnapshot(tool: .gemini, totalTokens: 415_000, lastBurnAt: now.addingTimeInterval(-3600)),
            ])
        )

        let unhovered = AgentVesselMath.activeVessels(
            snapshot: snapshot,
            planets: planets,
            layout: layout,
            wallSec: 12.0,
            highlightedTool: nil
        )
        XCTAssertEqual(unhovered.map(\.tool), [.codex])
        XCTAssertFalse(unhovered[0].isHighlighted)
        XCTAssertFalse(unhovered[0].isDimmed)

        let hoveredGemini = AgentVesselMath.activeVessels(
            snapshot: snapshot,
            planets: planets,
            layout: layout,
            wallSec: 12.0,
            highlightedTool: .gemini
        )
        XCTAssertEqual(Set(hoveredGemini.map(\.tool)), [.codex, .gemini])
        let codexPose = try XCTUnwrap(hoveredGemini.first { $0.tool == .codex })
        let geminiPose = try XCTUnwrap(hoveredGemini.first { $0.tool == .gemini })
        XCTAssertFalse(codexPose.isHighlighted)
        XCTAssertTrue(codexPose.isDimmed)
        XCTAssertTrue(geminiPose.isHighlighted)
        XCTAssertFalse(geminiPose.isDimmed)
        XCTAssertEqual(geminiPose.state, .idle)
        XCTAssertEqual(geminiPose.distanceMeters, 415_000)
        XCTAssertEqual(geminiPose.loopSamples.count, 65)
    }
}
