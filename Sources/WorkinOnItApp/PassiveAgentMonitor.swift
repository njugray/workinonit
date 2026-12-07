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

/// Phase 1 zero-touch passive monitor for Claude Code, OpenAI Codex, and Antigravity.
/// Never writes to or modifies any external agent configuration or scripts.
actor PassiveAgentMonitor {
    private struct MonitoredRoots: Sendable {
        let claudeProjects: URL
        let codexSessions: URL
        let antigravityBrain: URL
        let antigravityWorkspaceCache: URL

        static func defaultRoots(environment: [String: String] = ProcessInfo.processInfo.environment) -> MonitoredRoots {
            let home = FileManager.default.homeDirectoryForCurrentUser

            let claudeBase: URL
            if let override = environment["CLAUDE_CONFIG_DIR"], !override.isEmpty {
                claudeBase = URL(fileURLWithPath: override, isDirectory: true)
            } else {
                claudeBase = home.appendingPathComponent(".claude", isDirectory: true)
            }

            let codexBase: URL
            if let override = environment["CODEX_HOME"], !override.isEmpty {
                codexBase = URL(fileURLWithPath: override, isDirectory: true)
            } else {
                codexBase = home.appendingPathComponent(".codex", isDirectory: true)
            }

            let antigravityBase = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)

            return MonitoredRoots(
                claudeProjects: claudeBase.appendingPathComponent("projects", isDirectory: true),
                codexSessions: codexBase.appendingPathComponent("sessions", isDirectory: true),
                antigravityBrain: antigravityBase.appendingPathComponent("brain", isDirectory: true),
                antigravityWorkspaceCache: antigravityBase.appendingPathComponent("cache/last_conversations.json")
            )
        }
    }

    private static let coldStartLookback: TimeInterval = 30 * 60
    private static let watchdogInterval: Duration = .seconds(5)

    private let roots: MonitoredRoots
    private let onSnapshot: @Sendable (AgentStatusSnapshot) -> Void

    private var tracker = SessionTracker(privacyLevel: .strict)
    private var tailer = IncrementalFileTailer()
    private var watcher: FSEventsWatcher?
    private var periodicTask: Task<Void, Never>?
    private var isRunning = false

    private var fileToKey: [URL: CanonicalSessionKey] = [:]
    private var codexKnownSessionID: [URL: String] = [:]
    private var codexKnownSurface: [URL: AgentSurface] = [:]
    private var antigravityWorkspaces: [String: String] = [:]
    private var lastEmittedRevision: UInt64?

    init(onSnapshot: @escaping @Sendable (AgentStatusSnapshot) -> Void) {
        self.roots = MonitoredRoots.defaultRoots()
        self.onSnapshot = onSnapshot
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        let newWatcher = FSEventsWatcher { [weak self] paths in
            guard let self else { return }
            Task { await self.handleChangedPaths(paths) }
        }
        watcher = newWatcher

        refreshSourcesAndWatcher()
        coldStartScan()
        reconcileAndSweep(now: .now)
        emitIfChanged(now: .now, force: true)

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
    }

    private func periodicTick() {
        guard isRunning else { return }
        refreshSourcesAndWatcher()
        reconcileAndSweep(now: .now)
        emitIfChanged(now: .now, force: false)
    }

    private func refreshSourcesAndWatcher() {
        let fm = FileManager.default
        var existingDirectories: [String] = []
        var items: [CollectorSourceItem] = []

        if fm.fileExists(atPath: roots.claudeProjects.path) {
            existingDirectories.append(roots.claudeProjects.path)
            items.append(CollectorSourceItem(
                tool: .claude,
                displayName: AgentToolKind.claude.defaultDisplayName,
                status: .passiveOnly,
                mode: .passive
            ))
        }
        if fm.fileExists(atPath: roots.codexSessions.path) {
            existingDirectories.append(roots.codexSessions.path)
            items.append(CollectorSourceItem(
                tool: .codex,
                displayName: AgentToolKind.codex.defaultDisplayName,
                status: .passiveOnly,
                mode: .passive
            ))
        }
        if fm.fileExists(atPath: roots.antigravityBrain.path) {
            existingDirectories.append(roots.antigravityBrain.path)
            items.append(CollectorSourceItem(
                tool: .antigravity,
                displayName: AgentToolKind.antigravity.defaultDisplayName,
                status: .passiveOnly,
                mode: .passive
            ))
            antigravityWorkspaces = AntigravityTranscriptParser.loadConversationWorkspaces(
                from: roots.antigravityWorkspaceCache
            )
        }

        tracker.setSources(CollectorSourcesStatus(
            hasConfiguredSource: !items.isEmpty,
            items: items
        ))
        watcher?.updateWatchedPaths(existingDirectories)
    }

    private func coldStartScan() {
        let cutoff = Date.now.addingTimeInterval(-Self.coldStartLookback)
        var recentFiles: [URL] = []
        recentFiles.append(contentsOf: findRecentJSONL(in: roots.claudeProjects, since: cutoff, maxDepth: 3))
        recentFiles.append(contentsOf: findRecentJSONL(in: roots.codexSessions, since: cutoff, maxDepth: 5))
        recentFiles.append(contentsOf: findRecentAntigravityTranscripts(in: roots.antigravityBrain, since: cutoff))

        for fileURL in recentFiles {
            ingestFile(fileURL, now: .now)
        }
    }

    private func handleChangedPaths(_ paths: [String]) {
        guard isRunning else { return }
        let now = Date.now
        var touched = false
        for rawPath in paths {
            let url = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().standardizedFileURL
            guard isSupportedLogFile(url) else { continue }
            if ingestFile(url, now: now) {
                touched = true
            }
        }
        if touched {
            emitIfChanged(now: now, force: false)
        }
    }

    @discardableResult
    private func ingestFile(_ fileURL: URL, now: Date) -> Bool {
        let standardized = fileURL.resolvingSymlinksInPath().standardizedFileURL
        let lines = tailer.readNewLines(from: standardized)
        guard !lines.isEmpty else { return false }

        let fallbackTime = modificationDate(of: standardized) ?? now
        var ingestedAny = false

        let claudePrefix = roots.claudeProjects.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let codexPrefix = roots.codexSessions.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let agyPrefix = roots.antigravityBrain.resolvingSymlinksInPath().standardizedFileURL.path + "/"

        for line in lines {
            let event: RawAgentEvent?
            if standardized.path.hasPrefix(claudePrefix) {
                event = ClaudeTranscriptParser.parse(line: line, fileURL: standardized, fallbackTimestamp: fallbackTime)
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
            } else if standardized.path.hasPrefix(agyPrefix) {
                let convID = AntigravityTranscriptParser.conversationID(from: standardized)
                let workspace = convID.flatMap { antigravityWorkspaces[$0] }
                event = AntigravityTranscriptParser.parse(
                    line: line,
                    fileURL: standardized,
                    workspacePath: workspace,
                    fallbackTimestamp: fallbackTime
                )
            } else {
                event = nil
            }

            if let event {
                fileToKey[standardized] = event.key
                tracker.ingest(event)
                ingestedAny = true
            }
        }

        return ingestedAny
    }

    private func reconcileAndSweep(now: Date) {
        let prefixes = [
            roots.claudeProjects.path,
            roots.codexSessions.path,
            roots.antigravityBrain.path,
        ].filter { FileManager.default.fileExists(atPath: $0) }

        if !prefixes.isEmpty && !fileToKey.isEmpty {
            let openPaths = ProcessLivenessWatchdog.openFilePaths(under: prefixes)
            var liveKeys: Set<CanonicalSessionKey> = []
            for (url, key) in fileToKey {
                if openPaths.contains(url.path) {
                    liveKeys.insert(key)
                }
            }
            // Only apply live-handle demotion for tools that keep transcript files open while running
            // (Claude/Codex/Antigravity may close/reopen handles briefly between writes, so reconcile
            // only demotes handles that were previously confirmed live and have now vanished).
            tracker.reconcileLiveHandles(liveKeys: liveKeys, now: now)
        }

        tracker.sweep(now: now)
    }

    private func emitIfChanged(now: Date, force: Bool) {
        let snapshot = tracker.snapshot(now: now)
        if force || lastEmittedRevision != snapshot.revision {
            lastEmittedRevision = snapshot.revision
            onSnapshot(snapshot)
        }
    }

    private func isSupportedLogFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasSuffix(".jsonl") else { return false }
        if AntigravityTranscriptParser.isBackupPath(url) { return false }

        let path = url.path
        let claudePrefix = roots.claudeProjects.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let codexPrefix = roots.codexSessions.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let agyPrefix = roots.antigravityBrain.resolvingSymlinksInPath().standardizedFileURL.path + "/"

        if path.hasPrefix(claudePrefix) {
            return true
        }
        if path.hasPrefix(codexPrefix) {
            return name.hasPrefix("rollout-")
        }
        if path.hasPrefix(agyPrefix) {
            return name == "transcript.jsonl"
        }
        return false
    }

    private func findRecentJSONL(in root: URL, since cutoff: Date, maxDepth: Int) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        let rootDepth = root.standardizedFileURL.pathComponents.count
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var results: [URL] = []
        for case let item as URL in enumerator {
            let depth = item.standardizedFileURL.pathComponents.count - rootDepth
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

    private func findRecentAntigravityTranscripts(in brainRoot: URL, since cutoff: Date) -> [URL] {
        let fm = FileManager.default
        guard let conversations = try? fm.contentsOfDirectory(
            at: brainRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var results: [URL] = []
        for convDir in conversations {
            let transcript = convDir
                .appendingPathComponent(".system_generated/logs/transcript.jsonl")
                .resolvingSymlinksInPath()
                .standardizedFileURL
            guard let modified = modificationDate(of: transcript), modified >= cutoff else { continue }
            results.append(transcript)
        }
        return results
    }

    private func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
