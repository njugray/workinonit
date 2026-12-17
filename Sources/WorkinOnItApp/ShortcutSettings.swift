import AppKit
import Carbon
import WorkinOnItCore

struct SaverShortcut: Codable, Equatable, Sendable {
    let keyCode: UInt16
    let modifiers: UInt32

    static let standard = SaverShortcut(
        keyCode: UInt16(kVK_ANSI_9), modifiers: UInt32(controlKey | optionKey | cmdKey)
    )

    init(keyCode: UInt16, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(event: NSEvent) {
        keyCode = event.keyCode
        var flags: UInt32 = 0
        if event.modifierFlags.contains(.control) { flags |= UInt32(controlKey) }
        if event.modifierFlags.contains(.option) { flags |= UInt32(optionKey) }
        if event.modifierFlags.contains(.shift) { flags |= UInt32(shiftKey) }
        if event.modifierFlags.contains(.command) { flags |= UInt32(cmdKey) }
        modifiers = flags
    }

    var canStartGlobally: Bool {
        modifiers & UInt32(controlKey | optionKey | cmdKey) != 0
    }

    var title: String {
        var prefix = ""
        if modifiers & UInt32(controlKey) != 0 { prefix += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { prefix += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { prefix += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { prefix += "⌘" }
        return prefix + keyTitle
    }

    private var keyTitle: String {
        switch Int(keyCode) {
        case kVK_Escape: return "Esc"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "Home"
        case kVK_End: return "End"
        case kVK_PageUp: return "Page Up"
        case kVK_PageDown: return "Page Down"
        default: break
        }
        let functionKeys = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        if let index = functionKeys.firstIndex(of: Int(keyCode)) { return "F\(index + 1)" }

        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData),
              let bytes = CFDataGetBytePtr(Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue())
        else { return "Key \(keyCode)" }

        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let result = UCKeyTranslate(
            layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
            UInt32(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, characters.count, &length, &characters
        )
        return result == noErr && length > 0
            ? String(utf16CodeUnits: characters, count: length).uppercased()
            : "Key \(keyCode)"
    }
}

struct DisplayOption: Equatable, Sendable {
    let id: String
    let title: String
}

struct SaverPreferences: Codable, Equatable, Sendable {
    private static let storageKey = "shortcutPreferences"
    private static let legacyStorageKey = "快捷键设置"
    private static let legacyBundleIdentifier = "local.njugray.animation-screen-saver"

    var start: SaverShortcut = .standard
    var customExit: SaverShortcut?
    var preferredHeroDisplayID: String?
    var customHeadline: String = ""
    var showHeadline: Bool = true

    var exit: SaverShortcut { customExit ?? start }

    var themePreferences: ThemePreferences {
        ThemePreferences(customHeadline: customHeadline, showHeadline: showHeadline)
    }

    init(
        start: SaverShortcut = .standard,
        customExit: SaverShortcut? = nil,
        preferredHeroDisplayID: String? = nil,
        customHeadline: String = "",
        showHeadline: Bool = true
    ) {
        self.start = start
        self.customExit = customExit
        self.preferredHeroDisplayID = preferredHeroDisplayID
        self.customHeadline = customHeadline
        self.showHeadline = showHeadline
    }

    private enum CodingKeys: String, CodingKey {
        case start
        case customExit
        case preferredHeroDisplayID
        case customHeadline
        case showHeadline
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.start = try container.decodeIfPresent(SaverShortcut.self, forKey: .start) ?? .standard
        self.customExit = try container.decodeIfPresent(SaverShortcut.self, forKey: .customExit)
        self.preferredHeroDisplayID = try container.decodeIfPresent(String.self, forKey: .preferredHeroDisplayID)
        self.customHeadline = try container.decodeIfPresent(String.self, forKey: .customHeadline) ?? ""
        self.showHeadline = try container.decodeIfPresent(Bool.self, forKey: .showHeadline) ?? true
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        let data = defaults.data(forKey: storageKey)
            ?? defaults.data(forKey: legacyStorageKey)
            ?? (defaults === UserDefaults.standard
                ? UserDefaults(suiteName: legacyBundleIdentifier)?.data(forKey: legacyStorageKey)
                : nil)
        guard let data,
              let value = try? PropertyListDecoder().decode(Self.self, from: data),
              value.start.canStartGlobally
        else { return Self() }
        return value
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? PropertyListEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

@MainActor
final class SaverSettingsWindow: NSWindowController, NSWindowDelegate {
    private enum Field { case start, exit }

    private var preferences: SaverPreferences
    private let apply: (SaverPreferences) -> String?
    private let updater: AppUpdater?
    private let displayOptionsProvider: () -> [DisplayOption]
    private var recording: Field?
    private var headlineDebounceTask: Task<Void, Never>?

    private let startValue = NSTextField(labelWithString: "")
    private let exitValue = NSTextField(labelWithString: "")
    private let startRecord = NSButton(title: "Record…", target: nil, action: nil)
    private let exitRecord = NSButton(title: "Record…", target: nil, action: nil)
    private let linkExit = NSButton(checkboxWithTitle: "Use start shortcut to exit", target: nil, action: nil)
    private let heroDisplayPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let showHeadlineCheckbox = NSButton(checkboxWithTitle: "Show lock-screen headline", target: nil, action: nil)
    private let headlineField = NSTextField(string: "")
    private let autoUpdates = NSButton(checkboxWithTitle: "Automatically check for updates", target: nil, action: nil)
    private let betaUpdates = NSButton(checkboxWithTitle: "Include Beta test builds", target: nil, action: nil)
    private let checkNow = NSButton(title: "Check Now", target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let versionDescription: String

    init(
        preferences: SaverPreferences,
        startAvailable: Bool,
        updater: AppUpdater?,
        versionDescription: String,
        displayOptionsProvider: @escaping () -> [DisplayOption] = { [] },
        apply: @escaping (SaverPreferences) -> String?
    ) {
        self.preferences = preferences
        self.updater = updater
        self.versionDescription = versionDescription
        self.displayOptionsProvider = displayOptionsProvider
        self.apply = apply

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 414),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        super.init(window: panel)
        panel.title = "workin’ on it Settings"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = makeContent()
        panel.center()
        refreshDisplayOptions()
        refresh(error: startAvailable ? nil : "Start shortcut is currently unavailable. Please record another one.")
    }

    required init?(coder: NSCoder) { nil }

    private func makeContent() -> NSView {
        startRecord.target = self
        startRecord.action = #selector(recordStart)
        startRecord.setAccessibilityLabel("Record start shortcut")
        exitRecord.target = self
        exitRecord.action = #selector(recordExit)
        exitRecord.setAccessibilityLabel("Record exit shortcut")
        linkExit.target = self
        linkExit.action = #selector(setLinkedExit)

        heroDisplayPicker.target = self
        heroDisplayPicker.action = #selector(heroDisplayChanged)
        heroDisplayPicker.setAccessibilityLabel("Primary Status Display")
        heroDisplayPicker.widthAnchor.constraint(equalToConstant: 320).isActive = true

        showHeadlineCheckbox.target = self
        showHeadlineCheckbox.action = #selector(toggleShowHeadline)
        showHeadlineCheckbox.setAccessibilityLabel("Show lock-screen headline")

        headlineField.placeholderString = ThemePreferences.defaultHeadline
        headlineField.stringValue = preferences.customHeadline
        headlineField.target = self
        headlineField.action = #selector(headlineCommitted)
        headlineField.setAccessibilityLabel("Screensaver Headline Text")
        headlineField.widthAnchor.constraint(equalToConstant: 320).isActive = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(headlineDidChange),
            name: NSControl.textDidChangeNotification,
            object: headlineField
        )

        let displayRow = NSStackView(views: [
            NSTextField(labelWithString: "Primary display"),
            heroDisplayPicker,
        ])
        displayRow.orientation = .horizontal
        displayRow.alignment = .firstBaseline
        displayRow.spacing = 10

        let headlineRow = NSStackView(views: [
            NSTextField(labelWithString: "Headline text"),
            headlineField,
        ])
        headlineRow.orientation = .horizontal
        headlineRow.alignment = .firstBaseline
        headlineRow.spacing = 10

        autoUpdates.target = self
        autoUpdates.action = #selector(toggleAutoUpdates)
        betaUpdates.target = self
        betaUpdates.action = #selector(toggleBetaUpdates)
        checkNow.target = self
        checkNow.action = #selector(checkForUpdatesNow)
        let reset = NSButton(title: "Reset to Defaults", target: self, action: #selector(resetPreferences))

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Start screensaver"), startValue, startRecord],
            [NSTextField(labelWithString: "Exit screensaver"), exitValue, exitRecord],
        ])
        grid.columnSpacing = 16
        grid.rowSpacing = 10
        grid.column(at: 1).width = 162
        grid.column(at: 2).width = 104

        let versionLabel = NSTextField(labelWithString: "Helios Metal · \(versionDescription)")
        versionLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        versionLabel.textColor = .secondaryLabelColor

        let updateRow = NSStackView(views: [autoUpdates, checkNow, NSView(), versionLabel])
        updateRow.orientation = .horizontal
        updateRow.alignment = .centerY
        updateRow.spacing = 12

        let content = NSView()
        let topDivider = NSBox()
        topDivider.boxType = .separator
        let bottomDivider = NSBox()
        bottomDivider.boxType = .separator
        let stack = NSStackView(views: [
            displayRow,
            showHeadlineCheckbox,
            headlineRow,
            topDivider,
            grid,
            linkExit,
            message,
            reset,
            bottomDivider,
            updateRow,
            betaUpdates,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -18),
            topDivider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bottomDivider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            updateRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        return content
    }

    override func showWindow(_ sender: Any?) {
        refreshDisplayOptions()
        refresh()
        super.showWindow(sender)
    }

    func refreshDisplayOptions() {
        let options = displayOptionsProvider()
        heroDisplayPicker.removeAllItems()
        heroDisplayPicker.addItem(withTitle: "Follow macOS Primary (Default)")
        heroDisplayPicker.lastItem?.representedObject = ""

        if !options.isEmpty {
            heroDisplayPicker.menu?.addItem(.separator())
            for option in options {
                heroDisplayPicker.addItem(withTitle: option.title)
                heroDisplayPicker.lastItem?.representedObject = option.id
            }
        }

        if let savedID = preferences.preferredHeroDisplayID, !savedID.isEmpty {
            if let item = heroDisplayPicker.itemArray.first(where: { $0.representedObject as? String == savedID }) {
                heroDisplayPicker.select(item)
            } else {
                heroDisplayPicker.menu?.addItem(.separator())
                heroDisplayPicker.addItem(withTitle: "Saved Display (Disconnected)")
                heroDisplayPicker.lastItem?.representedObject = savedID
                heroDisplayPicker.select(heroDisplayPicker.lastItem)
            }
        } else {
            heroDisplayPicker.selectItem(at: 0)
        }
    }

    func capture(_ shortcut: SaverShortcut) -> Bool {
        guard window?.isKeyWindow == true, let recording else { return false }
        var candidate = preferences
        switch recording {
        case .start:
            guard shortcut.canStartGlobally else {
                refresh(error: "Start shortcut must include at least one of ⌃, ⌥, or ⌘.")
                return true
            }
            candidate.start = shortcut
        case .exit:
            candidate.customExit = shortcut
        }
        submit(candidate)
        return true
    }

    @objc private func heroDisplayChanged() {
        let selectedID = heroDisplayPicker.selectedItem?.representedObject as? String ?? ""
        var candidate = preferences
        candidate.preferredHeroDisplayID = selectedID.isEmpty ? nil : selectedID
        submit(candidate)
    }

    @objc private func toggleShowHeadline() {
        var candidate = preferences
        candidate.showHeadline = showHeadlineCheckbox.state == .on
        submit(candidate)
    }

    @objc private func headlineCommitted() {
        headlineDebounceTask?.cancel()
        commitHeadlineNow()
    }

    @objc private func headlineDidChange() {
        headlineDebounceTask?.cancel()
        headlineDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.commitHeadlineNow()
        }
    }

    private func commitHeadlineNow() {
        let nextHeadline = headlineField.stringValue
        guard nextHeadline != preferences.customHeadline else { return }
        var candidate = preferences
        candidate.customHeadline = nextHeadline
        submit(candidate)
    }

    @objc private func recordStart() {
        recording = recording == .start ? nil : .start
        refresh()
    }

    @objc private func recordExit() {
        recording = recording == .exit ? nil : .exit
        refresh()
    }

    @objc private func setLinkedExit() {
        var candidate = preferences
        candidate.customExit = linkExit.state == .on ? nil : preferences.exit
        submit(candidate)
    }

    @objc private func toggleAutoUpdates() {
        updater?.automaticallyChecksForUpdates = autoUpdates.state == .on
    }

    @objc private func toggleBetaUpdates() {
        updater?.betaChannelEnabled = betaUpdates.state == .on
    }

    @objc private func checkForUpdatesNow() {
        updater?.checkForUpdates()
    }

    @objc private func resetPreferences() {
        recording = nil
        headlineDebounceTask?.cancel()
        submit(SaverPreferences())
        refreshDisplayOptions()
    }

    private func submit(_ candidate: SaverPreferences) {
        if let error = apply(candidate) {
            refresh(error: error)
        } else {
            preferences = candidate
            recording = nil
            refresh()
        }
    }

    private func refresh(error: String? = nil) {
        startValue.stringValue = preferences.start.title
        exitValue.stringValue = preferences.exit.title
        startRecord.title = recording == .start ? "Cancel" : "Record…"
        exitRecord.title = recording == .exit ? "Cancel" : "Record…"
        linkExit.state = preferences.customExit == nil ? .on : .off
        showHeadlineCheckbox.state = preferences.showHeadline ? .on : .off
        headlineField.isEnabled = preferences.showHeadline
        if headlineField.stringValue != preferences.customHeadline,
           window?.firstResponder !== headlineField.currentEditor() {
            headlineField.stringValue = preferences.customHeadline
        }

        let updatesEnabled = updater?.isConfigured ?? false
        autoUpdates.isEnabled = updatesEnabled
        autoUpdates.state = (updater?.automaticallyChecksForUpdates ?? false) ? .on : .off
        betaUpdates.isEnabled = updatesEnabled
        betaUpdates.state = (updater?.betaChannelEnabled ?? false) ? .on : .off
        checkNow.isEnabled = updatesEnabled
        let updateTip = updatesEnabled ? nil : "Auto-updates are enabled in signed release builds."
        autoUpdates.toolTip = updateTip
        betaUpdates.toolTip = updateTip
        checkNow.toolTip = updateTip

        message.textColor = error == nil ? .secondaryLabelColor : .systemRed
        if let error {
            message.stringValue = error
        } else if let recording {
            message.stringValue = recording == .start
                ? "Press a new start shortcut."
                : "Press a new exit key, such as Esc or a key combination."
        } else {
            message.stringValue = "Headline uses a subtle translucent style; uncheck to hide completely."
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        commitHeadlineNow()
        guard recording != nil else { return }
        recording = nil
        refresh()
    }
}
