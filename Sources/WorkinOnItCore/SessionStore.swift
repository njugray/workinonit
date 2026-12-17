import CryptoKit
import Foundation

public struct CanonicalSessionKey: Hashable, Sendable {
    public let tool: AgentToolKind
    public let nativeSessionID: String

    public init(tool: AgentToolKind, nativeSessionID: String) {
        self.tool = tool
        self.nativeSessionID = nativeSessionID
    }
}

public enum RawEventKind: Sendable, Equatable {
    case sessionStarted
    case turnStarted
    case toolStarted(ToolCategory)
    case toolCompleted
    case compacting
    case waitingInput
    case waitingApproval(ToolCategory?)
    case turnCompleted
    case turnFailed(AgentActivityPhase)
    case sessionEnded
}

public struct RawAgentEvent: Sendable, Equatable {
    public let key: CanonicalSessionKey
    public let surface: AgentSurface
    public let kind: RawEventKind
    public let projectPath: String?
    public let subagentCount: Int?
    public let timestamp: Date
    public let signalOrigin: SignalOrigin
    public let hasLiveProcessHandle: Bool?

    public init(
        key: CanonicalSessionKey,
        surface: AgentSurface = .unknown,
        kind: RawEventKind,
        projectPath: String? = nil,
        subagentCount: Int? = nil,
        timestamp: Date,
        signalOrigin: SignalOrigin = .passive,
        hasLiveProcessHandle: Bool? = nil
    ) {
        self.key = key
        self.surface = surface
        self.kind = kind
        self.projectPath = projectPath
        self.subagentCount = subagentCount
        self.timestamp = timestamp
        self.signalOrigin = signalOrigin
        self.hasLiveProcessHandle = hasLiveProcessHandle
    }
}

public struct SessionExpirationPolicy: Sendable, Equatable {
    public let toolUseWithoutHandleTTL: TimeInterval
    public let toolUseWithHandleSafetyCap: TimeInterval
    public let thinkingWithHandleTTL: TimeInterval
    public let thinkingWithoutHandleTTL: TimeInterval
    public let waitingWithoutHandleTTL: TimeInterval
    public let completedDisplayWindow: TimeInterval
    public let errorDisplayWindow: TimeInterval
    public let idleRetentionWindow: TimeInterval
    public let maxSnapshotSessions: Int

    public static let standard = SessionExpirationPolicy(
        toolUseWithoutHandleTTL: 15 * 60,
        toolUseWithHandleSafetyCap: 30 * 60,
        thinkingWithHandleTTL: 5 * 60,
        thinkingWithoutHandleTTL: 3 * 60,
        waitingWithoutHandleTTL: 60 * 60,
        completedDisplayWindow: 5 * 60,
        errorDisplayWindow: 15 * 60,
        idleRetentionWindow: 15 * 60,
        maxSnapshotSessions: 16
    )

    public init(
        toolUseWithoutHandleTTL: TimeInterval,
        toolUseWithHandleSafetyCap: TimeInterval,
        thinkingWithHandleTTL: TimeInterval,
        thinkingWithoutHandleTTL: TimeInterval,
        waitingWithoutHandleTTL: TimeInterval,
        completedDisplayWindow: TimeInterval,
        errorDisplayWindow: TimeInterval,
        idleRetentionWindow: TimeInterval,
        maxSnapshotSessions: Int
    ) {
        self.toolUseWithoutHandleTTL = toolUseWithoutHandleTTL
        self.toolUseWithHandleSafetyCap = toolUseWithHandleSafetyCap
        self.thinkingWithHandleTTL = thinkingWithHandleTTL
        self.thinkingWithoutHandleTTL = thinkingWithoutHandleTTL
        self.waitingWithoutHandleTTL = waitingWithoutHandleTTL
        self.completedDisplayWindow = completedDisplayWindow
        self.errorDisplayWindow = errorDisplayWindow
        self.idleRetentionWindow = idleRetentionWindow
        self.maxSnapshotSessions = maxSnapshotSessions
    }
}

/// Deterministic session state machine & snapshot builder (pure value type for unit testing).
public struct SessionTracker: Sendable {
    private struct Record: Sendable {
        let key: CanonicalSessionKey
        let opaqueID: String
        var surface: AgentSurface
        var state: AgentSessionState
        var activity: AgentActivityPhase
        var toolCategory: ToolCategory?
        var rawProjectPath: String?
        var subagentCount: Int
        var startedAt: Date
        var stateChangedAt: Date
        var updatedAt: Date
        var expiresAt: Date?
        var signalOrigin: SignalOrigin
        var hasLiveProcessHandle: Bool
    }

    private let saltKeyData: Data
    private let policy: SessionExpirationPolicy
    private var records: [CanonicalSessionKey: Record] = [:]
    private var sources: CollectorSourcesStatus
    private var voyageSnapshot: VoyageSnapshot = .empty
    private var liveProcessTools: [AgentToolKind] = []
    private var privacyLevel: PrivacyLevel
    private var revision: UInt64 = 0

    public init(
        privacyLevel: PrivacyLevel = .strict,
        sources: CollectorSourcesStatus = CollectorSourcesStatus(hasConfiguredSource: false, items: []),
        policy: SessionExpirationPolicy = .standard,
        saltKeyData: Data? = nil
    ) {
        self.privacyLevel = privacyLevel
        self.sources = sources
        self.policy = policy
        if let saltKeyData, !saltKeyData.isEmpty {
            self.saltKeyData = saltKeyData
        } else {
            let key = SymmetricKey(size: .bits256)
            self.saltKeyData = key.withUnsafeBytes { Data($0) }
        }
    }

    public mutating func setPrivacyLevel(_ level: PrivacyLevel) {
        guard privacyLevel != level else { return }
        privacyLevel = level
        revision &+= 1
    }

    public mutating func setSources(_ newSources: CollectorSourcesStatus) {
        guard sources != newSources else { return }
        sources = newSources
        revision &+= 1
    }

    public mutating func setVoyage(_ voyage: VoyageSnapshot) {
        guard voyageSnapshot != voyage else { return }
        voyageSnapshot = voyage
        revision &+= 1
    }

    public mutating func setLiveProcessTools(_ tools: [AgentToolKind]) {
        let normalized = Array(Set(tools)).sorted { $0.rawValue < $1.rawValue }
        guard liveProcessTools != normalized else { return }
        liveProcessTools = normalized
        revision &+= 1
    }

    public mutating func ingest(_ event: RawAgentEvent) {
        let existing = records[event.key]
        if let existing, event.timestamp < existing.updatedAt.addingTimeInterval(-1.0) {
            // Drop stale out-of-order events older than 1s tolerance window
            return
        }

        var record = existing ?? Record(
            key: event.key,
            opaqueID: makeOpaqueID(for: event.key),
            surface: event.surface,
            state: .idle,
            activity: .none,
            toolCategory: nil,
            rawProjectPath: event.projectPath,
            subagentCount: event.subagentCount ?? 0,
            startedAt: event.timestamp,
            stateChangedAt: event.timestamp,
            updatedAt: event.timestamp,
            expiresAt: nil,
            signalOrigin: event.signalOrigin,
            hasLiveProcessHandle: event.hasLiveProcessHandle ?? false
        )

        if event.surface != .unknown { record.surface = event.surface }
        if let path = event.projectPath, !path.isEmpty { record.rawProjectPath = path }
        if let subagents = event.subagentCount { record.subagentCount = max(0, subagents) }
        if let live = event.hasLiveProcessHandle { record.hasLiveProcessHandle = live }
        if record.signalOrigin != event.signalOrigin {
            record.signalOrigin = .hybrid
        }

        let previousState = record.state
        switch event.kind {
        case .sessionStarted:
            // Only initialize to idle if not already actively working/waiting
            if existing == nil || record.state == .completed || record.state == .idle {
                record.state = .idle
                record.activity = .none
                record.toolCategory = nil
            }
        case .turnStarted:
            if record.state != .working {
                record.startedAt = event.timestamp
            }
            record.state = .working
            record.activity = .thinking
            record.toolCategory = nil
        case .toolStarted(let category):
            if record.state != .working {
                record.startedAt = event.timestamp
            }
            record.state = .working
            record.activity = .toolUse
            record.toolCategory = category
        case .toolCompleted:
            if record.state == .waiting || record.state == .working {
                record.state = .working
                record.activity = .thinking
                record.toolCategory = nil
            }
        case .compacting:
            record.state = .working
            record.activity = .compacting
        case .waitingInput:
            record.state = .waiting
            record.activity = .waitingInput
        case .waitingApproval(let category):
            record.state = .waiting
            record.activity = .waitingApproval
            if let category { record.toolCategory = category }
        case .turnCompleted:
            record.state = .completed
            record.activity = .turnCompleted
            record.toolCategory = nil
        case .turnFailed(let phase):
            record.state = .error
            record.activity = phase
            record.toolCategory = nil
        case .sessionEnded:
            if record.state == .completed {
                record.activity = .turnCompleted
            } else {
                records.removeValue(forKey: event.key)
                revision &+= 1
                return
            }
        }

        if record.state != previousState || existing == nil {
            record.stateChangedAt = event.timestamp
        }
        record.updatedAt = max(record.updatedAt, event.timestamp)
        record.expiresAt = computeExpiresAt(for: record)
        records[event.key] = record
        revision &+= 1
    }

    /// Tier 3 watchdog reconciliation: ONLY demotes sessions whose process/handle vanished.
    /// Never promotes an idle session to working based on process existence.
    public mutating func reconcileLiveHandles(liveKeys: Set<CanonicalSessionKey>, now: Date) {
        var changed = false
        for (key, var record) in records {
            let isLive = liveKeys.contains(key)
            if record.hasLiveProcessHandle != isLive {
                record.hasLiveProcessHandle = isLive
                if !isLive, (record.state == .working || record.state == .waiting) {
                    record.state = .idle
                    record.activity = .none
                    record.toolCategory = nil
                    record.stateChangedAt = now
                    record.updatedAt = now
                }
                record.expiresAt = computeExpiresAt(for: record)
                records[key] = record
                changed = true
            }
        }
        if changed { revision &+= 1 }
    }

    /// Expires stale sessions according to policy TTLs.
    public mutating func sweep(now: Date) {
        var changed = false
        for (key, var record) in records {
            guard let expiresAt = record.expiresAt, now >= expiresAt else { continue }
            switch record.state {
            case .working, .waiting, .completed, .error:
                record.state = .idle
                record.activity = .none
                record.toolCategory = nil
                record.stateChangedAt = now
                record.updatedAt = now
                record.expiresAt = computeExpiresAt(for: record)
                records[key] = record
                changed = true
            case .idle:
                records.removeValue(forKey: key)
                changed = true
            }
        }
        if changed { revision &+= 1 }
    }

    public func snapshot(now: Date) -> AgentStatusSnapshot {
        let sorted = records.values.sorted { lhs, rhs in
            if lhs.state.sortRank != rhs.state.sortRank {
                return lhs.state.sortRank < rhs.state.sortRank
            }
            if lhs.startedAt != rhs.startedAt {
                return lhs.startedAt < rhs.startedAt
            }
            return lhs.opaqueID < rhs.opaqueID
        }

        let limited = Array(sorted.prefix(policy.maxSnapshotSessions))
        let sessionSnapshots = limited.map { record in
            AgentSessionSnapshot(
                id: record.opaqueID,
                tool: record.key.tool,
                surface: record.surface,
                displayName: record.key.tool.defaultDisplayName,
                state: record.state,
                activity: record.activity,
                toolCategory: record.toolCategory,
                projectLabel: Self.sanitizeProjectLabel(record.rawProjectPath, privacyLevel: privacyLevel),
                subagentCount: record.subagentCount,
                startedAt: record.startedAt,
                stateChangedAt: record.stateChangedAt,
                updatedAt: record.updatedAt,
                expiresAt: record.expiresAt,
                signalOrigin: record.signalOrigin
            )
        }

        var working = 0
        var waiting = 0
        var completed = 0
        var error = 0
        var idle = 0
        var activeToolSet: Set<AgentToolKind> = []

        for item in sessionSnapshots {
            switch item.state {
            case .working:
                working += 1
                activeToolSet.insert(item.tool)
            case .waiting:
                waiting += 1
                activeToolSet.insert(item.tool)
            case .completed:
                completed += 1
            case .error:
                error += 1
            case .idle:
                idle += 1
            }
        }

        let counts = StateCounts(
            working: working,
            waiting: waiting,
            completed: completed,
            error: error,
            idle: idle
        )

        let overall: OverallStatus
        if waiting > 0 {
            overall = .waiting
        } else if error > 0 {
            overall = .error
        } else if working > 0 {
            overall = .working
        } else if completed > 0 {
            overall = .completed
        } else if sources.hasConfiguredSource || !sessionSnapshots.isEmpty || !liveProcessTools.isEmpty {
            overall = .idle
        } else {
            overall = .noSource
        }

        let activeCount = working + waiting
        let rawIntensity = Double(working) * 0.35 + Double(waiting) * 0.25 + (completed > 0 ? 0.1 : 0.0)
        let intensity = min(1.0, max(0.0, rawIntensity))
        let activeTools = activeToolSet.sorted { $0.rawValue < $1.rawValue }

        let summary = StatusSummary(
            overallState: overall,
            needsAttention: waiting > 0 || error > 0,
            intensity: intensity,
            activeCount: activeCount,
            counts: counts,
            activeTools: activeTools
        )

        return AgentStatusSnapshot(
            revision: revision,
            updatedAt: now,
            privacyLevel: privacyLevel,
            summary: summary,
            sources: sources,
            sessions: sessionSnapshots,
            voyage: voyageSnapshot,
            liveProcessTools: liveProcessTools
        )
    }

    private func computeExpiresAt(for record: Record) -> Date? {
        switch record.state {
        case .working:
            switch record.activity {
            case .toolUse:
                let ttl = record.hasLiveProcessHandle
                    ? policy.toolUseWithHandleSafetyCap
                    : policy.toolUseWithoutHandleTTL
                return record.updatedAt.addingTimeInterval(ttl)
            default:
                let ttl = record.hasLiveProcessHandle
                    ? policy.thinkingWithHandleTTL
                    : policy.thinkingWithoutHandleTTL
                return record.updatedAt.addingTimeInterval(ttl)
            }
        case .waiting:
            return record.hasLiveProcessHandle
                ? nil
                : record.updatedAt.addingTimeInterval(policy.waitingWithoutHandleTTL)
        case .completed:
            return record.stateChangedAt.addingTimeInterval(policy.completedDisplayWindow)
        case .error:
            return record.stateChangedAt.addingTimeInterval(policy.errorDisplayWindow)
        case .idle:
            return record.stateChangedAt.addingTimeInterval(policy.idleRetentionWindow)
        }
    }

    private func makeOpaqueID(for key: CanonicalSessionKey) -> String {
        let symmetricKey = SymmetricKey(data: saltKeyData)
        let message = Data("\(key.tool.rawValue):\(key.nativeSessionID)".utf8)
        let digest = HMAC<SHA256>.authenticationCode(for: message, using: symmetricKey)
        let hex = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        return "s_\(hex)"
    }

    public static func sanitizeProjectLabel(_ rawPath: String?, privacyLevel: PrivacyLevel) -> String? {
        guard privacyLevel == .workspace, let rawPath, !rawPath.isEmpty else { return nil }
        let baseName = URL(fileURLWithPath: rawPath).lastPathComponent
        let cleaned = baseName
            .unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
            .map(String.init)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != "/", cleaned != ".", cleaned != "..", cleaned != ".git" else {
            return nil
        }
        return String(cleaned.prefix(32))
    }
}

/// Concurrency-safe actor wrapper around `SessionTracker` for live macOS collectors.
public actor SessionStoreActor {
    private var tracker: SessionTracker

    public init(
        privacyLevel: PrivacyLevel = .strict,
        sources: CollectorSourcesStatus = CollectorSourcesStatus(hasConfiguredSource: false, items: []),
        policy: SessionExpirationPolicy = .standard
    ) {
        tracker = SessionTracker(privacyLevel: privacyLevel, sources: sources, policy: policy)
    }

    public func setPrivacyLevel(_ level: PrivacyLevel, now: Date = .now) -> AgentStatusSnapshot {
        tracker.setPrivacyLevel(level)
        return tracker.snapshot(now: now)
    }

    public func setSources(_ sources: CollectorSourcesStatus, now: Date = .now) -> AgentStatusSnapshot {
        tracker.setSources(sources)
        return tracker.snapshot(now: now)
    }

    public func setVoyage(_ voyage: VoyageSnapshot, now: Date = .now) -> AgentStatusSnapshot {
        tracker.setVoyage(voyage)
        return tracker.snapshot(now: now)
    }

    public func ingest(_ event: RawAgentEvent, now: Date = .now) -> AgentStatusSnapshot {
        tracker.ingest(event)
        return tracker.snapshot(now: now)
    }

    public func reconcileLiveHandles(_ liveKeys: Set<CanonicalSessionKey>, now: Date = .now) -> AgentStatusSnapshot {
        tracker.reconcileLiveHandles(liveKeys: liveKeys, now: now)
        return tracker.snapshot(now: now)
    }

    public func sweep(now: Date = .now) -> AgentStatusSnapshot {
        tracker.sweep(now: now)
        return tracker.snapshot(now: now)
    }

    public func snapshot(now: Date = .now) -> AgentStatusSnapshot {
        tracker.snapshot(now: now)
    }
}
