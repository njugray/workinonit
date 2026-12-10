import Foundation

public struct AgentStatusSnapshot: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let revision: UInt64
    public let updatedAt: Date
    public let privacyLevel: PrivacyLevel
    public let summary: StatusSummary
    public let sources: CollectorSourcesStatus
    public let sessions: [AgentSessionSnapshot]
    public let voyage: VoyageSnapshot
    public let liveProcessTools: [AgentToolKind]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        revision: UInt64,
        updatedAt: Date,
        privacyLevel: PrivacyLevel,
        summary: StatusSummary,
        sources: CollectorSourcesStatus,
        sessions: [AgentSessionSnapshot],
        voyage: VoyageSnapshot = .empty,
        liveProcessTools: [AgentToolKind] = []
    ) {
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.updatedAt = updatedAt
        self.privacyLevel = privacyLevel
        self.summary = summary
        self.sources = sources
        self.sessions = sessions
        self.voyage = voyage
        self.liveProcessTools = liveProcessTools
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case revision
        case updatedAt
        case privacyLevel
        case summary
        case sources
        case sessions
        case voyage
        case liveProcessTools
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.revision = try container.decode(UInt64.self, forKey: .revision)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.privacyLevel = try container.decode(PrivacyLevel.self, forKey: .privacyLevel)
        self.summary = try container.decode(StatusSummary.self, forKey: .summary)
        self.sources = try container.decode(CollectorSourcesStatus.self, forKey: .sources)
        self.sessions = try container.decode([AgentSessionSnapshot].self, forKey: .sessions)
        self.voyage = try container.decodeIfPresent(VoyageSnapshot.self, forKey: .voyage) ?? .empty
        self.liveProcessTools = try container.decodeIfPresent([AgentToolKind].self, forKey: .liveProcessTools) ?? []
    }

    public static func empty(
        revision: UInt64 = 0,
        at date: Date = .now,
        privacyLevel: PrivacyLevel = .strict,
        sources: CollectorSourcesStatus = CollectorSourcesStatus(hasConfiguredSource: false, items: []),
        voyage: VoyageSnapshot = .empty,
        liveProcessTools: [AgentToolKind] = []
    ) -> AgentStatusSnapshot {
        let overall: OverallStatus = (sources.hasConfiguredSource || !liveProcessTools.isEmpty) ? .idle : .noSource
        return AgentStatusSnapshot(
            revision: revision,
            updatedAt: date,
            privacyLevel: privacyLevel,
            summary: StatusSummary(
                overallState: overall,
                needsAttention: false,
                intensity: 0.0,
                activeCount: 0,
                counts: .zero,
                activeTools: []
            ),
            sources: sources,
            sessions: [],
            voyage: voyage,
            liveProcessTools: liveProcessTools
        )
    }
}

public enum PrivacyLevel: String, Codable, Sendable, Equatable {
    /// Default for screensaver: hides projectLabel and keeps only coarse signals.
    case strict
    /// Opt-in: includes sanitized basename-only projectLabel (max 32 chars).
    case workspace
}

public enum OverallStatus: String, Codable, Sendable, Equatable {
    case noSource = "no_source"
    case idle
    case completed
    case working
    case waiting
    case error
}

public struct StateCounts: Codable, Sendable, Equatable {
    public let working: Int
    public let waiting: Int
    public let completed: Int
    public let error: Int
    public let idle: Int

    public static let zero = StateCounts(working: 0, waiting: 0, completed: 0, error: 0, idle: 0)

    public init(working: Int, waiting: Int, completed: Int, error: Int, idle: Int) {
        self.working = working
        self.waiting = waiting
        self.completed = completed
        self.error = error
        self.idle = idle
    }
}

public struct StatusSummary: Codable, Sendable, Equatable {
    public let overallState: OverallStatus
    public let needsAttention: Bool
    /// Normalized 0.0...1.0 ambient activity intensity.
    public let intensity: Double
    /// working + waiting
    public let activeCount: Int
    public let counts: StateCounts
    public let activeTools: [AgentToolKind]

    public init(
        overallState: OverallStatus,
        needsAttention: Bool,
        intensity: Double,
        activeCount: Int,
        counts: StateCounts,
        activeTools: [AgentToolKind]
    ) {
        self.overallState = overallState
        self.needsAttention = needsAttention
        self.intensity = intensity
        self.activeCount = activeCount
        self.counts = counts
        self.activeTools = activeTools
    }
}

public enum AgentToolKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case claude
    case codex
    case antigravity
    case cursor
    case gemini
    case windsurf
    case opencode
    case copilot
    case qwen
    case kimi
    case kilocode
    case mimocode
    case zcode
    case cline
    case minimax
    case pi
    case omp
    case goose
    case kiro
    case droid
    case muse
    case grok
    case trae
    case qoder
    case codebuddy
    case continuecli
    case devin
    case crush
    case vibe
    case auggie
    case rovodev
    case hermes
    case codebuff
    case openclaude
    case reasonix
    case primeagent
    case jcode
    case ante
    case autohand
    case commandcode
    case openclaw
    case custom

    public var defaultDisplayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .cursor: "Cursor"
        case .gemini: "Gemini CLI"
        case .windsurf: "Windsurf"
        case .opencode: "OpenCode"
        case .copilot: "Copilot CLI"
        case .qwen: "Qwen Code"
        case .kimi: "Kimi Code"
        case .kilocode: "Kilo Code"
        case .mimocode: "MiMo Code"
        case .zcode: "ZCode"
        case .cline: "Cline"
        case .minimax: "MiniMax Code"
        case .pi: "Pi"
        case .omp: "Oh My Pi"
        case .goose: "Goose"
        case .kiro: "Kiro CLI"
        case .droid: "Factory Droid"
        case .muse: "Muse Code"
        case .grok: "Grok Build"
        case .trae: "TRAE CLI"
        case .qoder: "Qoder CLI"
        case .codebuddy: "CodeBuddy"
        case .continuecli: "Continue CLI"
        case .devin: "Devin CLI"
        case .crush: "Crush"
        case .vibe: "Mistral Vibe"
        case .auggie: "Auggie"
        case .rovodev: "Rovo Dev"
        case .hermes: "Hermes"
        case .codebuff: "Codebuff"
        case .openclaude: "OpenClaude"
        case .reasonix: "Reasonix"
        case .primeagent: "Prime Agent"
        case .jcode: "Jcode"
        case .ante: "Ante"
        case .autohand: "Autohand"
        case .commandcode: "Command Code"
        case .openclaw: "OpenClaw"
        case .custom: "Agent"
        }
    }
}

public enum AgentSurface: String, Codable, Sendable, Equatable {
    case cli
    case desktop
    case ide
    case unknown
}

public enum AgentSessionState: String, Codable, Sendable, Equatable {
    case working
    case waiting
    case completed
    case error
    case idle

    /// Deterministic sort priority so entity slots remain stable across updates.
    public var sortRank: Int {
        switch self {
        case .waiting: 0
        case .error: 1
        case .working: 2
        case .completed: 3
        case .idle: 4
        }
    }
}

public enum AgentActivityPhase: String, Codable, Sendable, Equatable {
    case thinking
    case toolUse = "tool_use"
    case compacting
    case subagentWorking = "subagent_working"
    case waitingApproval = "waiting_approval"
    case waitingInput = "waiting_input"
    case turnCompleted = "turn_completed"
    case interrupted
    case rateLimited = "rate_limited"
    case failed
    case none
}

public enum ToolCategory: String, Codable, Sendable, Equatable {
    case shell
    case edit
    case read
    case search
    case mcp
    case browser
    case subagent
    case other
}

public enum SignalOrigin: String, Codable, Sendable, Equatable {
    case passive
    case hook
    case hybrid
    case manual
}

public struct AgentSessionSnapshot: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let tool: AgentToolKind
    public let surface: AgentSurface
    public let displayName: String
    public let state: AgentSessionState
    public let activity: AgentActivityPhase
    public let toolCategory: ToolCategory?
    public let projectLabel: String?
    public let subagentCount: Int
    public let startedAt: Date
    public let stateChangedAt: Date
    public let updatedAt: Date
    public let expiresAt: Date?
    public let signalOrigin: SignalOrigin

    public init(
        id: String,
        tool: AgentToolKind,
        surface: AgentSurface,
        displayName: String,
        state: AgentSessionState,
        activity: AgentActivityPhase,
        toolCategory: ToolCategory?,
        projectLabel: String?,
        subagentCount: Int,
        startedAt: Date,
        stateChangedAt: Date,
        updatedAt: Date,
        expiresAt: Date?,
        signalOrigin: SignalOrigin
    ) {
        self.id = id
        self.tool = tool
        self.surface = surface
        self.displayName = displayName
        self.state = state
        self.activity = activity
        self.toolCategory = toolCategory
        self.projectLabel = projectLabel
        self.subagentCount = subagentCount
        self.startedAt = startedAt
        self.stateChangedAt = stateChangedAt
        self.updatedAt = updatedAt
        self.expiresAt = expiresAt
        self.signalOrigin = signalOrigin
    }
}

public enum SourceHealthStatus: String, Codable, Sendable, Equatable {
    case connected
    case passiveOnly = "passive_only"
    case needsTrust = "needs_trust"
    case notConfigured = "not_configured"
    case error
}

public enum CollectorMode: String, Codable, Sendable, Equatable {
    case passive
    case hook
    case hybrid
    case none
}

public struct CollectorSourceItem: Codable, Sendable, Equatable {
    public let tool: AgentToolKind
    public let displayName: String
    public let status: SourceHealthStatus
    public let mode: CollectorMode

    public init(tool: AgentToolKind, displayName: String, status: SourceHealthStatus, mode: CollectorMode) {
        self.tool = tool
        self.displayName = displayName
        self.status = status
        self.mode = mode
    }
}

public struct CollectorSourcesStatus: Codable, Sendable, Equatable {
    public let hasConfiguredSource: Bool
    public let items: [CollectorSourceItem]

    public init(hasConfiguredSource: Bool, items: [CollectorSourceItem]) {
        self.hasConfiguredSource = hasConfiguredSource
        self.items = items
    }
}

/// Pre-encoded JSON payload ready for zero-copy broadcast to multiple WKWebView instances.
public struct EncodedStatusPayload: Sendable, Equatable {
    public let revision: UInt64
    public let overallState: OverallStatus
    public let jsonData: Data
    public let jsonString: String

    public static func encode(_ snapshot: AgentStatusSnapshot) throws -> EncodedStatusPayload {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        let data = try encoder.encode(snapshot)
        guard let jsonString = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return EncodedStatusPayload(
            revision: snapshot.revision,
            overallState: snapshot.summary.overallState,
            jsonData: data,
            jsonString: jsonString
        )
    }

    public static func empty(at date: Date = .now) -> EncodedStatusPayload {
        let snapshot = AgentStatusSnapshot.empty(revision: 0, at: date)
        // Encoding an empty static snapshot with valid UTF-8 cannot fail.
        return try! encode(snapshot)
    }
}
