#if ENABLE_PERF_DIAGNOSTICS

import AppKit
import Darwin
import Foundation
import Metal
import os
import WorkinOnItCore

/// Opt-in, pre-release performance diagnostics subsystem.
/// Only active when explicitly enabled by the user AND while the screensaver is running.
/// Writes structured 1-second JSONL telemetry and an automatic Markdown session summary to:
/// `~/Library/Application Support/WorkinOnIt/Diagnostics/`
@MainActor
final class PerfDiagnosticsController: NSObject {
    static let shared = PerfDiagnosticsController()

    /// Thread-safe mirror of the active session recorder so per-display Metal render queues
    /// can attach probes without hopping onto `@MainActor`.
    nonisolated private static let activeRecorderSlot = OSAllocatedUnfairLock<PerfSessionRecorder?>(initialState: nil)

    private static let enabledDefaultsKey = "perfDiagnostics.enabled.v1"
    private static let maxRetainedSessions = 20

    private var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledDefaultsKey)
            updateMenuState()
        }
    }

    private var screensaverActive = false
    private var currentTopology: DisplayTopology?
    private var activeRecorder: PerfSessionRecorder? {
        didSet {
            let current = activeRecorder
            Self.activeRecorderSlot.withLock { $0 = current }
        }
    }
    private var lastSummaryURL: URL?
    private var lastJSONLURL: URL?

    // Menu items (owned purely by diagnostics subsystem)
    private weak var toggleItem: NSMenuItem?
    private weak var statusItem: NSMenuItem?
    private weak var revealLatestItem: NSMenuItem?
    private weak var copyPathItem: NSMenuItem?

    private override init() {
        self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        super.init()
    }

    var diagnosticsDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("WorkinOnIt", isDirectory: true)
            .appendingPathComponent("Diagnostics", isDirectory: true)
    }

    func attachMenuItems(to menu: NSMenu) {
        menu.addItem(.separator())

        let sectionHeader = NSMenuItem(
            title: AppLocalization.text(zh: "性能诊断 (Beta)", en: "Performance Diagnostics (Beta)"),
            action: nil,
            keyEquivalent: ""
        )
        sectionHeader.isEnabled = false
        menu.addItem(sectionHeader)

        let toggle = NSMenuItem(
            title: AppLocalization.text(zh: "屏保运行时采集性能数据", en: "Record Performance While Screensaver Active"),
            action: #selector(toggleDiagnosticsEnabled),
            keyEquivalent: ""
        )
        toggle.target = self
        menu.addItem(toggle)

        let status = NSMenuItem(
            title: AppLocalization.text(zh: "状态：未开启", en: "Status: Disabled"),
            action: nil,
            keyEquivalent: ""
        )
        status.isEnabled = false
        menu.addItem(status)

        menu.addItem(.separator())

        let openFolder = NSMenuItem(
            title: AppLocalization.text(zh: "打开诊断目录…", en: "Open Diagnostics Folder…"),
            action: #selector(openDiagnosticsFolder),
            keyEquivalent: ""
        )
        openFolder.target = self
        menu.addItem(openFolder)

        let revealLatest = NSMenuItem(
            title: AppLocalization.text(zh: "在访达中显示最新报告…", en: "Reveal Latest Report in Finder…"),
            action: #selector(revealLatestReport),
            keyEquivalent: ""
        )
        revealLatest.target = self
        menu.addItem(revealLatest)

        let copyPath = NSMenuItem(
            title: AppLocalization.text(zh: "复制最新报告路径", en: "Copy Latest Report Path"),
            action: #selector(copyLatestReportPath),
            keyEquivalent: ""
        )
        copyPath.target = self
        menu.addItem(copyPath)

        self.toggleItem = toggle
        self.statusItem = status
        self.revealLatestItem = revealLatest
        self.copyPathItem = copyPath
        refreshLatestReportFromDiskIfNeeded()
        updateMenuState()
    }

    private var existingLatestReportURL: URL? {
        if let summary = lastSummaryURL, FileManager.default.fileExists(atPath: summary.path) {
            return summary
        }
        if let jsonl = lastJSONLURL, FileManager.default.fileExists(atPath: jsonl.path) {
            return jsonl
        }
        return nil
    }

    private func refreshLatestReportFromDiskIfNeeded() {
        guard existingLatestReportURL == nil else { return }
        let dir = diagnosticsDirectoryURL
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let sorted = files
            .filter { $0.lastPathComponent.hasPrefix("perf-") && ($0.lastPathComponent.hasSuffix("-summary.md") || $0.pathExtension == "jsonl") }
            .sorted { lhs, rhs in
                let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }
        if let latestSummary = sorted.first(where: { $0.lastPathComponent.hasSuffix("-summary.md") }) {
            lastSummaryURL = latestSummary
        }
        if let latestJSONL = sorted.first(where: { $0.pathExtension == "jsonl" }) {
            lastJSONLURL = latestJSONL
        }
    }

    func handleScreensaverStarted(topology: DisplayTopology) {
        screensaverActive = true
        currentTopology = topology
        if isEnabled {
            startRecordingIfNeeded(topology: topology)
        }
        updateMenuState()
    }

    func handleScreensaverTopologyChanged(_ topology: DisplayTopology) {
        currentTopology = topology
        activeRecorder?.updateTopology(topology)
    }

    func handleScreensaverStopped() {
        screensaverActive = false
        currentTopology = nil
        stopRecordingIfNeeded()
        updateMenuState()
    }

    nonisolated static func recordSkippedFrameNonisolated(
        displayID: String,
        isHero: Bool,
        pixelWidth: Int,
        pixelHeight: Int
    ) {
        guard let recorder = activeRecorderSlot.withLock({ $0 }) else { return }
        recorder.recordSkippedFrame(
            displayID: displayID,
            isHero: isHero,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
    }

    nonisolated static func attachFrameProbeNonisolated(
        to commandBuffer: MTLCommandBuffer,
        device: MTLDevice,
        displayID: String,
        isHero: Bool,
        pixelWidth: Int,
        pixelHeight: Int,
        submitUptime: TimeInterval,
        autoRotate: Bool,
        zoom: Float,
        vesselCount: Int
    ) {
        guard let recorder = activeRecorderSlot.withLock({ $0 }) else { return }
        recorder.attachFrameProbe(
            to: commandBuffer,
            device: device,
            displayID: displayID,
            isHero: isHero,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            submitUptime: submitUptime,
            autoRotate: autoRotate,
            zoom: zoom,
            vesselCount: vesselCount
        )
    }

    // MARK: - Actions

    @objc private func toggleDiagnosticsEnabled() {
        isEnabled.toggle()
        if isEnabled {
            if screensaverActive, let topology = currentTopology {
                startRecordingIfNeeded(topology: topology)
            }
        } else {
            stopRecordingIfNeeded()
        }
        updateMenuState()
    }

    @objc private func openDiagnosticsFolder() {
        let dir = diagnosticsDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func revealLatestReport() {
        refreshLatestReportFromDiskIfNeeded()
        guard let target = existingLatestReportURL else {
            openDiagnosticsFolder()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    @objc private func copyLatestReportPath() {
        refreshLatestReportFromDiskIfNeeded()
        guard let target = existingLatestReportURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(target.path, forType: .string)
    }

    // MARK: - Session Control

    private func startRecordingIfNeeded(topology: DisplayTopology) {
        guard activeRecorder == nil else { return }
        let dir = diagnosticsDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Self.pruneOldReports(in: dir, keepSessions: Self.maxRetainedSessions)

        let recorder = PerfSessionRecorder(
            directoryURL: dir,
            topology: topology,
            onStatusTick: { [weak self] sampleCount, lastLine in
                Task { @MainActor [weak self] in
                    guard let self, self.activeRecorder != nil else { return }
                    self.statusItem?.title = AppLocalization.text(
                        zh: "采集中 · \(sampleCount)s (\(lastLine))",
                        en: "Recording · \(sampleCount)s (\(lastLine))"
                    )
                    self.revealLatestItem?.isEnabled = true
                    self.copyPathItem?.isEnabled = true
                }
            }
        )
        recorder.start()
        activeRecorder = recorder
        lastJSONLURL = recorder.jsonlURL
        lastSummaryURL = recorder.summaryURL
    }

    private func stopRecordingIfNeeded() {
        guard let recorder = activeRecorder else { return }
        activeRecorder = nil
        lastJSONLURL = recorder.jsonlURL
        lastSummaryURL = recorder.summaryURL
        recorder.stop { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateMenuState()
            }
        }
    }

    private func updateMenuState() {
        toggleItem?.state = isEnabled ? .on : .off
        let hasReport = existingLatestReportURL != nil
        revealLatestItem?.isEnabled = hasReport
        copyPathItem?.isEnabled = hasReport

        if activeRecorder != nil {
            statusItem?.title = AppLocalization.text(
                zh: "采集中 · 正在启动…",
                en: "Recording · starting…"
            )
        } else if isEnabled {
            statusItem?.title = AppLocalization.text(
                zh: "状态：待机（启动屏保后自动采集）",
                en: "Status: Standby (starts when screensaver runs)"
            )
        } else {
            statusItem?.title = AppLocalization.text(
                zh: "状态：未开启",
                en: "Status: Disabled"
            )
        }
    }

    private static func pruneOldReports(in dir: URL, keepSessions: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let jsonls = files
            .filter { $0.lastPathComponent.hasPrefix("perf-") && $0.pathExtension == "jsonl" }
            .sorted { lhs, rhs in
                let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }

        guard jsonls.count >= keepSessions else { return }
        for stale in jsonls.dropFirst(max(0, keepSessions - 1)) {
            try? fm.removeItem(at: stale)
            let stem = stale.deletingPathExtension().lastPathComponent
            let summary = dir.appendingPathComponent("\(stem)-summary.md")
            try? fm.removeItem(at: summary)
        }
    }
}

// MARK: - Lock-Protected Background Session Recorder (Non-MainActor Safe for Metal Completion Handlers)

private final class PerfSessionRecorder: @unchecked Sendable {
    private struct DisplayWindowBucket {
        var displayID: String
        var isHero: Bool
        var pixelWidth: Int
        var pixelHeight: Int
        var lastSubmitUptime: TimeInterval = 0
        var frameIntervalsMs: [Double] = []
        var gpuDurationsMs: [Double] = []
        var kernelDurationsMs: [Double] = []
        var jankFrames: Int = 0
        var severeJankFrames: Int = 0
        var skippedSlots: Int = 0
        var completedFrames: Int = 0
    }

    private struct DisplaySessionTotals {
        var displayID: String
        var isHero: Bool
        var pixelWidth: Int
        var pixelHeight: Int
        var sampleSeconds: Int = 0
        var fpsSum: Double = 0
        var minFPS: Double = .greatestFiniteMagnitude
        var frameMsSamples: [Double] = []
        var gpuMsSamples: [Double] = []
        var totalJank: Int = 0
        var totalSevereJank: Int = 0
        var totalSkipped: Int = 0
    }

    let jsonlURL: URL
    let summaryURL: URL

    private let onStatusTick: @Sendable (Int, String) -> Void
    private let ioQueue = DispatchQueue(label: "io.github.njugray.workinonit.perfdiag", qos: .utility)
    private let lock = NSLock()

    private var timer: DispatchSourceTimer?
    private var fileHandle: FileHandle?
    private var isStopped = false

    private let sessionStartDate = Date()
    private let sessionStartUptime = ProcessInfo.processInfo.systemUptime
    private var lastSampleUptime: TimeInterval = ProcessInfo.processInfo.systemUptime

    // Protected by `lock`
    private var displayBuckets: [String: DisplayWindowBucket] = [:]
    private var latestAutoRotate = false
    private var latestZoom: Float = 1.0
    private var latestVesselCount = 0
    private var latestGPUName: String = "Apple Metal GPU"
    private var latestGPUAllocatedBytes: Int = 0
    private var latestGPUMaxWorkingSetBytes: UInt64 = 0
    private var topologySnapshot: DisplayTopology

    // Owned strictly by `ioQueue`
    private var sampleIndex = 0
    private var prevCPUTimeSec: Double = 0
    private var prevIdleWakeups: UInt64 = 0
    private var prevInterruptWakeups: UInt64 = 0
    private var prevDiskReadBytes: UInt64 = 0
    private var prevDiskWriteBytes: UInt64 = 0
    private var cpuSamples: [Double] = []
    private var memFootprintSamples: [Double] = []
    private var gpuPressureSamples: [Double] = []
    private var gpuVRAMSampleMB: [Double] = []
    private var fdSamples: [Int] = []
    private var peakThermalRank = 0
    private var displayTotals: [String: DisplaySessionTotals] = [:]

    init(
        directoryURL: URL,
        topology: DisplayTopology,
        onStatusTick: @escaping @Sendable (Int, String) -> Void
    ) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: sessionStartDate)

        self.jsonlURL = directoryURL.appendingPathComponent("perf-\(stamp).jsonl")
        self.summaryURL = directoryURL.appendingPathComponent("perf-\(stamp)-summary.md")
        self.topologySnapshot = topology
        self.onStatusTick = onStatusTick
    }

    func start() {
        ioQueue.async { [self] in
            let fm = FileManager.default
            fm.createFile(atPath: jsonlURL.path, contents: nil)
            fileHandle = try? FileHandle(forWritingTo: jsonlURL)

            let baseline = Self.readProcessCounters()
            prevCPUTimeSec = baseline.cpuTimeSec
            prevIdleWakeups = baseline.idleWakeups
            prevInterruptWakeups = baseline.interruptWakeups
            prevDiskReadBytes = baseline.diskReadBytes
            prevDiskWriteBytes = baseline.diskWriteBytes
            lastSampleUptime = ProcessInfo.processInfo.systemUptime

            writeSessionStartRecord()

            let t = DispatchSource.makeTimerSource(queue: ioQueue)
            t.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(50))
            t.setEventHandler { [weak self] in
                self?.captureSampleTick()
            }
            timer = t
            t.resume()
        }
    }

    func stop(onFinished: (@Sendable () -> Void)? = nil) {
        lock.lock()
        if isStopped {
            lock.unlock()
            onFinished?()
            return
        }
        isStopped = true
        lock.unlock()

        ioQueue.async { [self] in
            timer?.cancel()
            timer = nil
            // Capture final partial window if >= 0.35s elapsed since last tick
            if ProcessInfo.processInfo.systemUptime - lastSampleUptime >= 0.35 {
                captureSampleTick()
            }
            writeSessionEndAndSummary()
            try? fileHandle?.synchronize()
            try? fileHandle?.close()
            fileHandle = nil
            onFinished?()
        }
    }

    func updateTopology(_ topology: DisplayTopology) {
        lock.lock()
        topologySnapshot = topology
        lock.unlock()
    }

    func recordSkippedFrame(displayID: String, isHero: Bool, pixelWidth: Int, pixelHeight: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped else { return }
        var bucket = displayBuckets[displayID] ?? DisplayWindowBucket(
            displayID: displayID,
            isHero: isHero,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
        bucket.isHero = isHero
        bucket.pixelWidth = pixelWidth
        bucket.pixelHeight = pixelHeight
        bucket.skippedSlots += 1
        displayBuckets[displayID] = bucket
    }

    /// Non-isolated so the Metal completion closure NEVER inherits `@MainActor` isolation.
    func attachFrameProbe(
        to commandBuffer: MTLCommandBuffer,
        device: MTLDevice,
        displayID: String,
        isHero: Bool,
        pixelWidth: Int,
        pixelHeight: Int,
        submitUptime: TimeInterval,
        autoRotate: Bool,
        zoom: Float,
        vesselCount: Int
    ) {
        lock.lock()
        if isStopped {
            lock.unlock()
            return
        }
        var bucket = displayBuckets[displayID] ?? DisplayWindowBucket(
            displayID: displayID,
            isHero: isHero,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
        bucket.isHero = isHero
        bucket.pixelWidth = pixelWidth
        bucket.pixelHeight = pixelHeight
        if bucket.lastSubmitUptime > 0 {
            let dtMs = (submitUptime - bucket.lastSubmitUptime) * 1000.0
            if dtMs >= 0.5 && dtMs <= 500.0 {
                bucket.frameIntervalsMs.append(dtMs)
                if dtMs > 22.0 { bucket.jankFrames += 1 }
                if dtMs > 35.0 { bucket.severeJankFrames += 1 }
            }
        }
        bucket.lastSubmitUptime = submitUptime
        displayBuckets[displayID] = bucket

        latestAutoRotate = autoRotate
        latestZoom = zoom
        latestVesselCount = vesselCount
        latestGPUName = device.name
        latestGPUAllocatedBytes = device.currentAllocatedSize
        latestGPUMaxWorkingSetBytes = device.recommendedMaxWorkingSetSize
        lock.unlock()

        commandBuffer.addCompletedHandler { [weak self] completedBuffer in
            guard let self else { return }
            let gpuStart = completedBuffer.gpuStartTime
            let gpuEnd = completedBuffer.gpuEndTime
            let kernStart = completedBuffer.kernelStartTime
            let kernEnd = completedBuffer.kernelEndTime
            let gpuMs = (gpuEnd > gpuStart && gpuStart > 0) ? (gpuEnd - gpuStart) * 1000.0 : -1.0
            let kernMs = (kernEnd > kernStart && kernStart > 0) ? (kernEnd - kernStart) * 1000.0 : -1.0
            self.recordGPUCompletion(displayID: displayID, gpuMs: gpuMs, kernelMs: kernMs)
        }
    }

    private func recordGPUCompletion(displayID: String, gpuMs: Double, kernelMs: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped, var bucket = displayBuckets[displayID] else { return }
        bucket.completedFrames += 1
        if gpuMs >= 0 && gpuMs <= 500.0 {
            bucket.gpuDurationsMs.append(gpuMs)
        }
        if kernelMs >= 0 && kernelMs <= 500.0 {
            bucket.kernelDurationsMs.append(kernelMs)
        }
        displayBuckets[displayID] = bucket
    }

    // MARK: - Periodic 1s Sampling (Runs on ioQueue)

    private func captureSampleTick() {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let windowSec = max(0.25, nowUptime - lastSampleUptime)
        lastSampleUptime = nowUptime
        let elapsedSec = max(0.0, nowUptime - sessionStartUptime)
        sampleIndex += 1

        // Swap out per-display buckets cleanly under lock
        lock.lock()
        var drainedBuckets: [DisplayWindowBucket] = []
        drainedBuckets.reserveCapacity(displayBuckets.count)
        for (id, var bucket) in displayBuckets {
            drainedBuckets.append(bucket)
            bucket.frameIntervalsMs.removeAll(keepingCapacity: true)
            bucket.gpuDurationsMs.removeAll(keepingCapacity: true)
            bucket.kernelDurationsMs.removeAll(keepingCapacity: true)
            bucket.jankFrames = 0
            bucket.severeJankFrames = 0
            bucket.skippedSlots = 0
            bucket.completedFrames = 0
            displayBuckets[id] = bucket
        }
        let autoRotate = latestAutoRotate
        let zoom = latestZoom
        let vesselCount = latestVesselCount
        let gpuAllocMB = Double(latestGPUAllocatedBytes) / 1_048_576.0
        lock.unlock()

        drainedBuckets.sort { lhs, rhs in
            if lhs.isHero != rhs.isHero { return lhs.isHero }
            return lhs.displayID < rhs.displayID
        }

        let counters = Self.readProcessCounters()
        let cpuDelta = max(0.0, counters.cpuTimeSec - prevCPUTimeSec)
        let cpuPct = (cpuDelta / windowSec) * 100.0
        let idleWakeupsPerSec = Double(counters.idleWakeups &- prevIdleWakeups) / windowSec
        let interruptWakeupsPerSec = Double(counters.interruptWakeups &- prevInterruptWakeups) / windowSec
        let diskReadKBPerSec = Double(counters.diskReadBytes &- prevDiskReadBytes) / 1024.0 / windowSec
        let diskWriteKBPerSec = Double(counters.diskWriteBytes &- prevDiskWriteBytes) / 1024.0 / windowSec

        prevCPUTimeSec = counters.cpuTimeSec
        prevIdleWakeups = counters.idleWakeups
        prevInterruptWakeups = counters.interruptWakeups
        prevDiskReadBytes = counters.diskReadBytes
        prevDiskWriteBytes = counters.diskWriteBytes

        let openFDs = Self.countOpenFileDescriptors()
        let thermalState = ProcessInfo.processInfo.thermalState
        let (thermalLabel, thermalRank) = Self.describeThermal(thermalState)
        peakThermalRank = max(peakThermalRank, thermalRank)

        var totalGPUMsInWindow = 0.0
        var displayJSONArray: [[String: Any]] = []
        var heroFPSSummary: Double?

        for b in drainedBuckets {
            let frameCount = max(b.completedFrames, b.frameIntervalsMs.count)
            let fps = Double(frameCount) / windowSec
            let frameAvg = Self.mean(b.frameIntervalsMs)
            let frameP95 = Self.percentile(b.frameIntervalsMs, 0.95)
            let frameMax = b.frameIntervalsMs.max() ?? 0.0
            let gpuSum = b.gpuDurationsMs.reduce(0, +)
            let gpuAvg = Self.mean(b.gpuDurationsMs)
            let gpuMax = b.gpuDurationsMs.max() ?? 0.0
            let kernAvg = Self.mean(b.kernelDurationsMs)
            totalGPUMsInWindow += gpuSum

            if b.isHero { heroFPSSummary = fps }

            var tot = displayTotals[b.displayID] ?? DisplaySessionTotals(
                displayID: b.displayID,
                isHero: b.isHero,
                pixelWidth: b.pixelWidth,
                pixelHeight: b.pixelHeight
            )
            tot.isHero = b.isHero
            tot.pixelWidth = b.pixelWidth
            tot.pixelHeight = b.pixelHeight
            if frameCount > 0 {
                tot.sampleSeconds += 1
                tot.fpsSum += fps
                tot.minFPS = min(tot.minFPS, fps)
            }
            if tot.frameMsSamples.count < 36_000 {
                tot.frameMsSamples.append(contentsOf: b.frameIntervalsMs)
            }
            if tot.gpuMsSamples.count < 36_000 {
                tot.gpuMsSamples.append(contentsOf: b.gpuDurationsMs)
            }
            tot.totalJank += b.jankFrames
            tot.totalSevereJank += b.severeJankFrames
            tot.totalSkipped += b.skippedSlots
            displayTotals[b.displayID] = tot

            displayJSONArray.append([
                "id": b.displayID,
                "hero": b.isHero,
                "px": "\(b.pixelWidth)x\(b.pixelHeight)",
                "fps": Self.round1(fps),
                "frameMsAvg": Self.round2(frameAvg),
                "frameMsP95": Self.round2(frameP95),
                "frameMsMax": Self.round2(frameMax),
                "gpuMsAvg": Self.round2(gpuAvg),
                "gpuMsMax": Self.round2(gpuMax),
                "kernelMsAvg": Self.round2(kernAvg),
                "jank": b.jankFrames,
                "severeJank": b.severeJankFrames,
                "skipped": b.skippedSlots,
            ])
        }

        // Combined GPU busy ratio across all displays over this 1-second window
        let gpuPressurePct = min(100.0, (totalGPUMsInWindow / (windowSec * 1000.0)) * 100.0)

        cpuSamples.append(cpuPct)
        memFootprintSamples.append(counters.physFootprintMB)
        gpuPressureSamples.append(gpuPressurePct)
        gpuVRAMSampleMB.append(gpuAllocMB)
        if openFDs >= 0 { fdSamples.append(openFDs) }

        let record: [String: Any] = [
            "type": "sample",
            "seq": sampleIndex,
            "timestamp": Self.isoTimestamp(Date()),
            "elapsedSec": Self.round2(elapsedSec),
            "windowSec": Self.round3(windowSec),
            "cpuPct": Self.round1(cpuPct),
            "threads": counters.threadCount,
            "physFootprintMB": Self.round1(counters.physFootprintMB),
            "rssMB": Self.round1(counters.rssMB),
            "peakFootprintMB": Self.round1(counters.lifetimeMaxFootprintMB),
            "gpuAllocatedMB": Self.round1(gpuAllocMB),
            "gpuBusyMs": Self.round2(totalGPUMsInWindow),
            "gpuPressurePct": Self.round1(gpuPressurePct),
            "openFDs": openFDs,
            "idleWakeupsPerSec": Self.round1(idleWakeupsPerSec),
            "interruptWakeupsPerSec": Self.round1(interruptWakeupsPerSec),
            "diskReadKBPerSec": Self.round1(diskReadKBPerSec),
            "diskWriteKBPerSec": Self.round1(diskWriteKBPerSec),
            "thermal": thermalLabel,
            "autoRotate": autoRotate,
            "zoom": Self.round2(Double(zoom)),
            "activeVessels": vesselCount,
            "displays": displayJSONArray,
        ]
        writeJSONLine(record)
        if sampleIndex % 5 == 0 {
            try? fileHandle?.synchronize()
        }

        let fpsText = heroFPSSummary.map { String(format: "%.0f fps", $0) } ?? "—"
        let statusSnippet = String(format: "%.0f MB · GPU %.0f%% · %@", counters.physFootprintMB, gpuPressurePct, fpsText)
        onStatusTick(sampleIndex, statusSnippet)
    }

    // MARK: - Serialization & Summary Report

    private func writeSessionStartRecord() {
        lock.lock()
        let topo = topologySnapshot
        let gpuName = latestGPUName
        let gpuMaxMB = Double(latestGPUMaxWorkingSetBytes) / 1_048_576.0
        lock.unlock()

        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"

        let displays = topo.items.map { d -> [String: Any] in
            [
                "id": d.id,
                "hero": d.isHeroDisplay,
                "points": "\(Int(d.width))x\(Int(d.height))",
                "scale": d.scale,
            ]
        }

        let header: [String: Any] = [
            "type": "session_start",
            "timestamp": Self.isoTimestamp(sessionStartDate),
            "appVersion": ver,
            "appBuild": build,
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "hardwareModel": Self.sysctlString("hw.model") ?? "unknown",
            "cpuBrand": Self.sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon",
            "cpuCores": ProcessInfo.processInfo.processorCount,
            "physicalMemoryGB": Self.round1(Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0),
            "gpuName": gpuName,
            "gpuRecommendedMaxWorkingSetMB": Self.round1(gpuMaxMB),
            "displays": displays,
        ]
        writeJSONLine(header)
    }

    private func writeSessionEndAndSummary() {
        let durationSec = max(0.0, ProcessInfo.processInfo.systemUptime - sessionStartUptime)
        lock.lock()
        let gpuName = latestGPUName
        let gpuMaxMB = Double(latestGPUMaxWorkingSetBytes) / 1_048_576.0
        lock.unlock()

        let cpuAvg = Self.mean(cpuSamples)
        let cpuP95 = Self.percentile(cpuSamples, 0.95)
        let cpuMax = cpuSamples.max() ?? 0
        let memStart = memFootprintSamples.first ?? 0
        let memEnd = memFootprintSamples.last ?? 0
        let memAvg = Self.mean(memFootprintSamples)
        let memMax = memFootprintSamples.max() ?? 0
        let memDriftPerMin = durationSec >= 10.0 ? ((memEnd - memStart) / (durationSec / 60.0)) : 0.0
        let gpuPressAvg = Self.mean(gpuPressureSamples)
        let gpuPressP95 = Self.percentile(gpuPressureSamples, 0.95)
        let gpuPressMax = gpuPressureSamples.max() ?? 0
        let vramAvg = Self.mean(gpuVRAMSampleMB)
        let vramMax = gpuVRAMSampleMB.max() ?? 0
        let fdMax = fdSamples.max() ?? -1

        let sortedDisplays = displayTotals.values.sorted { lhs, rhs in
            if lhs.isHero != rhs.isHero { return lhs.isHero }
            return lhs.displayID < rhs.displayID
        }

        let summaryPayload: [String: Any] = [
            "type": "session_end",
            "timestamp": Self.isoTimestamp(Date()),
            "durationSec": Self.round1(durationSec),
            "sampleCount": sampleIndex,
            "cpuPctAvg": Self.round1(cpuAvg),
            "cpuPctP95": Self.round1(cpuP95),
            "cpuPctMax": Self.round1(cpuMax),
            "physFootprintMBStart": Self.round1(memStart),
            "physFootprintMBEnd": Self.round1(memEnd),
            "physFootprintMBAvg": Self.round1(memAvg),
            "physFootprintMBPeak": Self.round1(memMax),
            "memoryDriftMBPerMin": Self.round2(memDriftPerMin),
            "gpuPressurePctAvg": Self.round1(gpuPressAvg),
            "gpuPressurePctP95": Self.round1(gpuPressP95),
            "gpuPressurePctMax": Self.round1(gpuPressMax),
            "gpuAllocatedMBAvg": Self.round1(vramAvg),
            "gpuAllocatedMBPeak": Self.round1(vramMax),
            "openFDsPeak": fdMax,
            "peakThermal": Self.thermalName(forRank: peakThermalRank),
        ]
        writeJSONLine(summaryPayload)

        // Generate crisp human-readable Markdown summary alongside the raw JSONL
        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        let model = Self.sysctlString("hw.model") ?? "unknown"
        let cpuBrand = Self.sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"

        var md = """
        # workin’ on it Performance Diagnostics Summary

        - **Build**: `v\(ver) (b\(build))`
        - **Recorded**: `\(Self.isoTimestamp(sessionStartDate))` · Duration: **\(String(format: "%.1fs", durationSec))** (\(sampleIndex) samples)
        - **Hardware**: `\(model)` · \(cpuBrand) · GPU: `\(gpuName)` (Max Working Set: \(String(format: "%.0f MB", gpuMaxMB)))
        - **macOS**: \(ProcessInfo.processInfo.operatingSystemVersionString)
        - **Raw Time-Series**: `\(jsonlURL.lastPathComponent)`

        ## Process & System Overview

        | Metric | Average | P95 | Peak | Notes |
        |---|---:|---:|---:|---|
        | **Process CPU** | \(String(format: "%.1f%%", cpuAvg)) | \(String(format: "%.1f%%", cpuP95)) | \(String(format: "%.1f%%", cpuMax)) | 100% = 1 core |
        | **Memory (`phys_footprint`)** | \(String(format: "%.1f MB", memAvg)) | — | \(String(format: "%.1f MB", memMax)) | Start \(String(format: "%.1f", memStart)) → End \(String(format: "%.1f MB", memEnd)) (Drift \(String(format: "%+.2f MB/min", memDriftPerMin))) |
        | **GPU Pressure (All Displays)** | \(String(format: "%.1f%%", gpuPressAvg)) | \(String(format: "%.1f%%", gpuPressP95)) | \(String(format: "%.1f%%", gpuPressMax)) | Sum of Metal `gpuEnd - gpuStart` / wall time |
        | **Metal GPU Memory** | \(String(format: "%.1f MB", vramAvg)) | — | \(String(format: "%.1f MB", vramMax)) | `MTLDevice.currentAllocatedSize` |
        | **Open File Descriptors** | — | — | \(fdMax >= 0 ? "\(fdMax)" : "n/a") | Process-gated FSEvents check |
        | **Peak Thermal State** | — | — | `\(Self.thermalName(forRank: peakThermalRank))` | `ProcessInfo.thermalState` |

        ## Per-Display Frame Rate & GPU Execution

        | Display | Role | Resolution | Avg FPS | Min FPS | Frame Avg / P95 / Max | GPU Avg / P95 / Max | Jank (>22ms / >35ms) | Skipped Slots |
        |---|---|---|---:|---:|---|---|---:|---:|
        """

        for d in sortedDisplays {
            let avgFPS = d.sampleSeconds > 0 ? d.fpsSum / Double(d.sampleSeconds) : 0
            let minFPS = d.minFPS.isFinite && d.minFPS < 10_000 ? d.minFPS : 0
            let fAvg = Self.mean(d.frameMsSamples)
            let fP95 = Self.percentile(d.frameMsSamples, 0.95)
            let fMax = d.frameMsSamples.max() ?? 0
            let gAvg = Self.mean(d.gpuMsSamples)
            let gP95 = Self.percentile(d.gpuMsSamples, 0.95)
            let gMax = d.gpuMsSamples.max() ?? 0
            let role = d.isHero ? "Hero" : "Side"
            md += "\n| `\(d.displayID)` | \(role) | `\(d.pixelWidth)×\(d.pixelHeight)` | \(String(format: "%.1f", avgFPS)) | \(String(format: "%.1f", minFPS)) | \(String(format: "%.1f / %.1f / %.1f ms", fAvg, fP95, fMax)) | \(String(format: "%.2f / %.2f / %.2f ms", gAvg, gP95, gMax)) | \(d.totalJank) / \(d.totalSevereJank) | \(d.totalSkipped) |"
        }
        md += "\n"

        try? md.write(to: summaryURL, atomically: true, encoding: .utf8)
    }

    private func writeJSONLine(_ dict: [String: Any]) {
        guard let handle = fileHandle,
              JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        else { return }
        handle.write(data)
        handle.write(Data([0x0A]))
    }

    // MARK: - Low-Overhead Native Darwin / POSIX Probes

    private struct ProcessCounters {
        let cpuTimeSec: Double
        let physFootprintMB: Double
        let rssMB: Double
        let lifetimeMaxFootprintMB: Double
        let threadCount: Int
        let idleWakeups: UInt64
        let interruptWakeups: UInt64
        let diskReadBytes: UInt64
        let diskWriteBytes: UInt64
    }

    private static func readProcessCounters() -> ProcessCounters {
        let pid = getpid()

        var ru = rusage()
        var cpuTimeSec = 0.0
        if getrusage(RUSAGE_SELF, &ru) == 0 {
            let userSec = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1_000_000.0
            let sysSec = Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1_000_000.0
            cpuTimeSec = userSec + sysSec
        }

        var rInfo = rusage_info_v4()
        let rRet = withUnsafeMutablePointer(to: &rInfo) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePtr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rusagePtr)
            }
        }
        let physFootprintMB = rRet == 0 ? Double(rInfo.ri_phys_footprint) / 1_048_576.0 : 0.0
        let rssMB = rRet == 0 ? Double(rInfo.ri_resident_size) / 1_048_576.0 : 0.0
        let peakFootprintMB = rRet == 0 ? Double(rInfo.ri_lifetime_max_phys_footprint) / 1_048_576.0 : 0.0
        let idleWakeups = rRet == 0 ? rInfo.ri_pkg_idle_wkups : 0
        let interruptWakeups = rRet == 0 ? rInfo.ri_interrupt_wkups : 0
        let diskReadBytes = rRet == 0 ? rInfo.ri_diskio_bytesread : 0
        let diskWriteBytes = rRet == 0 ? rInfo.ri_diskio_byteswritten : 0

        var taskInfo = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let tRet = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, taskSize)
        let threadCount = tRet == taskSize ? Int(taskInfo.pti_threadnum) : 0

        return ProcessCounters(
            cpuTimeSec: cpuTimeSec,
            physFootprintMB: physFootprintMB,
            rssMB: rssMB,
            lifetimeMaxFootprintMB: peakFootprintMB,
            threadCount: threadCount,
            idleWakeups: idleWakeups,
            interruptWakeups: interruptWakeups,
            diskReadBytes: diskReadBytes,
            diskWriteBytes: diskWriteBytes
        )
    }

    private static func countOpenFileDescriptors() -> Int {
        guard let dir = opendir("/dev/fd") else { return -1 }
        defer { closedir(dir) }
        var count = 0
        while readdir(dir) != nil {
            count += 1
        }
        return max(0, count - 3)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let trimmed = buf.prefix { $0 != 0 }
        let s = String(decoding: trimmed, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    private static func describeThermal(_ state: ProcessInfo.ThermalState) -> (String, Int) {
        switch state {
        case .nominal: return ("nominal", 0)
        case .fair: return ("fair", 1)
        case .serious: return ("serious", 2)
        case .critical: return ("critical", 3)
        @unknown default: return ("unknown", 0)
        }
    }

    private static func thermalName(forRank rank: Int) -> String {
        switch rank {
        case 1: return "fair"
        case 2: return "serious"
        case 3: return "critical"
        default: return "nominal"
        }
    }

    private static func mean(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    private static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }

    private static func round1(_ v: Double) -> Double { (v * 10.0).rounded() / 10.0 }
    private static func round2(_ v: Double) -> Double { (v * 100.0).rounded() / 100.0 }
    private static func round3(_ v: Double) -> Double { (v * 1000.0).rounded() / 1000.0 }

    private static func isoTimestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }
}

#endif
