import Foundation
import SQLite3
import XCTest
@testable import WorkinOnItCore

final class SQLiteAgentReadersTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("workinonit-sqlite-tests-\(UUID().uuidString)", isDirectory: true)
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

    func testAntigravityConversationDBReader() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)

        let waitingDB = try createDatabase(named: "agy-wait.db", statements: [
            "CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER);",
            "INSERT INTO steps VALUES (1, 14, 3);",
            "INSERT INTO steps VALUES (2, 132, 9);",
        ])
        let waitingObs = try XCTUnwrap(AntigravityConversationDBReader.readObservation(
            dbURL: waitingDB,
            conversationID: "conv-wait",
            surface: .desktop,
            workspacePath: "/Users/gray/workinonit",
            now: now
        ))
        XCTAssertEqual(waitingObs.event.key, CanonicalSessionKey(tool: .antigravity, nativeSessionID: "conv-wait"))
        XCTAssertEqual(waitingObs.event.surface, .desktop)
        XCTAssertEqual(waitingObs.event.kind, .waitingApproval(nil))

        let errorDB = try createDatabase(named: "agy-err.db", statements: [
            "CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER);",
            "INSERT INTO steps VALUES (3, 17, 3);",
        ])
        let errorObs = try XCTUnwrap(AntigravityConversationDBReader.readObservation(
            dbURL: errorDB,
            conversationID: "conv-err",
            surface: .cli,
            workspacePath: nil,
            now: now
        ))
        XCTAssertEqual(errorObs.event.kind, .turnFailed(.failed))

        let doneDB = try createDatabase(named: "agy-done.db", statements: [
            "CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER);",
            "INSERT INTO steps VALUES (4, 15, 3);",
        ])
        let doneObs = try XCTUnwrap(AntigravityConversationDBReader.readObservation(
            dbURL: doneDB,
            conversationID: "conv-done",
            surface: .ide,
            workspacePath: nil,
            now: now
        ))
        XCTAssertEqual(doneObs.event.surface, .ide)
        XCTAssertEqual(doneObs.event.kind, .turnCompleted)
    }

    func testOpenCodeV2SQLiteReaderBusyStreamingAndIdleOutcomes() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000.0)
        let cutoff = now.addingTimeInterval(-600)

        let dbURL = try createDatabase(named: "opencode-v2.db", statements: [
            "CREATE TABLE session_v2 (id TEXT PRIMARY KEY, directory TEXT, time_busy INTEGER, time_idle INTEGER, idle_outcome TEXT, time_compacting INTEGER, time_suspended INTEGER, time_updated INTEGER);",
            "CREATE TABLE session_part (id TEXT PRIMARY KEY, session_id TEXT, data TEXT);",
            "INSERT INTO session_v2 VALUES ('oc2-run', '/Users/gray/workinonit', \(nowMs), 0, NULL, NULL, \(nowMs), \(nowMs));",
            "INSERT INTO session_part VALUES ('p1', 'oc2-run', '{\"type\":\"tool\",\"tool\":\"bash\",\"state\":{\"status\":\"streaming\"}}');",
            "INSERT INTO session_v2 VALUES ('oc2-done', '/Users/gray/other', \(nowMs - 5000), \(nowMs - 1000), 'succeeded', NULL, NULL, \(nowMs - 1000));",
            "INSERT INTO session_v2 VALUES ('oc2-fail', '/Users/gray/other', \(nowMs - 5000), \(nowMs - 2000), 'failed', NULL, NULL, \(nowMs - 2000));",
            "INSERT INTO session_v2 VALUES ('oc2-int', '/Users/gray/other', \(nowMs - 5000), \(nowMs - 3000), 'interrupted', NULL, NULL, \(nowMs - 3000));",
        ])

        let observations = OpenCodeFamilySQLiteReader.readObservations(
            dbURL: dbURL,
            tool: .opencode,
            since: cutoff,
            now: now
        )
        XCTAssertEqual(observations.count, 4)

        let byID = Dictionary(uniqueKeysWithValues: observations.map { ($0.event.key.nativeSessionID, $0) })
        XCTAssertEqual(byID["oc2-run"]?.event.kind, .toolStarted(.shell))
        XCTAssertEqual(byID["oc2-done"]?.event.kind, .turnCompleted)
        XCTAssertEqual(byID["oc2-fail"]?.event.kind, .turnFailed(.failed))
        XCTAssertEqual(byID["oc2-int"]?.event.kind, .turnFailed(.interrupted))
    }

    func testOpenCodeV1MiMoAndZCodeFamilyReader() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000.0)
        let cutoff = now.addingTimeInterval(-600)

        let mimoDB = try createDatabase(named: "mimocode.db", statements: [
            "CREATE TABLE session (id TEXT PRIMARY KEY, directory TEXT, time_updated INTEGER);",
            "CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT);",
            "CREATE TABLE part (id TEXT PRIMARY KEY, message_id TEXT, time_created INTEGER, data TEXT);",
            "INSERT INTO session VALUES ('mimo-1', '/Users/gray/repo', \(nowMs));",
            "INSERT INTO message VALUES ('msg-1', 'mimo-1', \(nowMs), '{\"role\":\"assistant\",\"time\":{\"created\":\(nowMs)}}');",
            "INSERT INTO part VALUES ('p-elicit', 'msg-1', \(nowMs), '{\"type\":\"elicitation\",\"message\":\"Confirm env?\"}');",
        ])

        let mimoObs = OpenCodeFamilySQLiteReader.readObservations(
            dbURL: mimoDB,
            tool: .mimocode,
            since: cutoff,
            now: now
        )
        XCTAssertEqual(mimoObs.count, 1)
        XCTAssertEqual(mimoObs[0].event.key, CanonicalSessionKey(tool: .mimocode, nativeSessionID: "mimo-1"))
        XCTAssertEqual(mimoObs[0].event.kind, .waitingInput)

        let zcodeDB = try createDatabase(named: "zcode.sqlite", statements: [
            "CREATE TABLE session (id TEXT PRIMARY KEY, cwd TEXT, time_updated INTEGER, last_outcome TEXT);",
            "CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT);",
            "CREATE TABLE part (id TEXT PRIMARY KEY, message_id TEXT, time_created INTEGER, data TEXT);",
            "CREATE TABLE session_runtime_presence (session_id TEXT, process_id INTEGER);",
            "INSERT INTO session VALUES ('z-live', '/Users/gray/repo', \(nowMs), NULL);",
            "INSERT INTO message VALUES ('m-live', 'z-live', \(nowMs), '{\"role\":\"assistant\",\"time\":{\"created\":\(nowMs)}}');",
            "INSERT INTO part VALUES ('p-live', 'm-live', \(nowMs), '{\"type\":\"tool\",\"tool\":\"edit_file\",\"state\":{\"status\":\"running\"}}');",
            "INSERT INTO session_runtime_presence VALUES ('z-live', 5001);",
            "INSERT INTO session VALUES ('z-dead', '/Users/gray/repo', \(nowMs - 1000), NULL);",
            "INSERT INTO message VALUES ('m-dead', 'z-dead', \(nowMs - 1000), '{\"role\":\"assistant\",\"time\":{\"created\":\(nowMs - 1000)}}');",
            "INSERT INTO session_runtime_presence VALUES ('z-dead', 9999);",
        ])

        let zObs = OpenCodeFamilySQLiteReader.readObservations(
            dbURL: zcodeDB,
            tool: .zcode,
            since: cutoff,
            now: now,
            pidAlive: { $0 == 5001 }
        )
        let byID = Dictionary(uniqueKeysWithValues: zObs.map { ($0.event.key.nativeSessionID, $0) })
        XCTAssertEqual(byID["z-live"]?.event.kind, .toolStarted(.edit))
        XCTAssertEqual(byID["z-live"]?.event.hasLiveProcessHandle, true)
        XCTAssertEqual(byID["z-live"]?.ownerPID, 5001)
        XCTAssertEqual(byID["z-dead"]?.event.hasLiveProcessHandle, false)
    }

    func testClineSQLiteReaderHandlesPIDLivenessAndSources() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000.0)
        let cutoff = now.addingTimeInterval(-600)

        let dbURL = try createDatabase(named: "cline-sessions.db", statements: [
            "CREATE TABLE sessions (id TEXT PRIMARY KEY, status TEXT, updated_at INTEGER, pid INTEGER, source TEXT, cwd TEXT, is_subagent INTEGER);",
            "INSERT INTO sessions VALUES ('cl-live', 'running', \(nowMs), 7001, 'vscode', '/Users/gray/app', 0);",
            "INSERT INTO sessions VALUES ('cl-crashed', 'running', \(nowMs - 1000), 7999, 'cli', '/Users/gray/app', 0);",
            "INSERT INTO sessions VALUES ('cl-sub', 'running', \(nowMs), 7001, 'subagent', '/Users/gray/app', 1);",
            "INSERT INTO sessions VALUES ('cl-done', 'completed', \(nowMs - 2000), 7002, 'cli', '/Users/gray/app', 0);",
            "INSERT INTO sessions VALUES ('cl-cancel', 'cancelled', \(nowMs - 3000), 7003, 'desktop', '/Users/gray/app', 0);",
        ])

        let obs = ClineSQLiteReader.readObservations(
            dbURL: dbURL,
            since: cutoff,
            now: now,
            pidAlive: { $0 == 7001 }
        )
        let byID = Dictionary(uniqueKeysWithValues: obs.map { ($0.event.key.nativeSessionID, $0) })

        XCTAssertNil(byID["cl-crashed"])
        XCTAssertNil(byID["cl-sub"])
        XCTAssertEqual(byID["cl-live"]?.event.kind, .turnStarted)
        XCTAssertEqual(byID["cl-live"]?.event.surface, .ide)
        XCTAssertEqual(byID["cl-done"]?.event.kind, .turnCompleted)
        XCTAssertEqual(byID["cl-cancel"]?.event.kind, .turnFailed(.interrupted))
        XCTAssertEqual(byID["cl-cancel"]?.event.surface, .desktop)
    }

    func testOpenCodeServiceParserStrictLoopbackAndPayloads() throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)

        let validCfgData = Data(#"{"url":"http://127.0.0.1:49374","pid":31337,"password":"secret"}"#.utf8)
        let validCfg = try XCTUnwrap(OpenCodeServiceParser.parseServiceConfig(data: validCfgData))
        XCTAssertEqual(validCfg.url.absoluteString, "http://127.0.0.1:49374")
        XCTAssertEqual(validCfg.pid, 31337)

        let evilCfgData = Data(#"{"url":"https://evil.example:49374","pid":31337,"password":"secret"}"#.utf8)
        XCTAssertNil(OpenCodeServiceParser.parseServiceConfig(data: evilCfgData))

        let lanCfgData = Data(#"{"url":"http://192.168.1.5:49374","pid":31337,"password":"secret"}"#.utf8)
        XCTAssertNil(OpenCodeServiceParser.parseServiceConfig(data: lanCfgData))

        let approvals = OpenCodeServiceParser.parsePendingApprovalEvents(
            data: Data(#"[{"sessionID":"oc-s1","tool":"bash"}]"#.utf8),
            now: now
        )
        XCTAssertEqual(approvals.count, 1)
        XCTAssertEqual(approvals[0].key, CanonicalSessionKey(tool: .opencode, nativeSessionID: "oc-s1"))
        XCTAssertEqual(approvals[0].kind, .waitingApproval(.shell))

        let forms = OpenCodeServiceParser.parsePendingFormEvents(
            data: Data(#"{"forms":[{"sessionId":"oc-s2"}]}"#.utf8),
            now: now
        )
        XCTAssertEqual(forms.count, 1)
        XCTAssertEqual(forms[0].kind, .waitingInput)

        let activeIDs = OpenCodeServiceParser.parseActiveSessionIDs(
            data: Data(#"{"sessions":[{"id":"oc-s1"},"oc-s3"]}"#.utf8)
        )
        XCTAssertEqual(activeIDs, Set(["oc-s1", "oc-s3"]))
    }
}
