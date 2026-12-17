import AppKit
import WorkinOnItCore

@MainActor
protocol AnimationSurface: AnyObject {
    var view: NSView { get }
    var hasExpandedControlPanel: Bool { get }
    func updatePreferences(_ preferences: ThemePreferences)
    func updateStatus(_ snapshot: AgentStatusSnapshot)
    func notifyPointerActivity()
    func invalidate()
}

/// Fallback black surface used only if no Metal device is available.
@MainActor
private final class FallbackBlackSurface: NSView, AnimationSurface {
    var view: NSView { self }
    var hasExpandedControlPanel: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { nil }

    func updatePreferences(_ preferences: ThemePreferences) {}

    func updateStatus(_ snapshot: AgentStatusSnapshot) {}

    func notifyPointerActivity() {}

    func invalidate() {}
}

/// Manages the single shared Metal 3D Solar System engine and per-display `HeliosMetalView` surfaces.
@MainActor
final class AnimationRenderer {
    private final class WeakSurface {
        weak var value: (any AnimationSurface)?
        init(_ value: any AnimationSurface) { self.value = value }
    }

    private let engine = HeliosMetalEngine()
    private var latestSnapshot: AgentStatusSnapshot = .empty()
    private var activeSurfaces: [ObjectIdentifier: WeakSurface] = [:]
    var onControlPanelExpandedChanged: ((Bool) -> Void)?

    var hasExpandedControlPanel: Bool {
        activeSurfaces.values.contains { $0.value?.hasExpandedControlPanel == true }
    }

    func makeSurface(
        frame: NSRect,
        screen: DisplayGeometry,
        displays: DisplayTopology,
        preferences: ThemePreferences = .default,
        exitShortcutTitle: String? = nil,
        onRequestUnlock: (() -> Void)? = nil
    ) -> any AnimationSurface {
        guard let engine else {
            return FallbackBlackSurface(frame: frame)
        }
        engine.updateStatus(latestSnapshot)
        engine.updatePreferences(preferences)
        let surface = HeliosMetalView(
            frame: frame,
            engine: engine,
            screen: screen,
            displays: displays,
            preferences: preferences,
            exitShortcutTitle: exitShortcutTitle,
            onRequestUnlock: onRequestUnlock,
            onExpandedChanged: { [weak self] expanded in
                self?.onControlPanelExpandedChanged?(expanded)
            }
        )
        surface.updateStatus(latestSnapshot)
        pruneReleasedSurfaces()
        activeSurfaces[ObjectIdentifier(surface)] = WeakSurface(surface)
        return surface
    }

    func publishStatus(_ snapshot: AgentStatusSnapshot) {
        latestSnapshot = snapshot
        engine?.updateStatus(snapshot)
        pruneReleasedSurfaces()
        for box in activeSurfaces.values {
            box.value?.updateStatus(snapshot)
        }
    }

    func notifyPointerActivity() {
        pruneReleasedSurfaces()
        for box in activeSurfaces.values {
            box.value?.notifyPointerActivity()
        }
    }

    func updatePreferences(_ preferences: ThemePreferences) {
        engine?.updatePreferences(preferences)
        pruneReleasedSurfaces()
        for box in activeSurfaces.values {
            box.value?.updatePreferences(preferences)
        }
    }

    func stopAll() {
        engine?.setHighlightedAgent(nil)
        let surfaces = activeSurfaces.values.compactMap(\.value)
        activeSurfaces.removeAll()
        surfaces.forEach { $0.invalidate() }
    }

    private func pruneReleasedSurfaces() {
        activeSurfaces = activeSurfaces.filter { $0.value.value != nil }
    }
}
