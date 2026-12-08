import AppKit
import WorkinOnItCore

/// Non-fullscreen developer preview window rendering the selected animation package through the exact
/// same WebKit sandbox and `window.workinOnIt` bridge used in fullscreen mode.
@MainActor
final class PreviewWindow: NSWindowController, NSWindowDelegate {
    private enum SourceMode: Equatable {
        case live
        case simulated(PreviewScenario)
    }

    private let library: AnimationLibrary
    private let previewRenderer = AnimationRenderer()
    private let topologyProvider: () -> DisplayTopology
    private let preferencesProvider: () -> ThemePreferences

    private let sourcePicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let displayPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let keepOnTopCheckbox = NSButton(checkboxWithTitle: "Keep on Top", target: nil, action: nil)
    private let stageContainer = NSView()
    private let diagnosticsLabel = NSTextField(labelWithString: "")

    private var surface: (any AnimationSurface)?
    private var currentTopology: DisplayTopology = .empty
    private var selectedDisplayIndex: Int = 0
    private var mode: SourceMode = .live
    private var liveSnapshot: AgentStatusSnapshot
    private var syntheticRevision: UInt64 = 10_000

    init(
        library: AnimationLibrary,
        initialSnapshot: AgentStatusSnapshot,
        topologyProvider: @escaping () -> DisplayTopology,
        preferencesProvider: @escaping () -> ThemePreferences = { .default }
    ) {
        self.library = library
        self.liveSnapshot = initialSnapshot
        self.topologyProvider = topologyProvider
        self.preferencesProvider = preferencesProvider

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 560, height: 380)
        window.title = "workin’ on it — Developer Preview"
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self
        window.contentView = makeContentView()
        window.center()
        populateSourcePicker()
        refreshDisplays(reloadStage: false)
    }

    required init?(coder: NSCoder) { nil }

    override func showWindow(_ sender: Any?) {
        refreshDisplays(reloadStage: false)
        pushEffectiveSnapshot()
        reloadStage()
        super.showWindow(sender)
    }

    func updateLiveSnapshot(_ snapshot: AgentStatusSnapshot) {
        liveSnapshot = snapshot
        if case .live = mode {
            pushEffectiveSnapshot()
        }
    }

    func handleScreensChanged() {
        guard window?.isVisible == true else { return }
        refreshDisplays(reloadStage: true)
    }

    func reloadAnimationIfVisible() {
        guard window?.isVisible == true else { return }
        refreshDisplays(reloadStage: true)
    }

    func windowWillClose(_ notification: Notification) {
        tearDownStage()
    }

    // MARK: - UI Construction

    private func makeContentView() -> NSView {
        let root = NSView()

        sourcePicker.target = self
        sourcePicker.action = #selector(sourceChanged)
        sourcePicker.setAccessibilityLabel("Preview Data Source")

        displayPicker.target = self
        displayPicker.action = #selector(displayChanged)
        displayPicker.setAccessibilityLabel("Simulated Display Slot")

        keepOnTopCheckbox.target = self
        keepOnTopCheckbox.action = #selector(toggleKeepOnTop)
        keepOnTopCheckbox.state = .off

        let reloadButton = NSButton(title: "Reload", target: self, action: #selector(reloadPressed))

        let toolbar = NSStackView(views: [
            NSTextField(labelWithString: "Status:"),
            sourcePicker,
            NSTextField(labelWithString: "Display:"),
            displayPicker,
            keepOnTopCheckbox,
            reloadButton,
        ])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 10
        toolbar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let topSeparator = NSBox()
        topSeparator.boxType = .separator
        topSeparator.translatesAutoresizingMaskIntoConstraints = false

        stageContainer.wantsLayer = true
        stageContainer.layer?.backgroundColor = NSColor.black.cgColor
        stageContainer.translatesAutoresizingMaskIntoConstraints = false

        let bottomSeparator = NSBox()
        bottomSeparator.boxType = .separator
        bottomSeparator.translatesAutoresizingMaskIntoConstraints = false

        diagnosticsLabel.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        diagnosticsLabel.textColor = .secondaryLabelColor
        diagnosticsLabel.lineBreakMode = .byTruncatingTail
        diagnosticsLabel.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(diagnosticsLabel)

        root.addSubview(toolbar)
        root.addSubview(topSeparator)
        root.addSubview(stageContainer)
        root.addSubview(bottomSeparator)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            topSeparator.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            topSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            stageContainer.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
            stageContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stageContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stageContainer.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor),

            bottomSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomSeparator.bottomAnchor.constraint(equalTo: footer.topAnchor),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 26),

            diagnosticsLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 12),
            diagnosticsLabel.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -12),
            diagnosticsLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])

        return root
    }

    private func populateSourcePicker() {
        sourcePicker.removeAllItems()
        sourcePicker.addItem(withTitle: "Live (Passive)")
        sourcePicker.lastItem?.representedObject = "live"
        sourcePicker.menu?.addItem(.separator())
        for scenario in PreviewScenario.allCases {
            sourcePicker.addItem(withTitle: scenario.title)
            sourcePicker.lastItem?.representedObject = scenario.rawValue
        }
        sourcePicker.selectItem(at: 0)
    }

    private func refreshDisplays(reloadStage shouldReload: Bool) {
        let topology = topologyProvider()
        currentTopology = topology.items.isEmpty
            ? DisplayTopology.fromAppKitFrames([
                RawDisplayFrame(id: "preview-display", x: 0, y: 0, width: 1440, height: 900, scale: 2),
            ])
            : topology

        displayPicker.removeAllItems()
        for item in currentTopology.items {
            let role = item.isHeroDisplay ? "★ App Primary" : (item.isPrimary ? "macOS Primary" : "Extended")
            let title = "#\(item.index + 1) \(role) (\(Int(item.width))×\(Int(item.height)))"
            displayPicker.addItem(withTitle: title)
            displayPicker.lastItem?.representedObject = item.index
        }
        selectedDisplayIndex = min(selectedDisplayIndex, max(0, currentTopology.items.count - 1))
        displayPicker.selectItem(at: selectedDisplayIndex)

        updateDiagnostics()
        if shouldReload {
            reloadStage()
        }
    }

    // MARK: - Actions

    @objc private func sourceChanged() {
        guard let key = sourcePicker.selectedItem?.representedObject as? String else { return }
        if key == "live" {
            mode = .live
        } else if let scenario = PreviewScenario(rawValue: key) {
            mode = .simulated(scenario)
        }
        pushEffectiveSnapshot()
    }

    @objc private func displayChanged() {
        guard let index = displayPicker.selectedItem?.representedObject as? Int else { return }
        selectedDisplayIndex = index
        reloadStage()
    }

    @objc private func toggleKeepOnTop() {
        window?.level = keepOnTopCheckbox.state == .on ? .floating : .normal
    }

    @objc private func reloadPressed() {
        pushEffectiveSnapshot()
        reloadStage()
    }

    // MARK: - Stage Rendering

    private func effectiveSnapshot() -> AgentStatusSnapshot {
        switch mode {
        case .live:
            return AgentStatusSnapshot(
                schemaVersion: liveSnapshot.schemaVersion,
                revision: max(liveSnapshot.revision, syntheticRevision),
                updatedAt: liveSnapshot.updatedAt,
                privacyLevel: liveSnapshot.privacyLevel,
                summary: liveSnapshot.summary,
                sources: liveSnapshot.sources,
                sessions: liveSnapshot.sessions
            )
        case .simulated(let scenario):
            return scenario.makeSnapshot(revision: syntheticRevision)
        }
    }

    private func pushEffectiveSnapshot() {
        syntheticRevision &+= 1
        let snapshot = effectiveSnapshot()
        previewRenderer.publishStatus(snapshot)
        updateDiagnostics(snapshot: snapshot)
    }

    private func reloadStage() {
        tearDownStage()
        guard let package = library.selected else { return }
        let screenGeometry = currentTopology.items[min(selectedDisplayIndex, currentTopology.items.count - 1)]

        let newSurface = previewRenderer.makeSurface(
            frame: stageContainer.bounds,
            screen: screenGeometry,
            displays: currentTopology,
            preferences: preferencesProvider(),
            package: package
        )
        let view = newSurface.view
        view.frame = stageContainer.bounds
        view.autoresizingMask = [.width, .height]
        stageContainer.addSubview(view)
        surface = newSurface
        window?.title = "workin’ on it — Preview: \(package.name)"
        updateDiagnostics()
    }

    private func tearDownStage() {
        surface?.invalidate()
        surface?.view.removeFromSuperview()
        surface = nil
        previewRenderer.stopAll()
    }

    private func updateDiagnostics(snapshot: AgentStatusSnapshot? = nil) {
        let active = snapshot ?? effectiveSnapshot()
        let modeText: String = switch mode {
        case .live: "Live"
        case .simulated(let scenario): scenario.title
        }
        let sessionSummary: String
        if active.sessions.isEmpty {
            sessionSummary = "none"
        } else {
            sessionSummary = active.sessions.prefix(3).map { "\($0.displayName)(\($0.state.rawValue))" }.joined(separator: ", ")
        }
        let screenText: String
        if selectedDisplayIndex < currentTopology.items.count {
            let s = currentTopology.items[selectedDisplayIndex]
            screenText = "Display \(s.index + 1)/\(currentTopology.count) (\(Int(s.x)),\(Int(s.y)) \(Int(s.width))×\(Int(s.height)) @\(Int(s.scale))x)"
        } else {
            screenText = "Display —"
        }
        diagnosticsLabel.stringValue = "\(modeText) · overall=\(active.summary.overallState.rawValue) · sessions=[\(sessionSummary)] · \(screenText)"
    }
}
