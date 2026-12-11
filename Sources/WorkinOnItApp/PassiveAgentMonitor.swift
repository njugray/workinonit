import CoreServices
import Foundation
import WorkinOnItCore

/// Lightweight wrapper around macOS FSEvents running strictly on a private serial queue.
private final class FSEventsWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.njugray.workinonit.fsevents", qos: .utility)
    private let onPaths: @Sendable ([String]) -> Void
    private var stream: FSEventStreamRef?
    private var watchedPaths: [String] = []

    init(onPaths: @escaping @Sendable ([String]) -> Void) {
        self.onPaths = onPaths
    }

    func updateWatchedPaths(_ paths: [String]) {
        let sorted = Array(Set(paths)).sorted()
        queue.sync {
            guard sorted != watchedPaths else { return }
            stopLocked()
            watchedPaths = sorted
            guard !sorted.isEmpty else { return }

            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )
            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            )
            let created = FSEventStreamCreate(
                nil,
                { _, info, numEvents, eventPaths, _, _ in
                    guard let info else { return }
                    let watcher = Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
                    let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
                    var changed: [String] = []
                    changed.reserveCapacity(numEvents)
                    for i in 0..<numEvents {
                        if let raw = CFArrayGetValueAtIndex(cfArray, i) {
                            let str = Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
                            changed.append(str)
                        }
                    }
                    if !changed.isEmpty {
                        watcher.onPaths(changed)
                    }
                },
                &context,
                sorted as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.25,
                flags
            )
            guard let created else { return }
            FSEventStreamSetDispatchQueue(created, queue)
            FSEventStreamStart(created)
            stream = created
        }
    }

    func stop() {
        queue.sync {
            stopLocked()
            watchedPaths = []
        }
    }

    private func stopLocked() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}

/// Zero-touch passive monitor covering Wave 0 + Wave 1 local agents (JSONL, SQLite WAL, and OpenCode loopback service).
/// Never writes to or modifies any external agent configuration or scripts.
actor PassiveAgentMonitor {
    private struct AntigravityRoot: Sendable, Hashable {
        let brain: URL
        let conversations: URL
        let workspaceCache: URL
        let surface: AgentSurface
    }

    private struct MonitoredRoots: Sendable {
        let claudeProjects: URL
        let claudeTeams: URL
        let codexSessions: URL
        let antigravityRoots: [AntigravityRoot]
        let copilotSessions: URL
        let geminiTmpRoots: [URL]
        let qwenProjects: URL
        let qwenActiveSessions: URL
        let kimiCodeSessions: URL
        let kimiLegacySessions: URL
        let cursorProjects: URL
        let opencodeDB: URL
        let opencodeServiceJSON: URL
        let kiloDB: URL
        let mimoDB: URL
        let zcodeDB: URL
        let clineDB: URL
        let minimaxDBs: [URL]
        // Wave 2 + Wave 3 roots
        let piSessions: URL
        let ompSessions: [URL]
        let ompOwners: URL
        let gooseDB: URL
        let kiroSessions: [URL]
        let droidSessions: URL
        let museSessions: URL
        let grokSessions: URL
        let grokActiveSessionsJSON: URL
        let traeSessions: URL
        let qoderProjects: URL
        let qoderCNProjects: URL
        let codebuddyProjects: URL
        let continueSessions: URL
        let devinDB: URL
        let devinSessions: URL
        let crushProjectsJSON: URL
        let crushExplicitDB: URL?
        let vibeUnifiedSessions: URL
        let auggieSessions: URL
        let rovodevSessions: URL
        let hermesDB: URL
        let hermesActiveSessionsJSON: URL
        let codebuffProjects: URL
        let openclaudeProjects: URL
        let openclaudeSessions: URL
        let reasonixProjects: URL
        let primeDaemonWorkers: URL
        let primeSessions: URL
        let jcodeActivePIDs: URL
        let jcodeStreamingPIDs: URL
        let jcodeSessions: URL
        let anteSessions: URL
        let autohandActiveAgents: URL
        let autohandSessions: URL
        let commandcodeStatusDir: URL
        let commandcodeProjects: URL
        let openclawStateDB: URL
        let openclawAgentsDir: URL

        static func defaultRoots(environment: [String: String] = ProcessInfo.processInfo.environment) -> MonitoredRoots {
            let home = FileManager.default.homeDirectoryForCurrentUser

            let xdgData: URL = envURL("XDG_DATA_HOME", env: environment)
                ?? home.appendingPathComponent(".local/share", isDirectory: true)
            let xdgState: URL = envURL("XDG_STATE_HOME", env: environment)
                ?? home.appendingPathComponent(".local/state", isDirectory: true)

            let claudeBase = envURL("CLAUDE_CONFIG_DIR", env: environment)
                ?? home.appendingPathComponent(".claude", isDirectory: true)
            let codexBase = envURL("CODEX_HOME", env: environment)
                ?? home.appendingPathComponent(".codex", isDirectory: true)

            let agyBase = envURL("ANTIGRAVITY_GEMINI_DIR", env: environment)
                ?? home.appendingPathComponent(".gemini", isDirectory: true)
            let agyEntries: [(String, AgentSurface)] = [
                ("antigravity-cli", .cli),
                ("jetski", .cli),
                ("antigravity", .desktop),
                ("antigravity-ide", .ide),
            ]
            let antigravityRoots = agyEntries.map { folder, surface in
                let root = agyBase.appendingPathComponent(folder, isDirectory: true)
                return AntigravityRoot(
                    brain: root.appendingPathComponent("brain", isDirectory: true),
                    conversations: root.appendingPathComponent("conversations", isDirectory: true),
                    workspaceCache: root.appendingPathComponent("cache/last_conversations.json"),
                    surface: surface
                )
            }

            let copilotBase = envURL("COPILOT_HOME", env: environment)
                ?? home.appendingPathComponent(".copilot", isDirectory: true)

            let geminiBaseRoot = (envURL("GEMINI_CLI_HOME", env: environment) ?? home)
                .appendingPathComponent(".gemini/tmp", isDirectory: true)
            let geminiSandboxRoot = home.appendingPathComponent(".cache/.gemini/tmp", isDirectory: true)
            var geminiTmpRoots: [URL] = [geminiBaseRoot]
            if geminiSandboxRoot.standardizedFileURL.path != geminiBaseRoot.standardizedFileURL.path {
                geminiTmpRoots.append(geminiSandboxRoot)
            }

            let qwenBase = envURL("QWEN_HOME", env: environment)
                ?? home.appendingPathComponent(".qwen", isDirectory: true)
            let qwenRuntimeBase = envURL("QWEN_RUNTIME_DIR", env: environment) ?? qwenBase

            let kimiCodeBase = envURL("KIMI_CODE_HOME", env: environment)
                ?? home.appendingPathComponent(".kimi-code", isDirectory: true)
            let kimiLegacyBase = envURL("KIMI_SHARE_DIR", env: environment)
                ?? home.appendingPathComponent(".kimi", isDirectory: true)

            let cursorBase = envURL("CURSOR_DATA_DIR", env: environment)
                ?? home.appendingPathComponent(".cursor", isDirectory: true)

            let opencodeDataDir = xdgData.appendingPathComponent("opencode", isDirectory: true)
            let opencodeDB = resolveDBPath(
                override: environment["OPENCODE_DB"],
                defaultDir: opencodeDataDir,
                defaultFilename: "opencode.db"
            )
            let opencodeServiceJSON = xdgState.appendingPathComponent("opencode/service.json")

            let kiloDataDir = xdgData.appendingPathComponent("kilo", isDirectory: true)
            let kiloDB = resolveDBPath(
                override: environment["KILO_DB"],
                defaultDir: kiloDataDir,
                defaultFilename: "kilo.db"
            )

            let mimoDataDir = envURL("MIMOCODE_HOME", env: environment)?
                .appendingPathComponent("data", isDirectory: true)
                ?? xdgData.appendingPathComponent("mimocode", isDirectory: true)
            let mimoDB = resolveDBPath(
                override: environment["MIMOCODE_DB"],
                defaultDir: mimoDataDir,
                defaultFilename: "mimocode.db"
            )

            let zcodeDB: URL
            if let explicit = nonEmpty("ZCODE_SESSION_DB_PATH", env: environment) ?? nonEmpty("ZCODE_SESSION_DB", env: environment) {
                zcodeDB = URL(fileURLWithPath: expandTilde(explicit, home: home))
            } else if let storageDir = envURL("ZCODE_STORAGE_DIR", env: environment) {
                zcodeDB = storageDir.appendingPathComponent("db/db.sqlite")
            } else {
                zcodeDB = home.appendingPathComponent(".zcode/cli/db/db.sqlite")
            }

            let clineDB: URL
            if let dbDir = envURL("CLINE_DB_DATA_DIR", env: environment) {
                clineDB = dbDir.appendingPathComponent("sessions.db")
            } else if let dataDir = envURL("CLINE_DATA_DIR", env: environment) {
                clineDB = dataDir.appendingPathComponent("db/sessions.db")
            } else if let clineDir = envURL("CLINE_DIR", env: environment) {
                clineDB = clineDir.appendingPathComponent("data/db/sessions.db")
            } else {
                clineDB = home.appendingPathComponent(".cline/data/db/sessions.db")
            }

            let minimaxPrimaryBase: URL
            let hasExplicitMiniMaxDir: Bool
            if let explicit = envURL("MINIMAX_DATA_DIR", env: environment) ?? envURL("MAVIS_DATA_DIR", env: environment) {
                minimaxPrimaryBase = explicit
                hasExplicitMiniMaxDir = true
            } else if let profile = nonEmpty("MINIMAX_PROFILE", env: environment),
                      profile.lowercased() != "default" {
                minimaxPrimaryBase = home.appendingPathComponent(".minimax-\(profile)", isDirectory: true)
                hasExplicitMiniMaxDir = false
            } else {
                minimaxPrimaryBase = home.appendingPathComponent(".minimax", isDirectory: true)
                hasExplicitMiniMaxDir = false
            }

            var minimaxCandidateBases: [URL] = [minimaxPrimaryBase]
            if !hasExplicitMiniMaxDir {
                let legacyMavisBase = home.appendingPathComponent(".mavis", isDirectory: true)
                if legacyMavisBase.resolvingSymlinksInPath().standardizedFileURL.path
                    != minimaxPrimaryBase.resolvingSymlinksInPath().standardizedFileURL.path {
                    minimaxCandidateBases.append(legacyMavisBase)
                }
            }

            var minimaxDBs: [URL] = []
            var seenMiniMaxPaths: Set<String> = []
            for base in minimaxCandidateBases {
                for rel in ["v2/sqlite/runtime-state.sqlite", "v2/chats/local-runtime.sqlite"] {
                    let candidate = base.appendingPathComponent(rel)
                    let key = candidate.resolvingSymlinksInPath().standardizedFileURL.path
                    if seenMiniMaxPaths.insert(key).inserted {
                        minimaxDBs.append(candidate)
                    }
                }
            }

            // Wave 2 + Wave 3 paths
            let piSessions = envURL("PI_CODING_AGENT_SESSION_DIR", env: environment)
                ?? (envURL("PI_CODING_AGENT_DIR", env: environment) ?? home.appendingPathComponent(".pi/agent", isDirectory: true))
                    .appendingPathComponent("sessions", isDirectory: true)

            let ompPrimary = envURL("OMP_SESSION_DIR", env: environment)
                ?? home.appendingPathComponent(".omp/agent/sessions", isDirectory: true)
            let ompXDG = xdgData.appendingPathComponent("omp/sessions", isDirectory: true)
            let ompSessions = deduplicatedURLs([ompPrimary, ompXDG])
            let ompOwners = home.appendingPathComponent(".omp/run/session-owners", isDirectory: true)

            let gooseDB: URL
            if let gooseRoot = envURL("GOOSE_PATH_ROOT", env: environment) {
                gooseDB = gooseRoot.appendingPathComponent("data/sessions/sessions.db")
            } else {
                gooseDB = xdgData.appendingPathComponent("goose/sessions/sessions.db")
            }

            let kiroDefault = home.appendingPathComponent(".kiro/sessions", isDirectory: true)
            let kiroEnv = envURL("KIRO_HOME", env: environment)?.appendingPathComponent("sessions", isDirectory: true)
            let kiroSessions = deduplicatedURLs([kiroDefault, kiroEnv].compactMap { $0 })

            let droidBase = envURL("FACTORY_HOME_OVERRIDE", env: environment) ?? home
            let droidSessions = droidBase.appendingPathComponent(".factory/sessions", isDirectory: true)

            let museSessions = xdgData.appendingPathComponent("muse/sessions", isDirectory: true)

            let grokBase = envURL("GROK_HOME", env: environment) ?? home.appendingPathComponent(".grok", isDirectory: true)
            let grokSessions = grokBase.appendingPathComponent("sessions", isDirectory: true)
            let grokActiveSessionsJSON = grokBase.appendingPathComponent("active_sessions.json")

            let traeBase = envURL("TRAECLI_HOME", env: environment)
                ?? envURL("TRAE_HOME", env: environment)
                ?? home.appendingPathComponent(".trae/cli", isDirectory: true)
            let traeSessions = traeBase.appendingPathComponent("sessions", isDirectory: true)

            let qoderBase = envURL("QODER_HOME", env: environment) ?? home.appendingPathComponent(".qoder", isDirectory: true)
            let qoderCNBase = envURL("QODER_CN_HOME", env: environment) ?? home.appendingPathComponent(".qoder-cn", isDirectory: true)
            let codebuddyBase = envURL("CODEBUDDY_CONFIG_DIR", env: environment) ?? home.appendingPathComponent(".codebuddy", isDirectory: true)
            let continueBase = envURL("CONTINUE_GLOBAL_DIR", env: environment) ?? home.appendingPathComponent(".continue", isDirectory: true)

            let devinBase = envURL("DEVIN_SESSIONS_DIR", env: environment) ?? xdgData.appendingPathComponent("devin/cli", isDirectory: true)
            let crushGlobal = envURL("CRUSH_GLOBAL_DATA", env: environment) ?? xdgData.appendingPathComponent("crush", isDirectory: true)
            let crushExplicitDB = nonEmpty("CRUSH_DB", env: environment).map { URL(fileURLWithPath: expandTilde($0, home: home)) }

            let vibeBase = envURL("VIBE_HOME", env: environment) ?? home.appendingPathComponent(".vibe", isDirectory: true)
            let auggieBase = envURL("AUGMENT_HOME", env: environment) ?? home.appendingPathComponent(".augment", isDirectory: true)
            let rovodevBase = envURL("ROVODEV_HOME", env: environment) ?? home.appendingPathComponent(".rovodev", isDirectory: true)
            let hermesBase = envURL("HERMES_HOME", env: environment) ?? home.appendingPathComponent(".hermes", isDirectory: true)
            let codebuffBase = envURL("MANICODE_HOME", env: environment) ?? home.appendingPathComponent(".config/manicode", isDirectory: true)
            let openclaudeBase = envURL("OPENCLAUDE_CONFIG_DIR", env: environment) ?? home.appendingPathComponent(".openclaude", isDirectory: true)
            let reasonixBase = envURL("REASONIX_HOME", env: environment) ?? home.appendingPathComponent(".reasonix", isDirectory: true)
            let primeBase = envURL("PRIME_AGENT_CODING_AGENT_DIR", env: environment) ?? home.appendingPathComponent(".prime/agent", isDirectory: true)
            let jcodeBase = envURL("JCODE_HOME", env: environment) ?? home.appendingPathComponent(".jcode", isDirectory: true)
            let anteBase = envURL("ANTE_HOME", env: environment) ?? home.appendingPathComponent(".ante", isDirectory: true)
            let autohandBase = envURL("AUTOHAND_HOME", env: environment) ?? home.appendingPathComponent(".autohand", isDirectory: true)
            let commandcodeBase = envURL("COMMANDCODE_HOME", env: environment) ?? home.appendingPathComponent(".commandcode", isDirectory: true)
            let openclawBase = envURL("OPENCLAW_STATE_DIR", env: environment) ?? home.appendingPathComponent(".openclaw", isDirectory: true)

            return MonitoredRoots(
                claudeProjects: claudeBase.appendingPathComponent("projects", isDirectory: true),
                claudeTeams: claudeBase.appendingPathComponent("teams", isDirectory: true),
                codexSessions: codexBase.appendingPathComponent("sessions", isDirectory: true),
                antigravityRoots: antigravityRoots,
                copilotSessions: copilotBase.appendingPathComponent("session-state", isDirectory: true),
                geminiTmpRoots: geminiTmpRoots,
                qwenProjects: qwenBase.appendingPathComponent("projects", isDirectory: true),
                qwenActiveSessions: qwenRuntimeBase.appendingPathComponent("sessions", isDirectory: true),
                kimiCodeSessions: kimiCodeBase.appendingPathComponent("sessions", isDirectory: true),
                kimiLegacySessions: kimiLegacyBase.appendingPathComponent("sessions", isDirectory: true),
                cursorProjects: cursorBase.appendingPathComponent("projects", isDirectory: true),
                opencodeDB: opencodeDB,
                opencodeServiceJSON: opencodeServiceJSON,
                kiloDB: kiloDB,
                mimoDB: mimoDB,
                zcodeDB: zcodeDB,
                clineDB: clineDB,
                minimaxDBs: minimaxDBs,
                piSessions: piSessions,
                ompSessions: ompSessions,
                ompOwners: ompOwners,
                gooseDB: gooseDB,
                kiroSessions: kiroSessions,
                droidSessions: droidSessions,
                museSessions: museSessions,
                grokSessions: grokSessions,
                grokActiveSessionsJSON: grokActiveSessionsJSON,
                traeSessions: traeSessions,
                qoderProjects: qoderBase.appendingPathComponent("projects", isDirectory: true),
                qoderCNProjects: qoderCNBase.appendingPathComponent("projects", isDirectory: true),
                codebuddyProjects: codebuddyBase.appendingPathComponent("projects", isDirectory: true),
                continueSessions: continueBase.appendingPathComponent("sessions", isDirectory: true),
                devinDB: devinBase.appendingPathComponent("sessions.db"),
                devinSessions: devinBase.appendingPathComponent("sessions", isDirectory: true),
                crushProjectsJSON: crushGlobal.appendingPathComponent("projects.json"),
                crushExplicitDB: crushExplicitDB,
                vibeUnifiedSessions: vibeBase.appendingPathComponent("logs/session/unified", isDirectory: true),
                auggieSessions: auggieBase.appendingPathComponent("sessions", isDirectory: true),
                rovodevSessions: rovodevBase.appendingPathComponent("sessions", isDirectory: true),
                hermesDB: hermesBase.appendingPathComponent("state.db"),
                hermesActiveSessionsJSON: hermesBase.appendingPathComponent("runtime/active_sessions.json"),
                codebuffProjects: codebuffBase.appendingPathComponent("projects", isDirectory: true),
                openclaudeProjects: openclaudeBase.appendingPathComponent("projects", isDirectory: true),
                openclaudeSessions: openclaudeBase.appendingPathComponent("sessions", isDirectory: true),
                reasonixProjects: reasonixBase.appendingPathComponent("projects", isDirectory: true),
                primeDaemonWorkers: primeBase.appendingPathComponent("daemon-workers", isDirectory: true),
                primeSessions: primeBase.appendingPathComponent("sessions", isDirectory: true),
                jcodeActivePIDs: jcodeBase.appendingPathComponent("active_pids", isDirectory: true),
                jcodeStreamingPIDs: jcodeBase.appendingPathComponent("streaming_pids", isDirectory: true),
                jcodeSessions: jcodeBase.appendingPathComponent("sessions", isDirectory: true),
                anteSessions: anteBase.appendingPathComponent("sessions", isDirectory: true),
                autohandActiveAgents: autohandBase.appendingPathComponent("active-agents", isDirectory: true),
                autohandSessions: autohandBase.appendingPathComponent("sessions", isDirectory: true),
                commandcodeStatusDir: commandcodeBase.appendingPathComponent("session-messages", isDirectory: true),
                commandcodeProjects: commandcodeBase.appendingPathComponent("projects", isDirectory: true),
                openclawStateDB: openclawBase.appendingPathComponent("state/openclaw.sqlite"),
                openclawAgentsDir: openclawBase.appendingPathComponent("agents", isDirectory: true)
            )
        }

        private static func deduplicatedURLs(_ urls: [URL]) -> [URL] {
            var seen: Set<String> = []
            var out: [URL] = []
            for url in urls {
                let key = url.resolvingSymlinksInPath().standardizedFileURL.path
                if seen.insert(key).inserted { out.append(url) }
            }
            return out
        }

        private static func nonEmpty(_ key: String, env: [String: String]) -> String? {
            guard let raw = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return raw
        }

        private static func expandTilde(_ path: String, home: URL) -> String {
            if path == "~" { return home.path }
            if path.hasPrefix("~/") {
                return home.appendingPathComponent(String(path.dropFirst(2))).path
            }
            return path
        }

        private static func envURL(_ key: String, env: [String: String]) -> URL? {
            guard let raw = nonEmpty(key, env: env) else { return nil }
            let home = FileManager.default.homeDirectoryForCurrentUser
            return URL(fileURLWithPath: expandTilde(raw, home: home), isDirectory: true)
        }

        private static func resolveDBPath(override: String?, defaultDir: URL, defaultFilename: String) -> URL {
            let trimmed = override?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty, trimmed != ":memory:" else {
                return defaultDir.appendingPathComponent(defaultFilename)
            }
            if trimmed.contains("/") {
                let home = FileManager.default.homeDirectoryForCurrentUser
                return URL(fileURLWithPath: expandTilde(trimmed, home: home))
            }
            return defaultDir.appendingPathComponent(trimmed)
        }
    }

    private static let coldStartLookback: TimeInterval = 30 * 60
    private static let watchdogInterval: Duration = .seconds(3)
    private static let openHandleProbeInterval: TimeInterval = 6
    private static let processExitGraceInterval: TimeInterval = 20
    private static let activationCatchUpWindow: TimeInterval = 15
    private static let configuredSourcesRefreshInterval: TimeInterval = 60

    private let roots: MonitoredRoots
    private let onSnapshot: @Sendable (AgentStatusSnapshot) -> Void
    private let loopbackSession: URLSession

    private var tracker = SessionTracker(privacyLevel: .strict)
    private var tailer = IncrementalFileTailer()
    private var watcher: FSEventsWatcher?
    private var periodicTask: Task<Void, Never>?
    private var isRunning = false
    private var activationGate = ProcessActivationGate(graceInterval: processExitGraceInterval)
    private var lastConfiguredSourcesRefreshAt: Date = .distantPast
    private var lastWatcherActiveTools: Set<AgentToolKind>?
    private var lastWatcherSyncAt: Date = .distantPast
    private var lastOpenHandleProbeAt: Date = .distantPast
    private var cachedOpenFileLiveKeys: Set<CanonicalSessionKey> = []
    private var latestPIDsByTool: [AgentToolKind: [pid_t]] = [:]

    private var fileToKey: [URL: CanonicalSessionKey] = [:]
    private var codexKnownSessionID: [URL: String] = [:]
    private var codexKnownSurface: [URL: AgentSurface] = [:]
    private var geminiKnownSessionID: [URL: String] = [:]
    private var geminiWorkspaces: [URL: String] = [:]
    private var copilotWorkspaces: [URL: String] = [:]
    private var antigravityWorkspaces: [String: String] = [:]
    private var antigravityLastToolCategory: [URL: ToolCategory] = [:]
    private var claudeTeamLeadByTeam: [String: String] = [:]
    private var claudeInboxProcessedCount: [URL: Int] = [:]
    private var qwenPIDRegistry: [URL: QwenActiveSessionRecord] = [:]
    private var auxLivePIDOwners: [CanonicalSessionKey: Int32] = [:]
    private var lastSnapshotSignature: [URL: String] = [:]
    private var lastSnapshotModTime: [URL: Date] = [:]

    private var lastObservedDBModTime: [URL: Date] = [:]
    private var lastSQLiteSignature: [CanonicalSessionKey: String] = [:]
    private var sqlitePIDOwners: [CanonicalSessionKey: Int32] = [:]
    private var openCodeServiceWaitingSig: [CanonicalSessionKey: String] = [:]
    private var openCodeServiceActiveKeys: Set<CanonicalSessionKey> = []

    private var voyageLedger: VoyageLedger
    private let voyageLedgerURL: URL
    private var voyageSaveTask: Task<Void, Never>?
    private var voyageDirty = false

    private var lastEmittedRevision: UInt64?

    init(
        onSnapshot: @escaping @Sendable (AgentStatusSnapshot) -> Void,
        voyageLedgerURL: URL? = nil
    ) {
        self.roots = MonitoredRoots.defaultRoots()
        self.onSnapshot = onSnapshot
        let resolvedLedgerURL = voyageLedgerURL ?? Self.defaultVoyageLedgerURL()
        self.voyageLedgerURL = resolvedLedgerURL
        let loadedLedger = VoyageLedger.load(from: resolvedLedgerURL)
        self.voyageLedger = loadedLedger

        var initialTracker = SessionTracker(privacyLevel: .strict)
        initialTracker.setVoyage(loadedLedger.snapshot())
        self.tracker = initialTracker

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 1.5
        cfg.timeoutIntervalForResource = 1.5
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.loopbackSession = URLSession(configuration: cfg)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        let newWatcher = FSEventsWatcher { [weak self] paths in
            guard let self else { return }
            Task { await self.handleChangedPaths(paths) }
        }
        watcher = newWatcher

        let now = Date.now
        refreshConfiguredSources(now: now)

        let scan = ProcessLivenessWatchdog.scanActiveAgentTools()
        latestPIDsByTool = scan.pidsByTool
        let gate = activationGate.update(liveTools: scan.activeTools, now: now)
        tracker.setLiveProcessTools(Array(gate.activeMonitoredTools))
        updateFSEventsWatcher(for: gate.activeMonitoredTools, now: now, force: true)

        if !gate.activeMonitoredTools.isEmpty {
            scanJSONL(for: gate.activeMonitoredTools, now: now, recentCreditCutoff: nil)
            pollSQLiteSources(for: gate.activeMonitoredTools, now: now, force: true, baselineOnly: true)
            pollSnapshotAndAuxiliarySources(for: gate.activeMonitoredTools, now: now, baselineOnly: true)
        }
        reconcileAndSweep(now: now, activeTools: gate.activeMonitoredTools, forceHandleProbe: true)
        emitIfChanged(now: now, force: true)

        periodicTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.watchdogInterval)
                guard !Task.isCancelled, let self else { break }
                await self.periodicTick()
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        periodicTask?.cancel()
        periodicTask = nil
        watcher?.stop()
        watcher = nil
        activationGate.reset()
        lastWatcherActiveTools = nil
        lastWatcherSyncAt = .distantPast
        lastOpenHandleProbeAt = .distantPast
        cachedOpenFileLiveKeys.removeAll()
        latestPIDsByTool.removeAll()
        tracker.setLiveProcessTools([])
        flushVoyageLedgerIfNeeded()
        loopbackSession.invalidateAndCancel()
    }

    private func periodicTick() async {
        guard isRunning else { return }
        let now = Date.now

        let scan = ProcessLivenessWatchdog.scanActiveAgentTools()
        latestPIDsByTool = scan.pidsByTool
        let gate = activationGate.update(liveTools: scan.activeTools, now: now)
        tracker.setLiveProcessTools(Array(gate.activeMonitoredTools))

        if !gate.newlyActivatedTools.isEmpty
            || now.timeIntervalSince(lastConfiguredSourcesRefreshAt) >= Self.configuredSourcesRefreshInterval {
            refreshConfiguredSources(now: now)
        }

        // Final drain for tools whose 20s exit grace window just ended before releasing their watchers.
        if !gate.newlyExpiredTools.isEmpty {
            drainExpiredTools(gate.newlyExpiredTools, now: now)
        }

        // Sync FSEvents strictly when active tool set changes or on periodic 60s refresh.
        updateFSEventsWatcher(
            for: gate.activeMonitoredTools,
            now: now,
            force: !gate.newlyActivatedTools.isEmpty || !gate.newlyExpiredTools.isEmpty
        )

        // Immediate catch-up scan for newly started agents so writes prior to FSEvents attachment are never missed.
        if !gate.newlyActivatedTools.isEmpty {
            let catchUpCutoff = now.addingTimeInterval(-Self.activationCatchUpWindow)
            scanJSONL(for: gate.newlyActivatedTools, now: now, recentCreditCutoff: catchUpCutoff)
            pollSQLiteSources(
                for: gate.newlyActivatedTools,
                now: now,
                force: true,
                baselineOnly: false,
                recentCreditCutoff: catchUpCutoff
            )
            pollSnapshotAndAuxiliarySources(
                for: gate.newlyActivatedTools,
                now: now,
                baselineOnly: false,
                recentCreditCutoff: catchUpCutoff
            )
        }

        let steadyTools = gate.activeMonitoredTools.subtracting(gate.newlyActivatedTools)
        if !steadyTools.isEmpty {
            if steadyTools.contains(.qwen) {
                refreshQwenPIDRegistry()
            }
            pollSQLiteSources(for: steadyTools, now: now, force: false, baselineOnly: false)
            pollSnapshotAndAuxiliarySources(for: steadyTools, now: now, baselineOnly: false)
        }

        if gate.activeMonitoredTools.contains(.opencode) {
            await pollOpenCodeService(now: now)
        } else if !openCodeServiceActiveKeys.isEmpty || !openCodeServiceWaitingSig.isEmpty {
            openCodeServiceActiveKeys.removeAll()
            openCodeServiceWaitingSig.removeAll()
        }

        guard isRunning else { return }
        let beforeWatermarks = voyageLedger.watermarks.count
        voyageLedger.pruneWatermarks(olderThan: now.addingTimeInterval(-7 * 24 * 60 * 60))
        if voyageLedger.watermarks.count != beforeWatermarks {
            voyageDirty = true
            scheduleVoyageSave()
        }
        reconcileAndSweep(
            now: .now,
            activeTools: gate.activeMonitoredTools,
            forceHandleProbe: !gate.newlyActivatedTools.isEmpty || !gate.newlyExpiredTools.isEmpty
        )
        emitIfChanged(now: .now, force: false)
    }

    // MARK: - Process-Gated Source Discovery & FSEvents Management

    private func refreshConfiguredSources(now: Date) {
        lastConfiguredSourcesRefreshAt = now
        let fm = FileManager.default
        var configuredTools: Set<AgentToolKind> = []

        func markIfDir(_ url: URL, tool: AgentToolKind) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                configuredTools.insert(tool)
            }
        }
        func markIfFile(_ url: URL, tool: AgentToolKind) {
            if fm.fileExists(atPath: url.path) {
                configuredTools.insert(tool)
            }
        }

        markIfDir(roots.claudeProjects, tool: .claude)
        markIfDir(roots.codexSessions, tool: .codex)
        for agy in roots.antigravityRoots {
            markIfDir(agy.brain, tool: .antigravity)
            markIfDir(agy.conversations, tool: .antigravity)
        }
        markIfDir(roots.copilotSessions, tool: .copilot)
        for geminiTmp in roots.geminiTmpRoots { markIfDir(geminiTmp, tool: .gemini) }
        markIfDir(roots.qwenProjects, tool: .qwen)
        markIfDir(roots.kimiCodeSessions, tool: .kimi)
        markIfDir(roots.kimiLegacySessions, tool: .kimi)
        markIfDir(roots.cursorProjects, tool: .cursor)
        markIfFile(roots.opencodeDB, tool: .opencode)
        markIfFile(roots.opencodeServiceJSON, tool: .opencode)
        markIfFile(roots.kiloDB, tool: .kilocode)
        markIfFile(roots.mimoDB, tool: .mimocode)
        markIfFile(roots.zcodeDB, tool: .zcode)
        markIfFile(roots.clineDB, tool: .cline)
        for minimaxDB in roots.minimaxDBs { markIfFile(minimaxDB, tool: .minimax) }
        markIfDir(roots.piSessions, tool: .pi)
        for dir in roots.ompSessions { markIfDir(dir, tool: .omp) }
        markIfFile(roots.gooseDB, tool: .goose)
        for dir in roots.kiroSessions { markIfDir(dir, tool: .kiro) }
        markIfDir(roots.droidSessions, tool: .droid)
        markIfDir(roots.museSessions, tool: .muse)
        markIfDir(roots.grokSessions, tool: .grok)
        markIfDir(roots.traeSessions, tool: .trae)
        markIfDir(roots.qoderProjects, tool: .qoder)
        markIfDir(roots.qoderCNProjects, tool: .qoder)
        markIfDir(roots.codebuddyProjects, tool: .codebuddy)
        markIfDir(roots.continueSessions, tool: .continuecli)
        markIfFile(roots.devinDB, tool: .devin)
        markIfDir(roots.devinSessions, tool: .devin)
        for crushDB in discoveredCrushDBs() { markIfFile(crushDB, tool: .crush) }
        markIfDir(roots.vibeUnifiedSessions, tool: .vibe)
        markIfDir(roots.auggieSessions, tool: .auggie)
        markIfDir(roots.rovodevSessions, tool: .rovodev)
        markIfFile(roots.hermesDB, tool: .hermes)
        markIfDir(roots.codebuffProjects, tool: .codebuff)
        markIfDir(roots.openclaudeProjects, tool: .openclaude)
        markIfDir(roots.openclaudeSessions, tool: .openclaude)
        markIfDir(roots.reasonixProjects, tool: .reasonix)
        markIfDir(roots.primeDaemonWorkers, tool: .primeagent)
        markIfDir(roots.primeSessions, tool: .primeagent)
        markIfDir(roots.jcodeActivePIDs, tool: .jcode)
        markIfDir(roots.jcodeStreamingPIDs, tool: .jcode)
        markIfDir(roots.jcodeSessions, tool: .jcode)
        markIfDir(roots.anteSessions, tool: .ante)
        markIfDir(roots.autohandActiveAgents, tool: .autohand)
        markIfDir(roots.autohandSessions, tool: .autohand)
        markIfDir(roots.commandcodeStatusDir, tool: .commandcode)
        markIfDir(roots.commandcodeProjects, tool: .commandcode)
        markIfFile(roots.openclawStateDB, tool: .openclaw)

        let sortedTools = configuredTools.sorted { $0.rawValue < $1.rawValue }
        let items = sortedTools.map { tool in
            CollectorSourceItem(
                tool: tool,
                displayName: tool.defaultDisplayName,
                status: .passiveOnly,
                mode: .passive
            )
        }

        tracker.setSources(CollectorSourcesStatus(
            hasConfiguredSource: !items.isEmpty,
            items: items
        ))
    }

    private func updateFSEventsWatcher(
        for activeTools: Set<AgentToolKind>,
        now: Date,
        force: Bool
    ) {
        if !force,
           let last = lastWatcherActiveTools,
           last == activeTools,
           now.timeIntervalSince(lastWatcherSyncAt) < Self.configuredSourcesRefreshInterval {
            return
        }
        lastWatcherActiveTools = activeTools
        lastWatcherSyncAt = now

        guard !activeTools.isEmpty else {
            watcher?.updateWatchedPaths([])
            return
        }

        let fm = FileManager.default
        var existingDirectories: [String] = []

        func watchDirIfExists(_ url: URL) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                existingDirectories.append(url.path)
            }
        }
        func watchDBDir(_ dbURL: URL) {
            watchDirIfExists(dbURL.deletingLastPathComponent())
        }

        if activeTools.contains(.claude) {
            watchDirIfExists(roots.claudeProjects)
            watchDirIfExists(roots.claudeTeams)
        }
        if activeTools.contains(.codex) {
            watchDirIfExists(roots.codexSessions)
        }
        if activeTools.contains(.antigravity) {
            var mergedAgyWorkspaces: [String: String] = [:]
            for agy in roots.antigravityRoots {
                watchDirIfExists(agy.brain)
                watchDirIfExists(agy.conversations)
                let loaded = AntigravityTranscriptParser.loadConversationWorkspaces(from: agy.workspaceCache)
                for (convID, path) in loaded {
                    mergedAgyWorkspaces[convID] = path
                }
            }
            antigravityWorkspaces = mergedAgyWorkspaces
        }
        if activeTools.contains(.copilot) { watchDirIfExists(roots.copilotSessions) }
        if activeTools.contains(.gemini) {
            for geminiTmp in roots.geminiTmpRoots { watchDirIfExists(geminiTmp) }
        }
        if activeTools.contains(.qwen) {
            watchDirIfExists(roots.qwenProjects)
            watchDirIfExists(roots.qwenActiveSessions)
        }
        if activeTools.contains(.kimi) {
            watchDirIfExists(roots.kimiCodeSessions)
            watchDirIfExists(roots.kimiLegacySessions)
        }
        if activeTools.contains(.cursor) { watchDirIfExists(roots.cursorProjects) }
        if activeTools.contains(.opencode) {
            watchDBDir(roots.opencodeDB)
            watchDirIfExists(roots.opencodeServiceJSON.deletingLastPathComponent())
        }
        if activeTools.contains(.kilocode) { watchDBDir(roots.kiloDB) }
        if activeTools.contains(.mimocode) { watchDBDir(roots.mimoDB) }
        if activeTools.contains(.zcode) { watchDBDir(roots.zcodeDB) }
        if activeTools.contains(.cline) { watchDBDir(roots.clineDB) }
        if activeTools.contains(.minimax) {
            for minimaxDB in roots.minimaxDBs { watchDBDir(minimaxDB) }
        }
        if activeTools.contains(.pi) { watchDirIfExists(roots.piSessions) }
        if activeTools.contains(.omp) {
            for dir in roots.ompSessions { watchDirIfExists(dir) }
            watchDirIfExists(roots.ompOwners)
        }
        if activeTools.contains(.goose) { watchDBDir(roots.gooseDB) }
        if activeTools.contains(.kiro) {
            for dir in roots.kiroSessions { watchDirIfExists(dir) }
        }
        if activeTools.contains(.droid) { watchDirIfExists(roots.droidSessions) }
        if activeTools.contains(.muse) { watchDirIfExists(roots.museSessions) }
        if activeTools.contains(.grok) {
            watchDirIfExists(roots.grokSessions)
            watchDirIfExists(roots.grokActiveSessionsJSON.deletingLastPathComponent())
        }
        if activeTools.contains(.trae) { watchDirIfExists(roots.traeSessions) }
        if activeTools.contains(.qoder) {
            watchDirIfExists(roots.qoderProjects)
            watchDirIfExists(roots.qoderCNProjects)
        }
        if activeTools.contains(.codebuddy) { watchDirIfExists(roots.codebuddyProjects) }
        if activeTools.contains(.continuecli) { watchDirIfExists(roots.continueSessions) }
        if activeTools.contains(.devin) {
            watchDBDir(roots.devinDB)
            watchDirIfExists(roots.devinSessions)
        }
        if activeTools.contains(.crush) {
            for crushDB in discoveredCrushDBs() { watchDBDir(crushDB) }
        }
        if activeTools.contains(.vibe) { watchDirIfExists(roots.vibeUnifiedSessions) }
        if activeTools.contains(.auggie) { watchDirIfExists(roots.auggieSessions) }
        if activeTools.contains(.rovodev) { watchDirIfExists(roots.rovodevSessions) }
        if activeTools.contains(.hermes) { watchDBDir(roots.hermesDB) }
        if activeTools.contains(.codebuff) { watchDirIfExists(roots.codebuffProjects) }
        if activeTools.contains(.openclaude) {
            watchDirIfExists(roots.openclaudeProjects)
            watchDirIfExists(roots.openclaudeSessions)
        }
        if activeTools.contains(.reasonix) { watchDirIfExists(roots.reasonixProjects) }
        if activeTools.contains(.primeagent) {
            watchDirIfExists(roots.primeDaemonWorkers)
            watchDirIfExists(roots.primeSessions)
        }
        if activeTools.contains(.jcode) {
            watchDirIfExists(roots.jcodeActivePIDs)
            watchDirIfExists(roots.jcodeStreamingPIDs)
            watchDirIfExists(roots.jcodeSessions)
        }
        if activeTools.contains(.ante) { watchDirIfExists(roots.anteSessions) }
        if activeTools.contains(.autohand) {
            watchDirIfExists(roots.autohandActiveAgents)
            watchDirIfExists(roots.autohandSessions)
        }
        if activeTools.contains(.commandcode) {
            watchDirIfExists(roots.commandcodeStatusDir)
            watchDirIfExists(roots.commandcodeProjects)
        }
        if activeTools.contains(.openclaw) {
            watchDBDir(roots.openclawStateDB)
            watchDirIfExists(roots.openclawAgentsDir)
        }

        watcher?.updateWatchedPaths(existingDirectories)
    }

    // MARK: - Targeted Activation Catch-Up, Exit Drain & FSEvents Handling

    private func scanJSONL(
        for tools: Set<AgentToolKind>,
        now: Date,
        recentCreditCutoff: Date?
    ) {
        guard !tools.isEmpty else { return }
        let cutoff = now.addingTimeInterval(-Self.coldStartLookback)

        if tools.contains(.claude) { scanClaudeTeams(now: now) }
        if tools.contains(.qwen) { refreshQwenPIDRegistry() }

        var recentFiles: [URL] = []
        if tools.contains(.claude) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.claudeProjects, since: cutoff, maxDepth: 6))
        }
        if tools.contains(.codex) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.codexSessions, since: cutoff, maxDepth: 5))
        }
        if tools.contains(.antigravity) {
            for agy in roots.antigravityRoots {
                recentFiles.append(contentsOf: findRecentAntigravityTranscripts(in: agy.brain, since: cutoff))
            }
        }
        if tools.contains(.copilot) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.copilotSessions, since: cutoff, maxDepth: 3))
        }
        if tools.contains(.gemini) {
            for geminiTmp in roots.geminiTmpRoots {
                recentFiles.append(contentsOf: findRecentJSONL(in: geminiTmp, since: cutoff, maxDepth: 5))
            }
        }
        if tools.contains(.qwen) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.qwenProjects, since: cutoff, maxDepth: 4))
        }
        if tools.contains(.kimi) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.kimiCodeSessions, since: cutoff, maxDepth: 6))
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.kimiLegacySessions, since: cutoff, maxDepth: 4))
        }
        if tools.contains(.cursor) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.cursorProjects, since: cutoff, maxDepth: 6))
        }
        if tools.contains(.pi) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.piSessions, since: cutoff, maxDepth: 4))
        }
        if tools.contains(.omp) {
            for dir in roots.ompSessions {
                recentFiles.append(contentsOf: findRecentJSONL(in: dir, since: cutoff, maxDepth: 4))
            }
        }
        if tools.contains(.kiro) {
            for dir in roots.kiroSessions {
                recentFiles.append(contentsOf: findRecentJSONL(in: dir, since: cutoff, maxDepth: 4))
            }
        }
        if tools.contains(.droid) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.droidSessions, since: cutoff, maxDepth: 4))
        }
        if tools.contains(.muse) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.museSessions, since: cutoff, maxDepth: 6))
        }
        if tools.contains(.grok) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.grokSessions, since: cutoff, maxDepth: 4))
        }
        if tools.contains(.trae) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.traeSessions, since: cutoff, maxDepth: 5))
        }
        if tools.contains(.qoder) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.qoderProjects, since: cutoff, maxDepth: 5))
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.qoderCNProjects, since: cutoff, maxDepth: 5))
        }
        if tools.contains(.codebuddy) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.codebuddyProjects, since: cutoff, maxDepth: 5))
        }
        if tools.contains(.devin) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.devinSessions, since: cutoff, maxDepth: 4))
        }
        if tools.contains(.vibe) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.vibeUnifiedSessions, since: cutoff, maxDepth: 3))
        }
        if tools.contains(.auggie) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.auggieSessions, since: cutoff, maxDepth: 4))
        }
        if tools.contains(.openclaude) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.openclaudeProjects, since: cutoff, maxDepth: 5))
        }
        if tools.contains(.reasonix) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.reasonixProjects, since: cutoff, maxDepth: 5))
        }
        if tools.contains(.primeagent) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.primeDaemonWorkers, since: cutoff, maxDepth: 4))
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.primeSessions, since: cutoff, maxDepth: 3))
        }
        if tools.contains(.jcode) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.jcodeSessions, since: cutoff, maxDepth: 3))
        }
        if tools.contains(.ante) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.anteSessions, since: cutoff, maxDepth: 3))
        }
        if tools.contains(.commandcode) {
            recentFiles.append(contentsOf: findRecentJSONL(in: roots.commandcodeProjects, since: cutoff, maxDepth: 5))
        }

        for fileURL in recentFiles {
            let isBaselineOnly: Bool
            if let recentCreditCutoff {
                let mod = modificationDate(of: fileURL) ?? .distantPast
                isBaselineOnly = mod < recentCreditCutoff
            } else {
                isBaselineOnly = true
            }
            ingestFile(fileURL, now: now, baselineOnly: isBaselineOnly)
        }
    }

    private func drainExpiredTools(_ expiredTools: Set<AgentToolKind>, now: Date) {
        for (url, key) in fileToKey where expiredTools.contains(key.tool) {
            ingestFile(url, now: now, baselineOnly: false)
        }
        pollSQLiteSources(for: expiredTools, now: now, force: false, baselineOnly: false)
        pollSnapshotAndAuxiliarySources(for: expiredTools, now: now, baselineOnly: false)
    }

    private func handleChangedPaths(_ paths: [String]) {
        guard isRunning else { return }
        let activeTools = activationGate.currentMonitoredTools
        guard !activeTools.isEmpty else { return }

        let now = Date.now
        var touched = false
        var shouldPollSQLite = false
        var shouldPollAux = false
        var shouldRefreshQwenPIDs = false

        let claudeTeamsPrefix = standardizedPrefix(roots.claudeTeams)
        let qwenSessionsPrefix = standardizedPrefix(roots.qwenActiveSessions)

        for rawPath in paths {
            let url = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().standardizedFileURL
            let path = url.path

            if path.hasPrefix(claudeTeamsPrefix) {
                if handleClaudeTeamFile(url, now: now) {
                    touched = true
                }
                continue
            }

            if path.hasPrefix(qwenSessionsPrefix) {
                shouldRefreshQwenPIDs = true
                continue
            }

            if path.hasSuffix(".db") || path.hasSuffix(".db-wal") || path.hasSuffix(".sqlite") || path.hasSuffix(".sqlite-wal") {
                shouldPollSQLite = true
                continue
            }

            if url == roots.opencodeServiceJSON.resolvingSymlinksInPath().standardizedFileURL,
               activeTools.contains(.opencode) {
                Task { [weak self] in
                    guard let self else { return }
                    await self.pollOpenCodeService(now: .now)
                }
                continue
            }

            if path.hasSuffix(".json") || path.hasPrefix(standardizedPrefix(roots.jcodeActivePIDs))
                || path.hasPrefix(standardizedPrefix(roots.jcodeStreamingPIDs))
                || path.hasPrefix(standardizedPrefix(roots.ompOwners)) {
                shouldPollAux = true
            }

            guard isSupportedLogFile(url) else { continue }
            if ingestFile(url, now: now) {
                touched = true
            }
        }

        if shouldRefreshQwenPIDs, activeTools.contains(.qwen) {
            refreshQwenPIDRegistry()
        }
        if shouldPollSQLite {
            if pollSQLiteSources(for: activeTools, now: now, force: false) {
                touched = true
            }
        }
        if shouldPollAux {
            if pollSnapshotAndAuxiliarySources(for: activeTools, now: now, baselineOnly: false) {
                touched = true
            }
        }
        if touched {
            emitIfChanged(now: now, force: false)
        }
    }

    // MARK: - Claude Teams Support

    private func scanClaudeTeams(now: Date) {
        let fm = FileManager.default
        guard let teamDirs = try? fm.contentsOfDirectory(
            at: roots.claudeTeams,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for teamDir in teamDirs {
            let configURL = teamDir.appendingPathComponent("config.json").resolvingSymlinksInPath().standardizedFileURL
            _ = handleClaudeTeamFile(configURL, now: now)
            let inboxURL = teamDir.appendingPathComponent("inboxes/team-lead.json").resolvingSymlinksInPath().standardizedFileURL
            _ = handleClaudeTeamFile(inboxURL, now: now)
        }
    }

    @discardableResult
    private func handleClaudeTeamFile(_ url: URL, now: Date) -> Bool {
        let name = url.lastPathComponent
        if name == "config.json" {
            let teamName = url.deletingLastPathComponent().lastPathComponent
            guard let data = try? Data(contentsOf: url),
                  let cfg = ClaudeAgentTeamsParser.parseTeamConfig(data: data, fallbackTeamName: teamName)
            else { return false }
            if let lead = cfg.leadSessionID {
                claudeTeamLeadByTeam[cfg.teamName] = lead
                claudeTeamLeadByTeam[teamName] = lead
            }
            return false
        }

        if name == "team-lead.json" {
            let teamDir = url.deletingLastPathComponent().deletingLastPathComponent()
            let teamName = teamDir.lastPathComponent
            guard let data = try? Data(contentsOf: url) else { return false }
            let leadID = claudeTeamLeadByTeam[teamName]
            let prevSkip = claudeInboxProcessedCount[url] ?? 0
            let fallbackTime = modificationDate(of: url) ?? now
            let result = ClaudeAgentTeamsParser.parseInboxEvents(
                data: data,
                teamName: teamName,
                leadSessionID: leadID,
                fallbackTimestamp: fallbackTime,
                skipCount: prevSkip
            )
            claudeInboxProcessedCount[url] = result.totalCount
            guard !result.events.isEmpty else { return false }
            for event in result.events {
                tracker.ingest(event)
            }
            return true
        }
        return false
    }

    // MARK: - Qwen PID Registry

    private func refreshQwenPIDRegistry() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: roots.qwenActiveSessions,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            qwenPIDRegistry.removeAll()
            return
        }

        var updated: [URL: QwenActiveSessionRecord] = [:]
        for fileURL in files where fileURL.pathExtension == "json" {
            let std = fileURL.resolvingSymlinksInPath().standardizedFileURL
            guard let data = try? Data(contentsOf: std),
                  let rec = QwenTranscriptParser.parseActiveSessionRegistry(data: data),
                  ProcessLivenessWatchdog.isProcessAlive(rec.pid)
            else { continue }
            updated[std] = rec
        }
        qwenPIDRegistry = updated
    }

    // MARK: - JSONL Incremental Ingestion

    @discardableResult
    private func ingestFile(_ fileURL: URL, now: Date, baselineOnly: Bool = false) -> Bool {
        let standardized = fileURL.resolvingSymlinksInPath().standardizedFileURL
        let lines = tailer.readNewLines(from: standardized)
        guard !lines.isEmpty else { return false }

        let fallbackTime = modificationDate(of: standardized) ?? now
        var ingestedAny = false

        let claudePrefix = standardizedPrefix(roots.claudeProjects)
        let codexPrefix = standardizedPrefix(roots.codexSessions)
        let copilotPrefix = standardizedPrefix(roots.copilotSessions)
        let geminiPrefixes = roots.geminiTmpRoots.map(standardizedPrefix)
        let qwenPrefix = standardizedPrefix(roots.qwenProjects)
        let kimiCodePrefix = standardizedPrefix(roots.kimiCodeSessions)
        let kimiLegacyPrefix = standardizedPrefix(roots.kimiLegacySessions)
        let cursorPrefix = standardizedPrefix(roots.cursorProjects)
        let matchedAgyRoot = roots.antigravityRoots.first { agy in
            standardized.path.hasPrefix(standardizedPrefix(agy.brain))
        }

        for line in lines {
            let event: RawAgentEvent?
            let tokenSample: TokenUsageSample?

            if standardized.path.hasPrefix(claudePrefix) {
                event = ClaudeTranscriptParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTime)
                tokenSample = ClaudeTranscriptParser.parseTokenUsage(
                    line: line,
                    fileURL: standardized,
                    fallbackTimestamp: fallbackTime
                )
            } else if standardized.path.hasPrefix(codexPrefix) {
                let parsed = CodexRolloutParser.parse(
                    line: line,
                    fileURL: standardized,
                    knownSessionID: codexKnownSessionID[standardized],
                    knownSurface: codexKnownSurface[standardized] ?? .unknown,
                    fallbackTimestamp: fallbackTime
                )
                if let parsed {
                    codexKnownSessionID[standardized] = parsed.key.nativeSessionID
                    if parsed.surface != .unknown {
                        codexKnownSurface[standardized] = parsed.surface
                    }
                }
                event = parsed
                tokenSample = CodexRolloutParser.parseTokenUsage(
                    line: line,
                    fileURL: standardized,
                    knownSessionID: codexKnownSessionID[standardized],
                    fallbackTimestamp: fallbackTime
                )
            } else if let matchedAgyRoot {
                let convID = AntigravityTranscriptParser.conversationID(from: standardized)
                let workspace = convID.flatMap { antigravityWorkspaces[$0] }
                let parsed = AntigravityTranscriptParser.parse(
                    line: line,
                    fileURL: standardized,
                    surface: matchedAgyRoot.surface,
                    workspacePath: workspace,
                    lastToolCategory: antigravityLastToolCategory[standardized],
                    fallbackTimestamp: fallbackTime
                )
                if let parsed {
                    switch parsed.kind {
                    case .toolStarted(let cat):
                        antigravityLastToolCategory[standardized] = cat
                    case .turnCompleted, .turnFailed:
                        antigravityLastToolCategory.removeValue(forKey: standardized)
                    default:
                        break
                    }
                }
                event = parsed
                tokenSample = AntigravityTranscriptParser.parseTokenUsage(
                    line: line,
                    fileURL: standardized,
                    fallbackTimestamp: fallbackTime
                )
            } else if standardized.path.hasPrefix(copilotPrefix) {
                if copilotWorkspaces[standardized] == nil, standardized.lastPathComponent == "events.jsonl" {
                    let yamlURL = standardized.deletingLastPathComponent().appendingPathComponent("workspace.yaml")
                    if let cwd = CopilotEventsParser.parseWorkspaceYAML(at: yamlURL) {
                        copilotWorkspaces[standardized] = cwd
                    }
                }
                event = CopilotEventsParser.parse(
                    line: line,
                    fileURL: standardized,
                    workspacePath: copilotWorkspaces[standardized],
                    fallbackTimestamp: fallbackTime
                )
                tokenSample = CopilotEventsParser.parseTokenUsage(
                    line: line,
                    fileURL: standardized,
                    fallbackTimestamp: fallbackTime
                )
            } else if geminiPrefixes.contains(where: { standardized.path.hasPrefix($0) }) {
                if geminiWorkspaces[standardized] == nil,
                   let root = GeminiTranscriptParser.loadProjectRoot(for: standardized) {
                    geminiWorkspaces[standardized] = root
                }
                let parsed = GeminiTranscriptParser.parse(
                    line: line,
                    fileURL: standardized,
                    knownSessionID: geminiKnownSessionID[standardized],
                    workspacePath: geminiWorkspaces[standardized],
                    fallbackTimestamp: fallbackTime
                )
                if let parsed {
                    geminiKnownSessionID[standardized] = parsed.key.nativeSessionID
                }
                event = parsed
                tokenSample = GeminiTranscriptParser.parseTokenUsage(
                    line: line,
                    fileURL: standardized,
                    knownSessionID: geminiKnownSessionID[standardized],
                    fallbackTimestamp: fallbackTime
                )
            } else if standardized.path.hasPrefix(qwenPrefix) {
                event = QwenTranscriptParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTime)
                tokenSample = QwenTranscriptParser.parseTokenUsage(
                    line: line,
                    fileURL: standardized,
                    fallbackTimestamp: fallbackTime
                )
            } else if standardized.path.hasPrefix(kimiCodePrefix) || standardized.path.hasPrefix(kimiLegacyPrefix) {
                event = KimiWireParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTime)
                tokenSample = KimiWireParser.parseTokenUsage(
                    line: line,
                    fileURL: standardized,
                    fallbackTimestamp: fallbackTime
                )
            } else if standardized.path.hasPrefix(cursorPrefix) {
                event = CursorTranscriptParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTime)
                tokenSample = nil
            } else {
                let wave2 = parseWave2JSONLLine(line: line, fileURL: standardized, fallbackTimestamp: fallbackTime)
                event = wave2.event
                tokenSample = wave2.tokenSample
            }

            if let event {
                fileToKey[standardized] = event.key
                tracker.ingest(event)
                ingestedAny = true
            }
            if let tokenSample, recordTokenUsage(tokenSample, baselineOnly: baselineOnly) {
                ingestedAny = true
            }
        }

        return ingestedAny
    }

    private func parseWave2JSONLLine(
        line: String,
        fileURL standardized: URL,
        fallbackTimestamp: Date
    ) -> (event: RawAgentEvent?, tokenSample: TokenUsageSample?) {
        let path = standardized.path
        if path.hasPrefix(standardizedPrefix(roots.piSessions)) {
            return (
                PiFamilyJSONLParser.parse(line: line, fileURL: standardized, tool: .pi, fallbackTimestamp: fallbackTimestamp),
                PiFamilyJSONLParser.parseTokenUsage(line: line, fileURL: standardized, tool: .pi, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if roots.ompSessions.contains(where: { path.hasPrefix(standardizedPrefix($0)) }) {
            return (
                PiFamilyJSONLParser.parse(line: line, fileURL: standardized, tool: .omp, fallbackTimestamp: fallbackTimestamp),
                PiFamilyJSONLParser.parseTokenUsage(line: line, fileURL: standardized, tool: .omp, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if roots.kiroSessions.contains(where: { path.hasPrefix(standardizedPrefix($0)) }) {
            return (
                KiroCLIParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp),
                KiroCLIParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.droidSessions)) {
            return (FactoryDroidParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp), nil)
        }
        if path.hasPrefix(standardizedPrefix(roots.museSessions)) {
            return (
                MuseCodeParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp),
                MuseCodeParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.grokSessions)) {
            let name = standardized.lastPathComponent
            if name == "updates.jsonl" {
                return (nil, GrokBuildParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp))
            }
            return (
                GrokBuildParser.parseEventLine(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp),
                GrokBuildParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.traeSessions)) {
            let parsed = CodexRolloutParser.parse(
                line: line,
                fileURL: standardized,
                knownSessionID: codexKnownSessionID[standardized],
                knownSurface: codexKnownSurface[standardized] ?? .cli,
                fallbackTimestamp: fallbackTimestamp,
                tool: .trae
            )
            if let parsed {
                codexKnownSessionID[standardized] = parsed.key.nativeSessionID
                if parsed.surface != .unknown { codexKnownSurface[standardized] = parsed.surface }
            }
            let usage = CodexRolloutParser.parseTokenUsage(
                line: line,
                fileURL: standardized,
                knownSessionID: codexKnownSessionID[standardized],
                fallbackTimestamp: fallbackTimestamp,
                tool: .trae
            )
            return (parsed, usage)
        }
        if path.hasPrefix(standardizedPrefix(roots.qoderProjects)) {
            return (
                ClaudeTranscriptParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp, tool: .qoder),
                ClaudeTranscriptParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp, tool: .qoder, inputIncludesCacheRead: false)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.qoderCNProjects)) {
            return (
                ClaudeTranscriptParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp, tool: .qoder),
                ClaudeTranscriptParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp, tool: .qoder, inputIncludesCacheRead: true)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.codebuddyProjects)) {
            return (
                CodeBuddyParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp),
                CodeBuddyParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.devinSessions)) {
            return (
                DevinJSONLParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp),
                DevinJSONLParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.vibeUnifiedSessions)) {
            return (MistralVibeParser.parseToolCallLine(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp), nil)
        }
        if path.hasPrefix(standardizedPrefix(roots.auggieSessions)) {
            return (
                PiFamilyJSONLParser.parse(line: line, fileURL: standardized, tool: .auggie, fallbackTimestamp: fallbackTimestamp),
                PiFamilyJSONLParser.parseTokenUsage(line: line, fileURL: standardized, tool: .auggie, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.openclaudeProjects)) {
            return (
                ClaudeTranscriptParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp, tool: .openclaude),
                ClaudeTranscriptParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp, tool: .openclaude)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.reasonixProjects)) {
            return (
                ReasonixParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp),
                ReasonixParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.primeDaemonWorkers))
            || path.hasPrefix(standardizedPrefix(roots.primeSessions)) {
            return (
                PrimeAgentParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp),
                PrimeAgentParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.jcodeSessions)) {
            return (
                JcodeParser.parseJournalLine(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp),
                JcodeParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.anteSessions)) {
            return (
                AnteParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp),
                AnteParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp)
            )
        }
        if path.hasPrefix(standardizedPrefix(roots.commandcodeProjects)) {
            return (
                ClaudeTranscriptParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp, tool: .commandcode),
                ClaudeTranscriptParser.parseTokenUsage(line: line, fileURL: standardized, fallbackTimestamp: fallbackTimestamp, tool: .commandcode)
            )
        }
        return (nil, nil)
    }

    // MARK: - SQLite WAL Polling

    @discardableResult
    private func pollSQLiteSources(
        for tools: Set<AgentToolKind>,
        now: Date,
        force: Bool,
        baselineOnly: Bool = false,
        recentCreditCutoff: Date? = nil
    ) -> Bool {
        guard !tools.isEmpty else { return false }
        let cutoff = now.addingTimeInterval(-Self.coldStartLookback)
        var changed = false

        // 1. Antigravity conversation DBs (authoritative WAITING / ERROR / DONE step states)
        let fm = FileManager.default
        if tools.contains(.antigravity) {
            for agy in roots.antigravityRoots {
                guard fm.fileExists(atPath: agy.conversations.path),
                      let items = try? fm.contentsOfDirectory(
                          at: agy.conversations,
                          includingPropertiesForKeys: [.contentModificationDateKey],
                          options: [.skipsHiddenFiles]
                      )
                else { continue }

                for item in items where item.pathExtension == "db" {
                    let quickMod = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    if let quickMod, quickMod < cutoff, !fm.fileExists(atPath: item.path + "-wal") {
                        continue
                    }
                    let dbURL = item.resolvingSymlinksInPath().standardizedFileURL
                    guard let mod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL),
                          mod >= cutoff
                    else { continue }
                    if !force, lastObservedDBModTime[dbURL] == mod { continue }
                    lastObservedDBModTime[dbURL] = mod

                    guard let convID = AntigravityTranscriptParser.conversationID(fromDBURL: dbURL),
                          let obs = AntigravityConversationDBReader.readObservation(
                              dbURL: dbURL,
                              conversationID: convID,
                              surface: agy.surface,
                              workspacePath: antigravityWorkspaces[convID],
                              now: now
                          )
                    else { continue }

                    if ingestSQLiteObservation(obs, baselineOnly: baselineOnly, recentCreditCutoff: recentCreditCutoff) {
                        changed = true
                    }
                }
            }
        }

        // 2. OpenCode SQLite family (+ Charm Crush discovered project DBs)
        var openCodeFamilyDBs: [(URL, AgentToolKind)] = []
        if tools.contains(.opencode) { openCodeFamilyDBs.append((roots.opencodeDB, .opencode)) }
        if tools.contains(.kilocode) { openCodeFamilyDBs.append((roots.kiloDB, .kilocode)) }
        if tools.contains(.mimocode) { openCodeFamilyDBs.append((roots.mimoDB, .mimocode)) }
        if tools.contains(.zcode) { openCodeFamilyDBs.append((roots.zcodeDB, .zcode)) }
        if tools.contains(.crush) {
            for crushDB in discoveredCrushDBs() {
                openCodeFamilyDBs.append((crushDB, .crush))
            }
        }

        for (rawDBURL, tool) in openCodeFamilyDBs {
            if pollOpenCodeFamilyDB(
                rawDBURL,
                tool: tool,
                cutoff: cutoff,
                now: now,
                force: force,
                baselineOnly: baselineOnly,
                recentCreditCutoff: recentCreditCutoff
            ) {
                changed = true
            }
        }

        // 3. Cline SQLite (CLI v3 + VS Code v4 shared sessions.db)
        if tools.contains(.cline) {
            let clineURL = roots.clineDB.resolvingSymlinksInPath().standardizedFileURL
            if fm.fileExists(atPath: clineURL.path) {
                let mod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: clineURL)
                if force || mod != lastObservedDBModTime[clineURL] {
                    if let mod { lastObservedDBModTime[clineURL] = mod }
                    let observations = ClineSQLiteReader.readObservations(
                        dbURL: clineURL,
                        since: cutoff,
                        now: now,
                        pidAlive: { ProcessLivenessWatchdog.isProcessAlive($0) }
                    )
                    for obs in observations where ingestSQLiteObservation(obs, baselineOnly: baselineOnly, recentCreditCutoff: recentCreditCutoff) {
                        changed = true
                    }
                }
            }
        }

        // 4. MiniMax Code SQLite (mcode CLI + Desktop shared v2/sqlite/runtime-state.sqlite)
        if tools.contains(.minimax) {
            var polledMiniMaxPaths: Set<String> = []
            for rawMiniMaxDB in roots.minimaxDBs {
                let minimaxURL = rawMiniMaxDB.resolvingSymlinksInPath().standardizedFileURL
                guard polledMiniMaxPaths.insert(minimaxURL.path).inserted,
                      fm.fileExists(atPath: minimaxURL.path)
                else { continue }
                let mod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: minimaxURL)
                if force || mod != lastObservedDBModTime[minimaxURL] {
                    if let mod { lastObservedDBModTime[minimaxURL] = mod }
                    let observations = MiniMaxSQLiteReader.readObservations(
                        dbURL: minimaxURL,
                        since: cutoff,
                        now: now,
                        pidAlive: { ProcessLivenessWatchdog.isProcessAlive($0) }
                    )
                    for obs in observations where ingestSQLiteObservation(obs, baselineOnly: baselineOnly, recentCreditCutoff: recentCreditCutoff) {
                        changed = true
                    }
                }
            }
        }

        // 5. Block Goose SQLite
        if tools.contains(.goose) {
            let gooseURL = roots.gooseDB.resolvingSymlinksInPath().standardizedFileURL
            if fm.fileExists(atPath: gooseURL.path) {
                let mod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: gooseURL)
                if force || mod != lastObservedDBModTime[gooseURL] {
                    if let mod { lastObservedDBModTime[gooseURL] = mod }
                    for obs in GooseSQLiteReader.readObservations(dbURL: gooseURL, since: cutoff, now: now)
                        where ingestSQLiteObservation(obs, baselineOnly: baselineOnly, recentCreditCutoff: recentCreditCutoff) {
                        changed = true
                    }
                }
            }
        }

        // 6. Nous Hermes SQLite + PID active_sessions.json
        if tools.contains(.hermes) {
            let hermesURL = roots.hermesDB.resolvingSymlinksInPath().standardizedFileURL
            if fm.fileExists(atPath: hermesURL.path) {
                let mod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: hermesURL)
                if force || mod != lastObservedDBModTime[hermesURL] {
                    if let mod { lastObservedDBModTime[hermesURL] = mod }
                    let activePIDs = (try? Data(contentsOf: roots.hermesActiveSessionsJSON))
                        .map(HermesSQLiteReader.parseActivePIDs(data:)) ?? [:]
                    let observations = HermesSQLiteReader.readObservations(
                        dbURL: hermesURL,
                        activePIDs: activePIDs,
                        since: cutoff,
                        now: now,
                        pidAlive: { ProcessLivenessWatchdog.isProcessAlive($0) }
                    )
                    for obs in observations where ingestSQLiteObservation(obs, baselineOnly: baselineOnly, recentCreditCutoff: recentCreditCutoff) {
                        changed = true
                    }
                }
            }
        }

        // 7. Cognition Devin CLI SQLite
        if tools.contains(.devin) {
            let devinURL = roots.devinDB.resolvingSymlinksInPath().standardizedFileURL
            if fm.fileExists(atPath: devinURL.path) {
                let mod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: devinURL)
                if force || mod != lastObservedDBModTime[devinURL] {
                    if let mod { lastObservedDBModTime[devinURL] = mod }
                    for obs in DevinSQLiteReader.readObservations(dbURL: devinURL, since: cutoff, now: now)
                        where ingestSQLiteObservation(obs, baselineOnly: baselineOnly, recentCreditCutoff: recentCreditCutoff) {
                        changed = true
                    }
                }
            }
        }

        // 8. OpenClaw state + agent SQLite DBs (read-only metadata & operator_approvals)
        if tools.contains(.openclaw) {
            let openclawStateURL = roots.openclawStateDB.resolvingSymlinksInPath().standardizedFileURL
            if fm.fileExists(atPath: openclawStateURL.path) {
                let mod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: openclawStateURL)
                if force || mod != lastObservedDBModTime[openclawStateURL] {
                    if let mod { lastObservedDBModTime[openclawStateURL] = mod }
                    for obs in OpenClawSQLiteReader.readApprovalObservations(stateDBURL: openclawStateURL, since: cutoff, now: now)
                        where ingestSQLiteObservation(obs, baselineOnly: baselineOnly, recentCreditCutoff: recentCreditCutoff) {
                        changed = true
                    }
                }
            }
            if fm.fileExists(atPath: roots.openclawAgentsDir.path),
               let agentDirs = try? fm.contentsOfDirectory(at: roots.openclawAgentsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for agentDir in agentDirs {
                    let dbURL = agentDir.appendingPathComponent("agent/openclaw-agent.sqlite").resolvingSymlinksInPath().standardizedFileURL
                    guard fm.fileExists(atPath: dbURL.path) else { continue }
                    let mod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL)
                    if force || mod != lastObservedDBModTime[dbURL] {
                        if let mod { lastObservedDBModTime[dbURL] = mod }
                        for obs in OpenClawSQLiteReader.readAgentObservations(agentDBURL: dbURL, since: cutoff, now: now)
                            where ingestSQLiteObservation(obs, baselineOnly: baselineOnly, recentCreditCutoff: recentCreditCutoff) {
                            changed = true
                        }
                    }
                }
            }
        }

        return changed
    }

    private func discoveredCrushDBs() -> [URL] {
        var dbs: [URL] = []
        if let explicit = roots.crushExplicitDB {
            dbs.append(explicit)
        }
        if FileManager.default.fileExists(atPath: roots.crushProjectsJSON.path) {
            dbs.append(contentsOf: CrushProjectsDiscovery.discoverDatabaseURLs(fromProjectsJSON: roots.crushProjectsJSON))
        }
        return dbs
    }

    // MARK: - Wave 2 + Wave 3 Snapshot JSONs & PID Registries

    @discardableResult
    private func pollSnapshotAndAuxiliarySources(
        for tools: Set<AgentToolKind>,
        now: Date,
        baselineOnly: Bool,
        recentCreditCutoff: Date? = nil
    ) -> Bool {
        guard !tools.isEmpty else { return false }
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-Self.coldStartLookback)
        var changed = false

        func readIfChanged(_ url: URL) -> (data: Data, mod: Date)? {
            let std = url.resolvingSymlinksInPath().standardizedFileURL
            guard let mod = modificationDate(of: std), mod >= cutoff else { return nil }
            if lastSnapshotModTime[std] == mod { return nil }
            guard let data = try? Data(contentsOf: std), !data.isEmpty else { return nil }
            lastSnapshotModTime[std] = mod
            return (data, mod)
        }

        func effectiveBaselineOnly(for sample: TokenUsageSample) -> Bool {
            if baselineOnly { return true }
            if let recentCreditCutoff,
               voyageLedger.watermarks[sample.scopeKey] == nil,
               sample.timestamp < recentCreditCutoff {
                return true
            }
            return false
        }

        func ingestSnapshot(_ obs: SnapshotSessionObservation, for url: URL) {
            let std = url.resolvingSymlinksInPath().standardizedFileURL
            if let token = obs.tokenUsage, recordTokenUsage(token, baselineOnly: effectiveBaselineOnly(for: token)) {
                changed = true
            }
            if lastSnapshotSignature[std] != obs.signature {
                lastSnapshotSignature[std] = obs.signature
                tracker.ingest(obs.event)
                changed = true
            }
        }

        // 1. Continue CLI (~/.continue/sessions/<uuid>.json)
        if tools.contains(.continuecli),
           fm.fileExists(atPath: roots.continueSessions.path),
           let files = try? fm.contentsOfDirectory(at: roots.continueSessions, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
            for file in files where file.pathExtension == "json" {
                if let (data, mod) = readIfChanged(file),
                   let obs = ContinueSnapshotReader.parse(data: data, fileURL: file, fallbackTimestamp: mod) {
                    ingestSnapshot(obs, for: file)
                }
            }
        }

        // 2. Atlassian Rovo Dev (~/.rovodev/sessions/<uuid>/{session_context,metadata}.json)
        if tools.contains(.rovodev),
           fm.fileExists(atPath: roots.rovodevSessions.path),
           let dirs = try? fm.contentsOfDirectory(at: roots.rovodevSessions, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for dir in dirs {
                let ctxURL = dir.appendingPathComponent("session_context.json")
                if let (data, mod) = readIfChanged(ctxURL),
                   let obs = RovoDevSnapshotReader.parse(data: data, fileURL: ctxURL, fallbackTimestamp: mod) {
                    ingestSnapshot(obs, for: ctxURL)
                }
                let metaURL = dir.appendingPathComponent("metadata.json")
                if let (data, mod) = readIfChanged(metaURL),
                   let obs = RovoDevSnapshotReader.parse(data: data, fileURL: metaURL, fallbackTimestamp: mod),
                   let token = obs.tokenUsage,
                   recordTokenUsage(token, baselineOnly: effectiveBaselineOnly(for: token)) {
                    changed = true
                }
            }
        }

        // 3. Codebuff / Freebuff (~/.config/manicode/projects/<base>/chats/<id>/run-state.json)
        if tools.contains(.codebuff), fm.fileExists(atPath: roots.codebuffProjects.path) {
            for file in findRecentNamedFiles(in: roots.codebuffProjects, named: "run-state.json", since: cutoff, maxDepth: 4) {
                if let (data, mod) = readIfChanged(file),
                   let obs = CodebuffSnapshotReader.parseRunState(data: data, fileURL: file, fallbackTimestamp: mod) {
                    ingestSnapshot(obs, for: file)
                }
            }
        }

        // 4. Augment Auggie 0.x legacy JSON snapshots (~/.augment/sessions/*.json)
        if tools.contains(.auggie),
           fm.fileExists(atPath: roots.auggieSessions.path),
           let files = try? fm.contentsOfDirectory(at: roots.auggieSessions, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
            for file in files where file.pathExtension == "json" {
                if let (data, mod) = readIfChanged(file),
                   let obs = AuggieLegacySnapshotReader.parse(data: data, fileURL: file, fallbackTimestamp: mod) {
                    ingestSnapshot(obs, for: file)
                }
            }
        }

        // 5. Factory Droid .settings.json cumulative token usage
        if tools.contains(.droid), fm.fileExists(atPath: roots.droidSessions.path) {
            for file in findRecentFilesWithSuffix(in: roots.droidSessions, suffix: ".settings.json", since: cutoff, maxDepth: 4) {
                if let (data, mod) = readIfChanged(file) {
                    let sid = file.lastPathComponent.replacingOccurrences(of: ".settings.json", with: "")
                    if let sample = FactoryDroidParser.parseSettingsTokenUsage(data: data, sessionID: sid, timestamp: mod),
                       recordTokenUsage(sample, baselineOnly: effectiveBaselineOnly(for: sample)) {
                        changed = true
                    }
                }
            }
        }

        // 6. Mistral Vibe meta.json token usage
        if tools.contains(.vibe), fm.fileExists(atPath: roots.vibeUnifiedSessions.path) {
            for file in findRecentNamedFiles(in: roots.vibeUnifiedSessions, named: "meta.json", since: cutoff, maxDepth: 3) {
                if let (data, mod) = readIfChanged(file) {
                    let sid = file.deletingLastPathComponent().lastPathComponent
                    if let sample = MistralVibeParser.parseMetaTokenUsage(data: data, sessionID: sid, timestamp: mod),
                       recordTokenUsage(sample, baselineOnly: effectiveBaselineOnly(for: sample)) {
                        changed = true
                    }
                }
            }
        }

        // 7. OpenClaude real-time PID status JSONs (~/.openclaude/sessions/<pid>.json)
        if tools.contains(.openclaude),
           fm.fileExists(atPath: roots.openclaudeSessions.path),
           let files = try? fm.contentsOfDirectory(at: roots.openclaudeSessions, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
            for file in files where file.pathExtension == "json" {
                if let (data, mod) = readIfChanged(file),
                   let parsed = OpenClaudeStatusParser.parsePIDStatusJSON(
                       data: data,
                       fileURL: file,
                       fallbackTimestamp: mod,
                       pidAlive: { ProcessLivenessWatchdog.isProcessAlive($0) }
                   ) {
                    if let pid = parsed.pid { auxLivePIDOwners[parsed.event.key] = pid }
                    let sig = "openclaude:\(parsed.event.kind):\(Int64(parsed.event.timestamp.timeIntervalSince1970 * 1000))"
                    ingestSnapshot(SnapshotSessionObservation(event: parsed.event, signature: sig), for: file)
                }
            }
        }

        // 8. Autohand active-agents/*.json + sessions/*/metadata.json
        if tools.contains(.autohand) {
            if fm.fileExists(atPath: roots.autohandActiveAgents.path),
               let files = try? fm.contentsOfDirectory(at: roots.autohandActiveAgents, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
                for file in files where file.pathExtension == "json" {
                    if let (data, mod) = readIfChanged(file),
                       let obs = AutohandParser.parseActiveAgentJSON(
                           data: data,
                           fileURL: file,
                           fallbackTimestamp: mod,
                           pidAlive: { ProcessLivenessWatchdog.isProcessAlive($0) }
                       ) {
                        if let pid = obs.pid { auxLivePIDOwners[obs.event.key] = pid }
                        let sig = "autohand:\(obs.event.kind):\(Int64(obs.event.timestamp.timeIntervalSince1970 * 1000))"
                        ingestSnapshot(SnapshotSessionObservation(event: obs.event, signature: sig), for: file)
                    }
                }
            }
            if fm.fileExists(atPath: roots.autohandSessions.path) {
                for file in findRecentNamedFiles(in: roots.autohandSessions, named: "metadata.json", since: cutoff, maxDepth: 3) {
                    if let (data, mod) = readIfChanged(file) {
                        let sid = file.deletingLastPathComponent().lastPathComponent
                        if let sample = AutohandParser.parseMetadataTokenUsage(data: data, sessionID: sid, timestamp: mod),
                           recordTokenUsage(sample, baselineOnly: effectiveBaselineOnly(for: sample)) {
                            changed = true
                        }
                    }
                }
            }
        }

        // 9. Command Code session-messages/<uuid>.json
        if tools.contains(.commandcode),
           fm.fileExists(atPath: roots.commandcodeStatusDir.path),
           let files = try? fm.contentsOfDirectory(at: roots.commandcodeStatusDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
            for file in files where file.pathExtension == "json" {
                if let (data, mod) = readIfChanged(file),
                   let parsed = CommandCodeParser.parseSessionStatusJSON(
                       data: data,
                       fileURL: file,
                       fallbackTimestamp: mod,
                       pidAlive: { ProcessLivenessWatchdog.isProcessAlive($0) }
                   ) {
                    if let pid = parsed.pid { auxLivePIDOwners[parsed.event.key] = pid }
                    let sig = "commandcode:\(parsed.event.kind):\(Int64(parsed.event.timestamp.timeIntervalSince1970 * 1000))"
                    ingestSnapshot(SnapshotSessionObservation(event: parsed.event, signature: sig), for: file)
                }
            }
        }

        // 10. Live PID registries: Grok active_sessions.json, OMP session-owners, Jcode active_pids/streaming_pids
        if tools.contains(.grok),
           fm.fileExists(atPath: roots.grokActiveSessionsJSON.path),
           let data = try? Data(contentsOf: roots.grokActiveSessionsJSON) {
            for rec in GrokBuildParser.parseActiveSessions(data: data) where ProcessLivenessWatchdog.isProcessAlive(rec.pid) {
                auxLivePIDOwners[CanonicalSessionKey(tool: .grok, nativeSessionID: rec.sessionID)] = rec.pid
            }
        }
        if tools.contains(.omp),
           fm.fileExists(atPath: roots.ompOwners.path),
           let files = try? fm.contentsOfDirectory(at: roots.ompOwners, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for file in files {
                if let data = try? Data(contentsOf: file),
                   let pid = PiFamilyJSONLParser.parseOMPOwnerPID(data: data),
                   ProcessLivenessWatchdog.isProcessAlive(pid) {
                    let sid = file.deletingPathExtension().lastPathComponent
                    auxLivePIDOwners[CanonicalSessionKey(tool: .omp, nativeSessionID: sid)] = pid
                }
            }
        }
        if tools.contains(.jcode) {
            for (dir, isStreaming) in [(roots.jcodeStreamingPIDs, true), (roots.jcodeActivePIDs, false)] {
                guard fm.fileExists(atPath: dir.path),
                      let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                else { continue }
                for file in files {
                    guard let pid = JcodeParser.parsePIDEntry(fileURL: file),
                          ProcessLivenessWatchdog.isProcessAlive(pid)
                    else { continue }
                    let key = CanonicalSessionKey(tool: .jcode, nativeSessionID: "pid-\(pid)")
                    auxLivePIDOwners[key] = pid
                    let kind: RawEventKind = isStreaming ? .turnStarted : .sessionStarted
                    let sig = "jcode:\(pid):\(isStreaming)"
                    let std = file.resolvingSymlinksInPath().standardizedFileURL
                    if lastSnapshotSignature[std] != sig {
                        lastSnapshotSignature[std] = sig
                        tracker.ingest(RawAgentEvent(
                            key: key,
                            surface: .cli,
                            kind: kind,
                            timestamp: now,
                            signalOrigin: .passive,
                            hasLiveProcessHandle: true
                        ))
                        changed = true
                    }
                }
            }
        }

        return changed
    }

    @discardableResult
    private func pollOpenCodeFamilyDB(
        _ rawDBURL: URL,
        tool: AgentToolKind,
        cutoff: Date,
        now: Date,
        force: Bool,
        baselineOnly: Bool = false,
        recentCreditCutoff: Date? = nil
    ) -> Bool {
        let dbURL = rawDBURL.resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return false }
        let mod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL)
        guard force || mod != lastObservedDBModTime[dbURL] else { return false }
        if let mod { lastObservedDBModTime[dbURL] = mod }

        let observations = OpenCodeFamilySQLiteReader.readObservations(
            dbURL: dbURL,
            tool: tool,
            since: cutoff,
            now: now,
            pidAlive: { ProcessLivenessWatchdog.isProcessAlive($0) }
        )
        var changed = false
        for obs in observations {
            // Do not overwrite an active OpenCode 2 loopback approval/form prompt with DB working status.
            if tool == .opencode, openCodeServiceWaitingSig[obs.event.key] != nil {
                if let tokenSample = obs.tokenUsage {
                    let effBase = baselineOnly || (recentCreditCutoff != nil && voyageLedger.watermarks[tokenSample.scopeKey] == nil && tokenSample.timestamp < recentCreditCutoff!)
                    if recordTokenUsage(tokenSample, baselineOnly: effBase) {
                        changed = true
                    }
                }
                continue
            }
            if ingestSQLiteObservation(obs, baselineOnly: baselineOnly, recentCreditCutoff: recentCreditCutoff) {
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    private func ingestSQLiteObservation(
        _ obs: SQLiteSessionObservation,
        baselineOnly: Bool = false,
        recentCreditCutoff: Date? = nil
    ) -> Bool {
        if let pid = obs.ownerPID, pid > 0 {
            sqlitePIDOwners[obs.event.key] = pid
        } else if obs.event.hasLiveProcessHandle == false {
            sqlitePIDOwners.removeValue(forKey: obs.event.key)
        } else {
            switch obs.event.kind {
            case .turnCompleted, .turnFailed, .sessionEnded:
                sqlitePIDOwners.removeValue(forKey: obs.event.key)
            default:
                break
            }
        }
        var changed = false
        if let tokenSample = obs.tokenUsage {
            let effBaseline = baselineOnly
                || (recentCreditCutoff != nil
                    && voyageLedger.watermarks[tokenSample.scopeKey] == nil
                    && tokenSample.timestamp < recentCreditCutoff!)
            if recordTokenUsage(tokenSample, baselineOnly: effBaseline) {
                changed = true
            }
        }
        if lastSQLiteSignature[obs.event.key] != obs.signature {
            lastSQLiteSignature[obs.event.key] = obs.signature
            tracker.ingest(obs.event)
            changed = true
        }
        return changed
    }

    // MARK: - Token Voyage Ledger

    private static func defaultVoyageLedgerURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("WorkinOnIt", isDirectory: true)
            .appendingPathComponent("voyage-ledger.json", isDirectory: false)
    }

    @discardableResult
    private func recordTokenUsage(_ sample: TokenUsageSample, baselineOnly: Bool) -> Bool {
        let hadWatermark = voyageLedger.watermarks[sample.scopeKey] != nil
        let addedDistance = voyageLedger.record(sample, baselineOnly: baselineOnly)
        if addedDistance {
            tracker.setVoyage(voyageLedger.snapshot())
            voyageDirty = true
            scheduleVoyageSave()
            return true
        }
        if !hadWatermark && baselineOnly {
            voyageDirty = true
            scheduleVoyageSave()
        }
        return false
    }

    private func scheduleVoyageSave() {
        guard voyageSaveTask == nil else { return }
        voyageSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            await self.flushVoyageLedgerIfNeeded()
        }
    }

    private func flushVoyageLedgerIfNeeded() {
        voyageSaveTask?.cancel()
        voyageSaveTask = nil
        guard voyageDirty else { return }
        voyageDirty = false
        try? voyageLedger.save(to: voyageLedgerURL)
    }

    // MARK: - OpenCode 2 Loopback Service (~/.local/state/opencode/service.json)

    private func pollOpenCodeService(now: Date) async {
        let serviceURL = roots.opencodeServiceJSON.resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.fileExists(atPath: serviceURL.path),
              let cfgData = try? Data(contentsOf: serviceURL),
              let config = OpenCodeServiceParser.parseServiceConfig(data: cfgData),
              ProcessLivenessWatchdog.isProcessAlive(config.pid)
        else {
            if clearResolvedOpenCodeServiceStates(remainingKeys: [], activeKeys: [], now: now) {
                emitIfChanged(now: now, force: false)
            }
            return
        }

        let authCreds = Data("opencode:\(config.password)".utf8).base64EncodedString()
        let authHeader = "Basic \(authCreds)"

        async let approvalsData = fetchLoopbackEndpoint(config.url, path: "/api/permission/request", auth: authHeader)
        async let formsData = fetchLoopbackEndpoint(config.url, path: "/api/form", auth: authHeader)
        async let activeData = fetchLoopbackEndpoint(config.url, path: "/api/session/active", auth: authHeader)

        let (approvals, forms, active) = await (approvalsData, formsData, activeData)
        guard isRunning else { return }

        var pendingEvents: [RawAgentEvent] = []
        if let approvals {
            pendingEvents.append(contentsOf: OpenCodeServiceParser.parsePendingApprovalEvents(data: approvals, now: now))
        }
        if let forms {
            pendingEvents.append(contentsOf: OpenCodeServiceParser.parsePendingFormEvents(data: forms, now: now))
        }

        var nextActiveKeys: Set<CanonicalSessionKey> = []
        if let active {
            for sid in OpenCodeServiceParser.parseActiveSessionIDs(data: active) {
                nextActiveKeys.insert(CanonicalSessionKey(tool: .opencode, nativeSessionID: sid))
            }
        }

        var currentWaitingKeys: Set<CanonicalSessionKey> = []
        var changed = false
        for event in pendingEvents {
            currentWaitingKeys.insert(event.key)
            let sig = "\(event.kind)"
            if openCodeServiceWaitingSig[event.key] != sig {
                openCodeServiceWaitingSig[event.key] = sig
                tracker.ingest(event)
                changed = true
            }
        }

        if clearResolvedOpenCodeServiceStates(remainingKeys: currentWaitingKeys, activeKeys: nextActiveKeys, now: now) {
            changed = true
        }
        if changed {
            emitIfChanged(now: now, force: false)
        }
    }

    @discardableResult
    private func clearResolvedOpenCodeServiceStates(
        remainingKeys: Set<CanonicalSessionKey>,
        activeKeys: Set<CanonicalSessionKey>,
        now: Date
    ) -> Bool {
        openCodeServiceActiveKeys = activeKeys
        let resolvedKeys = Set(openCodeServiceWaitingSig.keys).subtracting(remainingKeys)
        guard !resolvedKeys.isEmpty else { return false }

        for key in resolvedKeys {
            openCodeServiceWaitingSig.removeValue(forKey: key)
            lastSQLiteSignature.removeValue(forKey: key)
        }
        let opencodeURL = roots.opencodeDB.resolvingSymlinksInPath().standardizedFileURL
        lastObservedDBModTime.removeValue(forKey: opencodeURL)
        let cutoff = now.addingTimeInterval(-Self.coldStartLookback)
        return pollOpenCodeFamilyDB(roots.opencodeDB, tool: .opencode, cutoff: cutoff, now: now, force: true)
    }

    private func fetchLoopbackEndpoint(_ baseURL: URL, path: String, auth: String) async -> Data? {
        guard let endpoint = URL(string: path, relativeTo: baseURL)?.absoluteURL else { return nil }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "GET"
        req.setValue(auth, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await loopbackSession.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    // MARK: - Reconciliation & Emission

    private func reconcileAndSweep(
        now: Date,
        activeTools: Set<AgentToolKind>,
        forceHandleProbe: Bool = false
    ) {
        let handleProbeTools: [AgentToolKind] = [.claude, .codex, .antigravity]
        let hasTrackedHandleFiles = fileToKey.values.contains { key in
            activeTools.contains(key.tool) && handleProbeTools.contains(key.tool)
        }

        // Prune cached live-handle keys for any tools no longer active
        cachedOpenFileLiveKeys = cachedOpenFileLiveKeys.filter { activeTools.contains($0.tool) }

        let shouldProbeHandles = hasTrackedHandleFiles && (
            forceHandleProbe || now.timeIntervalSince(lastOpenHandleProbeAt) >= Self.openHandleProbeInterval
        )
        if shouldProbeHandles {
            lastOpenHandleProbeAt = now
            var prefixes: [String] = []
            var targetPIDSet: Set<pid_t> = []
            if activeTools.contains(.claude) {
                prefixes.append(roots.claudeProjects.path)
                targetPIDSet.formUnion(latestPIDsByTool[.claude] ?? [])
            }
            if activeTools.contains(.codex) {
                prefixes.append(roots.codexSessions.path)
                targetPIDSet.formUnion(latestPIDsByTool[.codex] ?? [])
            }
            if activeTools.contains(.antigravity) {
                for agy in roots.antigravityRoots {
                    prefixes.append(agy.brain.path)
                }
                targetPIDSet.formUnion(latestPIDsByTool[.antigravity] ?? [])
            }
            let existingPrefixes = prefixes.filter { FileManager.default.fileExists(atPath: $0) }
            if !existingPrefixes.isEmpty && !targetPIDSet.isEmpty {
                let openPaths = ProcessLivenessWatchdog.openFilePaths(
                    under: existingPrefixes,
                    forPIDs: Array(targetPIDSet)
                )
                var freshKeys: Set<CanonicalSessionKey> = []
                for (url, key) in fileToKey where openPaths.contains(url.path) {
                    freshKeys.insert(key)
                }
                cachedOpenFileLiveKeys = freshKeys
            } else {
                cachedOpenFileLiveKeys.removeAll()
            }
        } else if !hasTrackedHandleFiles {
            cachedOpenFileLiveKeys.removeAll()
        }

        var liveKeys = cachedOpenFileLiveKeys

        for rec in qwenPIDRegistry.values where ProcessLivenessWatchdog.isProcessAlive(rec.pid) {
            liveKeys.insert(CanonicalSessionKey(tool: .qwen, nativeSessionID: rec.sessionID))
        }

        for (key, pid) in sqlitePIDOwners {
            if ProcessLivenessWatchdog.isProcessAlive(pid) {
                liveKeys.insert(key)
            } else {
                sqlitePIDOwners.removeValue(forKey: key)
            }
        }

        for (key, pid) in auxLivePIDOwners {
            if ProcessLivenessWatchdog.isProcessAlive(pid) {
                liveKeys.insert(key)
            } else {
                auxLivePIDOwners.removeValue(forKey: key)
            }
        }

        liveKeys.formUnion(openCodeServiceActiveKeys)

        tracker.reconcileLiveHandles(liveKeys: liveKeys, now: now)
        tracker.sweep(now: now)
    }

    private func emitIfChanged(now: Date, force: Bool) {
        let snapshot = tracker.snapshot(now: now)
        if force || lastEmittedRevision != snapshot.revision {
            lastEmittedRevision = snapshot.revision
            onSnapshot(snapshot)
        }
    }

    // MARK: - Path Discovery Helpers

    private func standardizedPrefix(_ url: URL) -> String {
        let std = url.resolvingSymlinksInPath().standardizedFileURL.path
        return std.hasSuffix("/") ? std : std + "/"
    }

    private func isSupportedLogFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasSuffix(".jsonl") else { return false }
        if AntigravityTranscriptParser.isBackupPath(url) { return false }

        let path = url.path
        if path.hasPrefix(standardizedPrefix(roots.claudeProjects)) {
            return true
        }
        if path.hasPrefix(standardizedPrefix(roots.codexSessions)) {
            return name.hasPrefix("rollout-")
        }
        if roots.antigravityRoots.contains(where: { path.hasPrefix(standardizedPrefix($0.brain)) }) {
            return name == "transcript.jsonl"
        }
        if path.hasPrefix(standardizedPrefix(roots.copilotSessions)) {
            return true
        }
        if roots.geminiTmpRoots.contains(where: { path.hasPrefix(standardizedPrefix($0)) }) {
            return path.contains("/chats/")
        }
        if path.hasPrefix(standardizedPrefix(roots.qwenProjects)) {
            return path.contains("/chats/")
        }
        if path.hasPrefix(standardizedPrefix(roots.kimiCodeSessions))
            || path.hasPrefix(standardizedPrefix(roots.kimiLegacySessions)) {
            return name == "wire.jsonl"
        }
        if path.hasPrefix(standardizedPrefix(roots.cursorProjects)) {
            return path.contains("/agent-transcripts/")
        }
        // Wave 2 + Wave 3 JSONL files
        if path.hasPrefix(standardizedPrefix(roots.piSessions))
            || roots.ompSessions.contains(where: { path.hasPrefix(standardizedPrefix($0)) })
            || path.hasPrefix(standardizedPrefix(roots.droidSessions))
            || path.hasPrefix(standardizedPrefix(roots.qoderProjects))
            || path.hasPrefix(standardizedPrefix(roots.qoderCNProjects))
            || path.hasPrefix(standardizedPrefix(roots.codebuddyProjects))
            || path.hasPrefix(standardizedPrefix(roots.auggieSessions))
            || path.hasPrefix(standardizedPrefix(roots.openclaudeProjects))
            || path.hasPrefix(standardizedPrefix(roots.primeSessions))
            || path.hasPrefix(standardizedPrefix(roots.commandcodeProjects)) {
            return true
        }
        if roots.kiroSessions.contains(where: { path.hasPrefix(standardizedPrefix($0)) }) {
            return name == "messages.jsonl" || path.contains("/cli/")
        }
        if path.hasPrefix(standardizedPrefix(roots.museSessions)) {
            return name == "session.jsonl"
        }
        if path.hasPrefix(standardizedPrefix(roots.grokSessions)) {
            return name == "events.jsonl" || name == "updates.jsonl"
        }
        if path.hasPrefix(standardizedPrefix(roots.traeSessions)) {
            return name.hasPrefix("rollout-")
        }
        if path.hasPrefix(standardizedPrefix(roots.devinSessions)) {
            return name == "log.jsonl"
        }
        if path.hasPrefix(standardizedPrefix(roots.vibeUnifiedSessions)) {
            return name == "tool-calls.jsonl"
        }
        if path.hasPrefix(standardizedPrefix(roots.reasonixProjects)) {
            return ReasonixParser.isSupportedSessionFile(name)
        }
        if path.hasPrefix(standardizedPrefix(roots.primeDaemonWorkers)) {
            return name.hasSuffix(".recovery.jsonl")
        }
        if path.hasPrefix(standardizedPrefix(roots.jcodeSessions)) {
            return name.hasSuffix(".journal.jsonl")
        }
        if path.hasPrefix(standardizedPrefix(roots.anteSessions)) {
            return name == "events.jsonl"
        }
        return false
    }

    private func findRecentJSONL(in root: URL, since cutoff: Date, maxDepth: Int) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        let rootDepth = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents.count
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var results: [URL] = []
        for case let item as URL in enumerator {
            let depth = item.resolvingSymlinksInPath().standardizedFileURL.pathComponents.count - rootDepth
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            guard item.pathExtension == "jsonl" else { continue }
            guard let values = try? item.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified >= cutoff
            else { continue }
            let standardized = item.resolvingSymlinksInPath().standardizedFileURL
            if isSupportedLogFile(standardized) {
                results.append(standardized)
            }
        }
        return results
    }

    private func findRecentNamedFiles(in root: URL, named filename: String, since cutoff: Date, maxDepth: Int) -> [URL] {
        findRecentMatchingFiles(in: root, since: cutoff, maxDepth: maxDepth) { $0.lastPathComponent == filename }
    }

    private func findRecentFilesWithSuffix(in root: URL, suffix: String, since cutoff: Date, maxDepth: Int) -> [URL] {
        findRecentMatchingFiles(in: root, since: cutoff, maxDepth: maxDepth) { $0.lastPathComponent.hasSuffix(suffix) }
    }

    private func findRecentMatchingFiles(
        in root: URL,
        since cutoff: Date,
        maxDepth: Int,
        matches: (URL) -> Bool
    ) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        let rootDepth = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents.count
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var results: [URL] = []
        for case let item as URL in enumerator {
            let depth = item.resolvingSymlinksInPath().standardizedFileURL.pathComponents.count - rootDepth
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            guard matches(item) else { continue }
            guard let values = try? item.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified >= cutoff
            else { continue }
            results.append(item.resolvingSymlinksInPath().standardizedFileURL)
        }
        return results
    }

    private func findRecentAntigravityTranscripts(in brainRoot: URL, since cutoff: Date) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: brainRoot.path) else { return [] }
        let rootDepth = brainRoot.resolvingSymlinksInPath().standardizedFileURL.pathComponents.count
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(
            at: brainRoot,
            includingPropertiesForKeys: keys,
            options: []
        ) else { return [] }

        var results: [URL] = []
        let maxDepth = 7
        for case let item as URL in enumerator {
            let standardized = item.resolvingSymlinksInPath().standardizedFileURL
            if AntigravityTranscriptParser.isBackupPath(standardized) {
                enumerator.skipDescendants()
                continue
            }
            let depth = standardized.pathComponents.count - rootDepth
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            guard standardized.lastPathComponent == "transcript.jsonl" else { continue }
            guard let values = try? item.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified >= cutoff
            else { continue }
            results.append(standardized)
        }
        return results
    }

    private func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
