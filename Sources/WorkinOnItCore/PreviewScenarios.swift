import Foundation

/// Built-in status snapshot presets for in-app Developer Preview verification.
public enum PreviewScenario: String, CaseIterable, Sendable {
    case noSource = "no_source"
    case idle
    case workingSingle = "working_single"
    case workingMulti = "working_multi"
    case waiting
    case completed
    case error

    public var title: String {
        switch self {
        case .noSource: "Sim: No Source"
        case .idle: "Sim: Idle"
        case .workingSingle: "Sim: Working (1 Agent)"
        case .workingMulti: "Sim: Working (3 Agents)"
        case .waiting: "Sim: Waiting for Input"
        case .completed: "Sim: Completed"
        case .error: "Sim: Error"
        }
    }

    public func makeSnapshot(revision: UInt64, now: Date = .now) -> AgentStatusSnapshot {
        let passiveSources = CollectorSourcesStatus(
            hasConfiguredSource: self != .noSource,
            items: self == .noSource ? [] : [
                CollectorSourceItem(tool: .claude, displayName: "Claude Code", status: .passiveOnly, mode: .passive),
                CollectorSourceItem(tool: .codex, displayName: "Codex", status: .passiveOnly, mode: .passive),
                CollectorSourceItem(tool: .antigravity, displayName: "Antigravity", status: .passiveOnly, mode: .passive),
                CollectorSourceItem(tool: .gemini, displayName: "Gemini CLI", status: .passiveOnly, mode: .passive),
                CollectorSourceItem(tool: .opencode, displayName: "OpenCode", status: .passiveOnly, mode: .passive),
            ]
        )

        var tracker = SessionTracker(
            privacyLevel: .strict,
            sources: passiveSources,
            saltKeyData: Data("workinonit-preview-deterministic".utf8)
        )

        let claudeKey = CanonicalSessionKey(tool: .claude, nativeSessionID: "preview-claude-1")
        let codexKey = CanonicalSessionKey(tool: .codex, nativeSessionID: "preview-codex-1")
        let agyKey = CanonicalSessionKey(tool: .antigravity, nativeSessionID: "preview-agy-1")

        switch self {
        case .noSource, .idle:
            break
        case .workingSingle:
            tracker.ingest(RawAgentEvent(
                key: claudeKey, surface: .cli, kind: .toolStarted(.edit),
                subagentCount: 1, timestamp: now.addingTimeInterval(-35), hasLiveProcessHandle: true
            ))
        case .workingMulti:
            tracker.ingest(RawAgentEvent(
                key: claudeKey, surface: .cli, kind: .toolStarted(.edit),
                subagentCount: 2, timestamp: now.addingTimeInterval(-90), hasLiveProcessHandle: true
            ))
            tracker.ingest(RawAgentEvent(
                key: codexKey, surface: .desktop, kind: .toolStarted(.shell),
                timestamp: now.addingTimeInterval(-45), hasLiveProcessHandle: true
            ))
            tracker.ingest(RawAgentEvent(
                key: agyKey, surface: .cli, kind: .turnStarted,
                subagentCount: 1, timestamp: now.addingTimeInterval(-15), hasLiveProcessHandle: true
            ))
        case .waiting:
            tracker.ingest(RawAgentEvent(
                key: codexKey, surface: .desktop, kind: .waitingInput,
                timestamp: now.addingTimeInterval(-20), hasLiveProcessHandle: true
            ))
            tracker.ingest(RawAgentEvent(
                key: claudeKey, surface: .cli, kind: .toolStarted(.edit),
                timestamp: now.addingTimeInterval(-50), hasLiveProcessHandle: true
            ))
        case .completed:
            tracker.ingest(RawAgentEvent(
                key: claudeKey, surface: .cli, kind: .turnCompleted,
                timestamp: now.addingTimeInterval(-15), hasLiveProcessHandle: true
            ))
            tracker.ingest(RawAgentEvent(
                key: codexKey, surface: .desktop, kind: .turnCompleted,
                timestamp: now.addingTimeInterval(-8), hasLiveProcessHandle: true
            ))
        case .error:
            tracker.ingest(RawAgentEvent(
                key: codexKey, surface: .cli, kind: .turnFailed(.failed),
                timestamp: now.addingTimeInterval(-10), hasLiveProcessHandle: true
            ))
        }

        if self != .noSource {
            tracker.setVoyage(VoyageSnapshot(ships: [
                VoyageShipSnapshot(tool: .codex, totalTokens: 142_850_000, lastBurnAt: now.addingTimeInterval(-12)),
                VoyageShipSnapshot(tool: .claude, totalTokens: 38_420_000, lastBurnAt: now.addingTimeInterval(-35)),
                VoyageShipSnapshot(tool: .antigravity, totalTokens: 1_260_000, lastBurnAt: now.addingTimeInterval(-180)),
                VoyageShipSnapshot(tool: .gemini, totalTokens: 415_000, lastBurnAt: now.addingTimeInterval(-900)),
                VoyageShipSnapshot(tool: .opencode, totalTokens: 185_000, lastBurnAt: now.addingTimeInterval(-1800)),
            ]))
        }

        let built = tracker.snapshot(now: now)
        return AgentStatusSnapshot(
            schemaVersion: built.schemaVersion,
            revision: revision,
            updatedAt: now,
            privacyLevel: built.privacyLevel,
            summary: built.summary,
            sources: built.sources,
            sessions: built.sessions,
            voyage: built.voyage
        )
    }
}
