import AppKit
import Foundation
import MetalKit
import QuartzCore
import WorkinOnItCore

/// Per-display native Metal rendering view hosting `MTKView`, HDR/EDR configuration,
/// gesture camera controls on Hero displays, and clean target teardown.
@MainActor
final class HeliosMetalView: NSView, AnimationSurface, MTKViewDelegate {
    var view: NSView { self }

    private let engine: HeliosMetalEngine
    private let screenGeometry: DisplayGeometry
    private let topology: DisplayTopology
    private let mtkView: MTKView
    private var renderTargets: HeliosViewRenderTargets?
    private var overlayView: HeliosCameraOverlayView?
    private let onExpandedChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?
    private var isInvalidated = false

    var hasExpandedControlPanel: Bool {
        overlayView?.hasExpandedPanel ?? false
    }

    init(
        frame: NSRect,
        engine: HeliosMetalEngine,
        screen: DisplayGeometry,
        displays: DisplayTopology,
        preferences: ThemePreferences,
        exitShortcutTitle: String? = nil,
        onRequestUnlock: (() -> Void)? = nil,
        onExpandedChanged: ((Bool) -> Void)? = nil
    ) {
        self.engine = engine
        self.screenGeometry = screen
        self.topology = displays
        self.onExpandedChanged = onExpandedChanged
        self.renderTargets = HeliosViewRenderTargets(device: engine.device)
        self.mtkView = MTKView(frame: CGRect(origin: .zero, size: frame.size), device: engine.device)

        super.init(frame: frame)
        engine.updatePreferences(preferences)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        mtkView.delegate = self
        mtkView.colorPixelFormat = .rgba16Float
        mtkView.depthStencilPixelFormat = .invalid
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        mtkView.preferredFramesPerSecond = 60
        mtkView.enableSetNeedsDisplay = false
        mtkView.isPaused = false
        mtkView.autoResizeDrawable = true
        mtkView.autoresizingMask = [.width, .height]

        if let metalLayer = mtkView.layer as? CAMetalLayer {
            metalLayer.wantsExtendedDynamicRangeContent = true
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            metalLayer.isOpaque = true
            metalLayer.maximumDrawableCount = 3
        }
        addSubview(mtkView)

        if screen.isHeroDisplay {
            let overlay = HeliosCameraOverlayView(
                frame: CGRect(origin: .zero, size: frame.size),
                preferences: preferences,
                exitShortcutTitle: exitShortcutTitle,
                onUpdateCamera: { [weak engine] mutate, persist in
                    engine?.updateCamera(mutate, persist: persist)
                },
                onResetCamera: { [weak engine] in
                    engine?.resetCamera()
                },
                currentEffectiveCamera: { [weak engine] in
                    guard let engine else { return (1.0, 0.0, 32.0, false) }
                    let eff = engine.currentEffectiveCamera()
                    return (eff.zoom, eff.yawDeg, eff.pitchDeg, engine.cameraState.autoRotate)
                },
                onHoverAgent: { [weak engine] tool in
                    engine?.setHighlightedAgent(tool)
                },
                onRequestUnlock: onRequestUnlock,
                onExpandedChanged: onExpandedChanged
            )
            overlay.autoresizingMask = [.width, .height]
            addSubview(overlay)
            self.overlayView = overlay

            engine.addCameraObserver(self) { [weak overlay] _ in
                overlay?.syncFromCamera(force: true)
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        guard screenGeometry.isHeroDisplay, !isInvalidated else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let scale = window?.backingScaleFactor else { return }
        overlayView?.updateScale(scale)
    }

    func updatePreferences(_ preferences: ThemePreferences) {
        engine.updatePreferences(preferences)
        overlayView?.updatePreferences(preferences)
    }

    func updateStatus(_ snapshot: AgentStatusSnapshot) {
        overlayView?.updateStatus(snapshot)
    }

    func notifyPointerActivity() {
        overlayView?.notifyPointerActivity()
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        engine.setHighlightedAgent(nil)
        mtkView.isPaused = true
        mtkView.delegate = nil
        engine.removeCameraObserver(self)
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        renderTargets?.releaseTargets()
        renderTargets = nil
        overlayView?.invalidate()
        overlayView?.removeFromSuperview()
        overlayView = nil
        mtkView.removeFromSuperview()
    }

    // MARK: - Pointer & Gesture Camera Control (Hero Display)

    override func mouseMoved(with event: NSEvent) {
        if screenGeometry.isHeroDisplay {
            overlayView?.notifyPointerActivity()
        }
        super.mouseMoved(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        if screenGeometry.isHeroDisplay {
            overlayView?.notifyPointerActivity()
        }
        super.mouseEntered(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard screenGeometry.isHeroDisplay else {
            super.mouseDown(with: event)
            return
        }
        overlayView?.notifyPointerActivity()
        window?.makeFirstResponder(self)
    }

    override func mouseDragged(with event: NSEvent) {
        guard screenGeometry.isHeroDisplay else {
            super.mouseDragged(with: event)
            return
        }
        overlayView?.notifyPointerActivity()
        let dx = Double(event.deltaX)
        let dy = Double(event.deltaY)
        let now = Date().timeIntervalSince1970
        engine.updateCamera({ state in
            if state.autoRotate {
                state.setAutoRotate(false, now: now)
            }
            state.yawDeg = HeliosCameraState.wrapDeg180(state.yawDeg - dx * 0.35)
            state.pitchDeg = HeliosCameraState.clampPitch(state.pitchDeg + dy * 0.28)
        }, persist: false)
    }

    override func mouseUp(with event: NSEvent) {
        guard screenGeometry.isHeroDisplay else {
            super.mouseUp(with: event)
            return
        }
        engine.cameraState.save()
    }

    override func scrollWheel(with event: NSEvent) {
        guard screenGeometry.isHeroDisplay else {
            super.scrollWheel(with: event)
            return
        }
        overlayView?.notifyPointerActivity()
        let delta = Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.0045 : 0.035)
        engine.updateCamera({ state in
            state.zoom = HeliosCameraState.clampZoom(state.zoom + delta)
        }, persist: event.phase == .ended || event.phase == [] || event.momentumPhase == .ended)
    }

    override func magnify(with event: NSEvent) {
        guard screenGeometry.isHeroDisplay else {
            super.magnify(with: event)
            return
        }
        overlayView?.notifyPointerActivity()
        engine.updateCamera({ state in
            state.zoom = HeliosCameraState.clampZoom(state.zoom * (1.0 + Double(event.magnification)))
        }, persist: event.phase == .ended)
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard !isInvalidated, Int(size.width) >= 16, Int(size.height) >= 16 else { return }
        _ = renderTargets?.ensureSize(
            device: engine.device,
            width: Int(size.width),
            height: Int(size.height),
            sampleCount: engine.sampleCount
        )
    }

    func draw(in view: MTKView) {
        guard !isInvalidated, let targets = renderTargets else { return }
        let rawEDR = Float(window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0)
        let clampedEDR = min(max(rawEDR, 1.0), 1.42)
        let labels = engine.render(
            to: view,
            targets: targets,
            screen: screenGeometry,
            topology: topology,
            edrHeadroom: clampedEDR
        )
        if screenGeometry.isHeroDisplay, let labels {
            overlayView?.updateAgentLabels(labels)
        }
    }
}
