import AppKit
import Carbon
import IOKit.pwr_mgt
import LocalAuthentication
import WorkinOnItCore

@main
@MainActor
final class WorkinOnItApp: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var lastStatusBarIconState: StatusBarIconState?
    private var statusSummaryMenuItem: NSMenuItem?
    private var toggleMenuItem: NSMenuItem?
    private var updateMenuItem: NSMenuItem?
    private var preferences = SaverPreferences.load()
    private let renderer = AnimationRenderer()
    private var agentMonitor: PassiveAgentMonitor?
    private var latestSnapshot: AgentStatusSnapshot = .empty()
    private var updater: AppUpdater?
    private var settingsWindow: SaverSettingsWindow?
    private var previewWindow: PreviewWindow?
    private var hotKey: (handle: EventHotKeyRef, id: UInt32)?
    private var exitHotKey: (handle: EventHotKeyRef, id: UInt32)?
    private var hotKeyHandler: EventHandlerRef?
    private var nextHotKeyID: UInt32 = 0
    private var hotKeyIsDown = false
    private var exitHotKeyIsDown = false
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var cursorHideTask: Task<Void, Never>?
    private var cursorHidden = false
    private var pendingExitKey: UInt16?
    private var displayAssertion: IOPMAssertionID?
    private var appNapActivity: NSObjectProtocol?
    private var previousApplication: NSRunningApplication?
    private var covers: [(window: CoverWindow, surface: any AnimationSurface)] = []
    private var activeTopology: DisplayTopology?
    private var isShowing = false
    private var activeUnlockAuthID: UUID?
    private var unlockAuthContext: LAContext?
    private var unlockResignGraceUntil: TimeInterval = 0

    private var isAuthenticatingUnlock: Bool {
        activeUnlockAuthID != nil
    }

    private static var versionDisplayString: String {
        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "v\(ver) (b\(build))"
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = WorkinOnItApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        updater = AppUpdater(
            isScreensaverActive: { [weak self] in self?.isShowing ?? false },
            onUpdateStateChange: { [weak self] in self?.updateMenu() }
        )

        let monitor = PassiveAgentMonitor { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.latestSnapshot = snapshot
                self.renderer.publishStatus(snapshot)
                self.previewWindow?.updateLiveSnapshot(snapshot)
                self.updateMenu()
            }
        }
        agentMonitor = monitor
        Task { await monitor.start() }

        renderer.onControlPanelExpandedChanged = { [weak self] expanded in
            guard let self, self.isShowing else { return }
            if expanded {
                self.cursorHideTask?.cancel()
                self.cursorHideTask = nil
                self.showCursorIfNeeded()
            } else {
                self.handlePointerActivity()
            }
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = StatusBarIconRenderer.image(for: .idle)
        item.button?.toolTip = "workin’ on it"

        let menu = NSMenu()
        let statusSummary = NSMenuItem(
            title: AppLocalization.text(zh: "智能体：正在监听…", en: "Agents: Listening…"),
            action: nil,
            keyEquivalent: ""
        )
        statusSummary.isEnabled = false
        menu.addItem(statusSummary)
        menu.addItem(.separator())

        let toggle = NSMenuItem(
            title: AppLocalization.text(zh: "启动屏保", en: "Start Screensaver"),
            action: #selector(toggleCover),
            keyEquivalent: ""
        )
        toggle.target = self
        menu.addItem(toggle)

        let settings = NSMenuItem(
            title: AppLocalization.text(zh: "设置…", en: "Settings…"),
            action: #selector(showSettings),
            keyEquivalent: ""
        )
        settings.target = self
        menu.addItem(settings)

        let checkUpdates = NSMenuItem(
            title: AppLocalization.text(zh: "检查更新…", en: "Check for Updates…"),
            action: #selector(checkForUpdates),
            keyEquivalent: ""
        )
        checkUpdates.target = self
        menu.addItem(checkUpdates)

        let debugTitle = AppLocalization.text(zh: "调试", en: "Debug")
        let debugMenuItem = NSMenuItem(title: debugTitle, action: nil, keyEquivalent: "")
        let debugSubmenu = NSMenu(title: debugTitle)

        let preview = NSMenuItem(
            title: AppLocalization.text(zh: "研发预览…", en: "Developer Preview…"),
            action: #selector(showPreviewWindow),
            keyEquivalent: ""
        )
        preview.target = self
        debugSubmenu.addItem(preview)

        PerfDiagnosticsBridge.attachMenuItems(to: debugSubmenu)

        debugMenuItem.submenu = debugSubmenu
        menu.addItem(debugMenuItem)

        let versionItem = NSMenuItem(title: "Helios Metal · \(Self.versionDisplayString)", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: AppLocalization.text(zh: "退出 workin’ on it", en: "Quit workin’ on it"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: ""
        )
        quit.target = NSApp
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
        statusSummaryMenuItem = statusSummary
        toggleMenuItem = toggle
        updateMenuItem = checkUpdates

        if installHotKeyHandler() {
            hotKey = registerGlobalShortcut(preferences.start)
        }
        updateMenu()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, self.handleLocalKey(event) else { return event }
            return nil
        }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .scrollWheel]
        ) { [weak self] event in
            self?.handlePointerActivity()
            return event
        }

        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        workspaceNotifications.addObserver(
            self, selector: #selector(sessionBecameInactive),
            name: NSWorkspace.sessionDidResignActiveNotification, object: nil
        )
        workspaceNotifications.addObserver(
            self, selector: #selector(sessionBecameInactive),
            name: NSWorkspace.willSleepNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
    }

    private func installHotKeyHandler() -> Bool {
        let events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                var identifier = EventHotKeyID()
                let status = GetEventParameter(
                    event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &identifier
                )
                let app = Unmanaged<WorkinOnItApp>.fromOpaque(context).takeUnretainedValue()
                guard status == noErr, identifier.signature == 0x4E4A5356 else {
                    return OSStatus(eventNotHandledErr)
                }
                let isDown = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                if app.hotKey?.id == identifier.id {
                    app.handleGlobalStartKey(isDown: isDown)
                    return noErr
                }
                if app.exitHotKey?.id == identifier.id {
                    app.handleGlobalExitKey(isDown: isDown)
                    return noErr
                }
                return OSStatus(eventNotHandledErr)
            }
        }, events.count, events, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)
        return result == noErr
    }

    private func registerGlobalShortcut(_ shortcut: SaverShortcut) -> (handle: EventHotKeyRef, id: UInt32)? {
        nextHotKeyID &+= 1
        let identifier = EventHotKeyID(signature: 0x4E4A5356, id: nextHotKeyID)
        var handle: EventHotKeyRef?
        let result = RegisterEventHotKey(
            UInt32(shortcut.keyCode), shortcut.modifiers, identifier, GetApplicationEventTarget(), 0, &handle
        )
        guard result == noErr, let handle else { return nil }
        return (handle, identifier.id)
    }

    private func registerExitShortcutIfNeeded() {
        unregisterExitShortcut()
        guard isShowing, hotKeyHandler != nil, preferences.exit != preferences.start else { return }
        exitHotKey = registerGlobalShortcut(preferences.exit)
    }

    private func unregisterExitShortcut() {
        if let exitHotKey {
            UnregisterEventHotKey(exitHotKey.handle)
            self.exitHotKey = nil
        }
        exitHotKeyIsDown = false
    }

    private func handleGlobalStartKey(isDown: Bool) {
        if isDown {
            hotKeyIsDown = true
            return
        }
        guard hotKeyIsDown else { return }
        hotKeyIsDown = false
        if settingsWindow?.capture(preferences.start) == true { return }
        if !isShowing || preferences.exit == preferences.start {
            toggleCover()
        }
    }

    private func handleGlobalExitKey(isDown: Bool) {
        if isDown {
            exitHotKeyIsDown = true
            return
        }
        guard exitHotKeyIsDown else { return }
        exitHotKeyIsDown = false
        if isShowing {
            dismiss(restoreFocus: true)
        }
    }

    private func handleLocalKey(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            guard isShowing, event.keyCode == pendingExitKey else { return false }
            dismiss(restoreFocus: true)
            return true
        }

        let shortcut = SaverShortcut(event: event)
        if !event.isARepeat, settingsWindow?.capture(shortcut) == true { return true }
        guard isShowing, shortcut == preferences.exit,
              exitHotKey == nil,
              hotKey == nil || preferences.exit != preferences.start
        else { return false }
        pendingExitKey = event.keyCode
        return true
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            settingsWindow = SaverSettingsWindow(
                preferences: preferences,
                startAvailable: hotKey != nil,
                updater: updater,
                versionDescription: Self.versionDisplayString,
                displayOptionsProvider: { Self.displayOptions(for: NSScreen.screens) }
            ) { [weak self] candidate in
                self?.applyPreferences(candidate)
            }
        }
        settingsWindow?.showWindow(nil)
        NSApp.activate()
    }

    @objc private func showPreviewWindow() {
        if previewWindow == nil {
            previewWindow = PreviewWindow(
                initialSnapshot: latestSnapshot,
                topologyProvider: { [weak self] in
                    Self.currentDisplayTopology(
                        for: NSScreen.screens,
                        preferredHeroDisplayID: self?.preferences.preferredHeroDisplayID
                    )
                },
                preferencesProvider: { [weak self] in
                    self?.preferences.themePreferences ?? .default
                }
            )
        }
        previewWindow?.updateLiveSnapshot(latestSnapshot)
        previewWindow?.showWindow(nil)
        NSApp.activate()
    }

    @objc private func checkForUpdates() {
        updater?.checkForUpdates()
    }

    private func applyPreferences(_ candidate: SaverPreferences) -> String? {
        if candidate.start != preferences.start {
            guard hotKeyHandler != nil, let replacement = registerGlobalShortcut(candidate.start) else {
                return "macOS could not register this start shortcut. Please try another combination."
            }
            if let hotKey { UnregisterEventHotKey(hotKey.handle) }
            hotKey = replacement
            hotKeyIsDown = false
        } else if hotKey == nil, hotKeyHandler != nil {
            hotKey = registerGlobalShortcut(candidate.start)
        }
        let exitChanged = candidate.exit != preferences.exit || candidate.start != preferences.start
        let heroChanged = candidate.preferredHeroDisplayID != preferences.preferredHeroDisplayID
        let themeChanged = candidate.themePreferences != preferences.themePreferences
        preferences = candidate
        preferences.save()
        if exitChanged, isShowing {
            registerExitShortcutIfNeeded()
        }
        updateMenu()
        if heroChanged {
            previewWindow?.handleScreensChanged()
            if isShowing {
                showCovers(on: NSScreen.screens)
            }
        }
        if themeChanged {
            renderer.updatePreferences(preferences.themePreferences)
            previewWindow?.handlePreferencesChanged()
        }
        return nil
    }

    private func updateMenu() {
        let usable = hotKey != nil
        let summary = latestSnapshot.summary
        switch summary.overallState {
        case .noSource:
            statusSummaryMenuItem?.title = AppLocalization.text(
                zh: "智能体：被动监听模式（暂无日志）",
                en: "Agents: Passive mode (no logs yet)"
            )
        case .idle:
            if !latestSnapshot.liveProcessTools.isEmpty {
                let count = latestSnapshot.liveProcessTools.count
                statusSummaryMenuItem?.title = AppLocalization.text(
                    zh: "智能体：待命中（\(count) 个运行中）",
                    en: "Agents: Idle (\(count) running)"
                )
            } else {
                statusSummaryMenuItem?.title = AppLocalization.text(
                    zh: "智能体：待命中",
                    en: "Agents: Idle"
                )
            }
        case .working:
            statusSummaryMenuItem?.title = AppLocalization.text(
                zh: "智能体：\(summary.counts.working) 个运行中",
                en: "Agents: \(summary.counts.working) working"
            )
        case .waiting:
            if summary.counts.working > 0 {
                statusSummaryMenuItem?.title = AppLocalization.text(
                    zh: "智能体：\(summary.counts.waiting) 个等待中 · \(summary.counts.working) 个运行中",
                    en: "Agents: \(summary.counts.waiting) waiting · \(summary.counts.working) working"
                )
            } else {
                statusSummaryMenuItem?.title = AppLocalization.text(
                    zh: "智能体：\(summary.counts.waiting) 个等待中",
                    en: "Agents: \(summary.counts.waiting) waiting"
                )
            }
        case .completed:
            statusSummaryMenuItem?.title = AppLocalization.text(
                zh: "智能体：\(summary.counts.completed) 个已完成",
                en: "Agents: \(summary.counts.completed) completed"
            )
        case .error:
            statusSummaryMenuItem?.title = AppLocalization.text(
                zh: "智能体：\(summary.counts.error) 个需关注",
                en: "Agents: \(summary.counts.error) needs attention"
            )
        }
        toggleMenuItem?.title = isShowing
            ? AppLocalization.text(
                zh: "退出屏保 (\(preferences.exit.title))",
                en: "Exit Screensaver (\(preferences.exit.title))"
            )
            : AppLocalization.text(
                zh: "启动屏保 (\(preferences.start.title))",
                en: "Start Screensaver (\(preferences.start.title))"
            )
        if let version = updater?.availableVersion {
            let normalized = version.hasPrefix("v") ? String(version.dropFirst()) : version
            updateMenuItem?.title = AppLocalization.text(
                zh: "安装更新 (v\(normalized))…",
                en: "Install Update (v\(normalized))…"
            )
        } else {
            updateMenuItem?.title = AppLocalization.text(
                zh: "检查更新…",
                en: "Check for Updates…"
            )
        }
        updateMenuItem?.isEnabled = updater?.isConfigured ?? false
        let iconState = StatusBarIconState(overallState: summary.overallState)
        if iconState != lastStatusBarIconState {
            lastStatusBarIconState = iconState
            statusItem?.button?.image = StatusBarIconRenderer.image(for: iconState)
        }
        statusItem?.button?.toolTip = usable
            ? "workin’ on it \(Self.versionDisplayString) · \(preferences.start.title)"
            : AppLocalization.text(
                zh: "workin’ on it \(Self.versionDisplayString) · 启动快捷键不可用",
                en: "workin’ on it \(Self.versionDisplayString) · Start shortcut unavailable"
            )
    }

    @objc private func toggleCover() {
        if isShowing {
            dismiss(restoreFocus: true)
            return
        }
        let screens = NSScreen.screens
        guard !screens.isEmpty, holdDisplayAwake() else {
            NSSound.beep()
            return
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            previousApplication = front
        }
        isShowing = true
        registerExitShortcutIfNeeded()
        appNapActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "workin’ on it screensaver is active"
        )
        updateMenu()
        showCovers(on: screens)
        if let topo = activeTopology {
            PerfDiagnosticsBridge.handleScreensaverStarted(topology: topo)
        }
        hideCursorIfNeeded()
        NSApp.activate()
    }

    private func hideCursorIfNeeded() {
        guard isShowing, !cursorHidden else { return }
        NSCursor.hide()
        cursorHidden = true
    }

    private func showCursorIfNeeded() {
        guard cursorHidden else { return }
        NSCursor.unhide()
        cursorHidden = false
    }

    private func handlePointerActivity() {
        guard isShowing else { return }
        showCursorIfNeeded()
        renderer.notifyPointerActivity()
        cursorHideTask?.cancel()
        cursorHideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(3000))
            guard !Task.isCancelled,
                  let self,
                  self.isShowing,
                  !self.isAuthenticatingUnlock,
                  !self.renderer.hasExpandedControlPanel
            else { return }
            self.hideCursorIfNeeded()
        }
    }

    private func requestBiometricUnlock() {
        guard isShowing, !isAuthenticatingUnlock else { return }

        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        context.localizedCancelTitle = "取消"
        context.localizedFallbackTitle = "使用密码"

        var evalError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evalError) else {
            // If neither biometry nor a system password is enabled, never leave the user trapped.
            dismiss(restoreFocus: true)
            return
        }

        let authID = UUID()
        activeUnlockAuthID = authID
        unlockAuthContext = context

        cursorHideTask?.cancel()
        cursorHideTask = nil
        showCursorIfNeeded()

        // Lower cover windows below the system authentication sheet so Touch ID / password UI is always visible.
        for item in covers {
            item.window.level = .normal
        }

        let reason = "解锁并退出 workin’ on it 屏保（快捷键：\(preferences.exit.title)）"
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] success, _ in
            Task { @MainActor [weak self] in
                self?.finishBiometricUnlock(authID: authID, succeeded: success)
            }
        }
    }

    private func finishBiometricUnlock(authID: UUID, succeeded: Bool) {
        guard activeUnlockAuthID == authID else { return }
        activeUnlockAuthID = nil
        unlockAuthContext = nil
        guard isShowing else { return }

        if succeeded {
            dismiss(restoreFocus: true)
            return
        }

        // Brief grace period absorbs trailing resignActive events while focus hands back from the system auth sheet.
        unlockResignGraceUntil = ProcessInfo.processInfo.systemUptime + 0.6
        for item in covers {
            item.window.level = .screenSaver
            item.window.orderFrontRegardless()
        }
        NSApp.activate()
        if let topology = activeTopology {
            let heroIdx = max(0, min(topology.heroIndex, covers.count - 1))
            if covers.indices.contains(heroIdx) {
                covers[heroIdx].window.makeKeyAndOrderFront(nil)
            }
        } else {
            covers.first?.window.makeKeyAndOrderFront(nil)
        }
        handlePointerActivity()
    }

    private func cancelBiometricUnlock() {
        activeUnlockAuthID = nil
        unlockAuthContext?.invalidate()
        unlockAuthContext = nil
        unlockResignGraceUntil = 0
    }

    private static func displayID(for screen: NSScreen, index: Int) -> String {
        let displayNumber = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value
        return displayNumber.map { "display-\($0)" } ?? "display-idx-\(index)"
    }

    private static func displayOptions(for screens: [NSScreen]) -> [DisplayOption] {
        screens.enumerated().map { index, screen in
            let id = displayID(for: screen, index: index)
            let name = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = name.isEmpty ? "Display \(index + 1)" : name
            let suffix = index == 0 ? " · System Primary" : ""
            let sizeText = "\(Int(screen.frame.size.width))×\(Int(screen.frame.size.height))"
            return DisplayOption(id: id, title: "\(label) (\(sizeText)\(suffix))")
        }
    }

    private static func currentDisplayTopology(
        for screens: [NSScreen],
        preferredHeroDisplayID: String?
    ) -> DisplayTopology {
        let rawFrames = screens.enumerated().map { index, screen in
            RawDisplayFrame(
                id: displayID(for: screen, index: index),
                x: Double(screen.frame.origin.x),
                y: Double(screen.frame.origin.y),
                width: Double(screen.frame.size.width),
                height: Double(screen.frame.size.height),
                scale: Double(screen.backingScaleFactor)
            )
        }
        return DisplayTopology.fromAppKitFrames(
            rawFrames,
            preferredHeroDisplayID: preferredHeroDisplayID
        )
    }

    private func showCovers(on screens: [NSScreen]) {
        let oldCovers = covers
        let topology = Self.currentDisplayTopology(
            for: screens,
            preferredHeroDisplayID: preferences.preferredHeroDisplayID
        )
        activeTopology = topology
        let themePrefs = preferences.themePreferences
        let exitTitle = preferences.exit.title

        covers = zip(screens, topology.items).map { screen, geometry in
            let cover = CoverWindow(
                contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false
            )
            cover.isReleasedWhenClosed = false
            cover.isOpaque = true
            cover.hasShadow = false
            cover.hidesOnDeactivate = false
            cover.acceptsMouseMovedEvents = true
            cover.animationBehavior = .none
            cover.setFrame(screen.frame, display: false)
            cover.level = isAuthenticatingUnlock ? .normal : .screenSaver
            cover.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications]
            cover.backgroundColor = .black
            let surface = renderer.makeSurface(
                frame: CGRect(origin: .zero, size: screen.frame.size),
                screen: geometry,
                displays: topology,
                preferences: themePrefs,
                exitShortcutTitle: exitTitle,
                onRequestUnlock: { [weak self] in
                    self?.requestBiometricUnlock()
                }
            )
            cover.contentView = surface.view
            cover.orderFrontRegardless()
            return (cover, surface)
        }
        let heroIdx = max(0, min(topology.heroIndex, covers.count - 1))
        if covers.indices.contains(heroIdx) {
            covers[heroIdx].window.makeKeyAndOrderFront(nil)
        } else {
            covers.first?.window.makeKeyAndOrderFront(nil)
        }
        for old in oldCovers {
            old.surface.invalidate()
            old.window.close()
        }
    }

    private func holdDisplayAwake() -> Bool {
        var assertion: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "workin’ on it screensaver is active" as CFString,
            &assertion
        )
        guard result == kIOReturnSuccess else { return false }
        displayAssertion = assertion
        return true
    }

    private func dismiss(restoreFocus: Bool) {
        guard isShowing else { return }
        isShowing = false
        PerfDiagnosticsBridge.handleScreensaverStopped()
        unregisterExitShortcut()
        cancelBiometricUnlock()
        cursorHideTask?.cancel()
        cursorHideTask = nil
        activeTopology = nil
        pendingExitKey = nil
        let previous = previousApplication
        previousApplication = nil
        renderer.stopAll()
        covers.forEach { $0.window.close() }
        covers.removeAll()
        showCursorIfNeeded()
        if let appNapActivity {
            ProcessInfo.processInfo.endActivity(appNapActivity)
            self.appNapActivity = nil
        }
        if let displayAssertion {
            IOPMAssertionRelease(displayAssertion)
            self.displayAssertion = nil
        }
        updateMenu()
        if restoreFocus, let previous, !previous.isTerminated {
            NSApp.yieldActivation(to: previous)
            previous.activate()
        }
    }

    @objc private func sessionBecameInactive() {
        dismiss(restoreFocus: false)
    }

    @objc private func screensChanged() {
        settingsWindow?.refreshDisplayOptions()
        previewWindow?.handleScreensChanged()
        guard isShowing else { return }
        let screens = NSScreen.screens
        if screens.isEmpty {
            dismiss(restoreFocus: true)
            return
        }
        let updatedTopology = Self.currentDisplayTopology(
            for: screens,
            preferredHeroDisplayID: preferences.preferredHeroDisplayID
        )
        // macOS can emit spurious screen parameter notifications shortly after entering fullscreen;
        // avoid tearing down live Metal views when display geometry is unchanged.
        guard updatedTopology != activeTopology else { return }
        showCovers(on: screens)
        if let topo = activeTopology {
            PerfDiagnosticsBridge.handleScreensaverTopologyChanged(topo)
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        // Do NOT dismiss the screensaver when macOS transiently shifts focus away
        // (e.g., Cmd+Shift+4/5 screencaptureui, third-party screenshot tools, or system notifications).
        // Because WorkinOnIt is an .accessory app, macOS restores focus to the last .regular app
        // once a screenshot finishes, which would otherwise immediately exit the screensaver.
        // Exit remains guaranteed via the temporary global exit hotkey, Touch ID / password unlock,
        // menubar toggle, display sleep, or fast-user-switch session resign.
        _ = notification
    }

    func applicationWillTerminate(_ notification: Notification) {
        dismiss(restoreFocus: true)
        if let monitor = agentMonitor {
            Task { await monitor.stop() }
        }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        unregisterExitShortcut()
        if let hotKey { UnregisterEventHotKey(hotKey.handle) }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
    }
}

private final class CoverWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}
