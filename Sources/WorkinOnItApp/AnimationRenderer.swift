import AppKit
import WorkinOnItCore

@MainActor
protocol AnimationSurface: AnyObject {
    var view: NSView { get }
    func updatePreferences(_ preferences: ThemePreferences)
    func invalidate()
}

/// Fallback black surface used only if no Metal device is available.
@MainActor
private final class FallbackBlackSurface: NSView, AnimationSurface {
    var view: NSView { self }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { nil }

    func updatePreferences(_ preferences: ThemePreferences) {}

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

    func makeSurface(
        frame: NSRect,
        screen: DisplayGeometry,
        displays: DisplayTopology,
        preferences: ThemePreferences = .default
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
            preferences: preferences
        )
        pruneReleasedSurfaces()
        activeSurfaces[ObjectIdentifier(surface)] = WeakSurface(surface)
        return surface
    }

    func publishStatus(_ snapshot: AgentStatusSnapshot) {
        latestSnapshot = snapshot
        engine?.updateStatus(snapshot)
    }

    func updatePreferences(_ preferences: ThemePreferences) {
        engine?.updatePreferences(preferences)
        pruneReleasedSurfaces()
        for box in activeSurfaces.values {
            box.value?.updatePreferences(preferences)
        }
    }

    func stopAll() {
        let surfaces = activeSurfaces.values.compactMap(\.value)
        activeSurfaces.removeAll()
        surfaces.forEach { $0.invalidate() }
    }

    private func pruneReleasedSurfaces() {
        activeSurfaces = activeSurfaces.filter { $0.value.value != nil }
    }
}
