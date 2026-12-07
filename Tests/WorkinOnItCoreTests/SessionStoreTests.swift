import Foundation
import XCTest
@testable import WorkinOnItCore

final class SessionStoreTests: XCTestCase {
    func testNoSourceVsIdleAndOverallPriority() throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var tracker = SessionTracker(saltKeyData: Data("test-salt-key-32-bytes-0123456789".utf8))

        // No sources configured -> no_source
        XCTAssertEqual(tracker.snapshot(now: t0).summary.overallState, .noSource)

        // Sources discovered -> idle
        tracker.setSources(CollectorSourcesStatus(
            hasConfiguredSource: true,
            items: [
                CollectorSourceItem(tool: .claude, displayName: "Claude Code", status: .passiveOnly, mode: .passive),
                CollectorSourceItem(tool: .codex, displayName: "Codex", status: .passiveOnly, mode: .passive),
            ]
        ))
        XCTAssertEqual(tracker.snapshot(now: t0).summary.overallState, .idle)

        // Claude starts working
        let claudeKey = CanonicalSessionKey(tool: .claude, nativeSessionID: "sess-1")
        tracker.ingest(RawAgentEvent(
            key: claudeKey,
            surface: .cli,
            kind: .toolStarted(.edit),
            projectPath: "/Users/alice/secret-client/workinonit",
            timestamp: t0,
            hasLiveProcessHandle: true
        ))
        let workingSnap = tracker.snapshot(now: t0)
        XCTAssertEqual(workingSnap.summary.overallState, .working)
        XCTAssertEqual(workingSnap.summary.counts.working, 1)
        XCTAssertFalse(workingSnap.summary.needsAttention)
        // Strict privacy hides projectLabel and hashes session ID
        XCTAssertNil(workingSnap.sessions[0].projectLabel)
        XCTAssertTrue(workingSnap.sessions[0].id.hasPrefix("s_"))
        XCTAssertFalse(workingSnap.sessions[0].id.contains("sess-1"))

        // Codex enters waiting -> waiting takes precedence over working
        let codexKey = CanonicalSessionKey(tool: .codex, nativeSessionID: "thread-2")
        tracker.ingest(RawAgentEvent(
            key: codexKey,
            surface: .desktop,
            kind: .waitingInput,
            timestamp: t0.addingTimeInterval(5),
            hasLiveProcessHandle: true
        ))
        let waitingSnap = tracker.snapshot(now: t0.addingTimeInterval(5))
        XCTAssertEqual(waitingSnap.summary.overallState, .waiting)
        XCTAssertTrue(waitingSnap.summary.needsAttention)
        XCTAssertEqual(waitingSnap.summary.activeCount, 2)
        // Deterministic ordering: waiting before working
        XCTAssertEqual(waitingSnap.sessions.map(\.tool), [.codex, .claude])

        // Claude finishes -> completed does NOT overwrite Codex waiting
        tracker.ingest(RawAgentEvent(
            key: claudeKey,
            surface: .cli,
            kind: .turnCompleted,
            timestamp: t0.addingTimeInterval(10),
            hasLiveProcessHandle: true
        ))
        let mixedSnap = tracker.snapshot(now: t0.addingTimeInterval(10))
        XCTAssertEqual(mixedSnap.summary.overallState, .waiting)
        XCTAssertEqual(mixedSnap.summary.counts.completed, 1)

        // Encoded JSON round-trips cleanly
        let encoded = try EncodedStatusPayload.encode(mixedSnap)
        XCTAssertTrue(encoded.jsonString.contains("\"schemaVersion\":1"))
        XCTAssertTrue(encoded.jsonString.contains("\"overallState\":\"waiting\""))
    }

    func testWorkspacePrivacySanitization() {
        XCTAssertNil(SessionTracker.sanitizeProjectLabel("/Users/alice/workinonit", privacyLevel: .strict))
        XCTAssertEqual(
            SessionTracker.sanitizeProjectLabel("/Users/alice/workinonit", privacyLevel: .workspace),
            "workinonit"
        )
        XCTAssertNil(SessionTracker.sanitizeProjectLabel("/Users/alice/.git", privacyLevel: .workspace))
        let longName = "/tmp/" + String(repeating: "a", count: 50)
        XCTAssertEqual(
            SessionTracker.sanitizeProjectLabel(longName, privacyLevel: .workspace)?.count,
            32
        )
    }

    func testReconcileLiveHandlesOnlyDemotesAndSweepExpiresStaleSessions() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var tracker = SessionTracker(
            sources: CollectorSourcesStatus(hasConfiguredSource: true, items: [])
        )
        let key = CanonicalSessionKey(tool: .antigravity, nativeSessionID: "conv-99")
        tracker.ingest(RawAgentEvent(
            key: key,
            surface: .cli,
            kind: .toolStarted(.shell),
            timestamp: t0,
            hasLiveProcessHandle: true
        ))
        XCTAssertEqual(tracker.snapshot(now: t0).summary.overallState, .working)

        // Handle disappears -> Watchdog demotes to idle (never promotes)
        tracker.reconcileLiveHandles(liveKeys: [], now: t0.addingTimeInterval(30))
        XCTAssertEqual(tracker.snapshot(now: t0.addingTimeInterval(30)).summary.overallState, .idle)

        // Handle reappears -> Watchdog does NOT promote idle back to working
        tracker.reconcileLiveHandles(liveKeys: [key], now: t0.addingTimeInterval(40))
        XCTAssertEqual(tracker.snapshot(now: t0.addingTimeInterval(40)).summary.overallState, .idle)

        // After idle retention window (15 min), session is pruned from snapshot
        tracker.sweep(now: t0.addingTimeInterval(30 + 16 * 60))
        XCTAssertTrue(tracker.snapshot(now: t0.addingTimeInterval(30 + 16 * 60)).sessions.isEmpty)
    }

    func testPreviewScenariosEncodeCleanly() throws {
        let now = Date(timeIntervalSince1970: 1_765_100_000)
        for (index, scenario) in PreviewScenario.allCases.enumerated() {
            let snapshot = scenario.makeSnapshot(revision: UInt64(index + 1), now: now)
            let payload = try EncodedStatusPayload.encode(snapshot)
            XCTAssertFalse(payload.jsonString.isEmpty)
            XCTAssertEqual(payload.revision, UInt64(index + 1))
        }
    }
}
