import AppKit
import Foundation
import Metal
import os
import QuartzCore
import WorkinOnItCore

/// Plain `CAMetalLayer`-backed host view (replaces `MTKView` so `nextDrawable()` never blocks `@MainActor`).
@MainActor
private final class HeliosMetalCanvasView: NSView {
    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.isOpaque = true
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        layer.allowsNextDrawableTimeout = true
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.wantsExtendedDynamicRangeContent = false
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        return layer
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    required init?(coder: NSCoder) { nil }

    var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }
}

/// Weak proxy breaking the retain cycle between `CADisplayLink` and `HeliosMetalView`.
@MainActor
private final class HeliosDisplayLinkProxy: NSObject {
    weak var owner: HeliosMetalView?

    init(owner: HeliosMetalView) {
        self.owner = owner
    }

    @objc func onDisplayLink(_ link: CADisplayLink) {
        _ = link
        owner?.handleDisplayLinkTick()
    }
}

/// Per-display background render worker owning its own serial `DispatchQueue`,
/// its own `MTLCommandQueue`, and its own offscreen `HeliosViewRenderTargets`.
/// Completely isolates each monitor's `nextDrawable()` VSync wait from `@MainActor`
/// and from all other displays.
private final class HeliosDisplayRenderWorker: @unchecked Sendable {
    struct SurfaceMetrics: Sendable {
        var boundsSize: CGSize
        var drawablePixelSize: CGSize
        var edrHeadroom: Float
    }

    private struct WorkerState {
        var metrics: SurfaceMetrics
        var isWorkPending = false
        var isStopped = false
    }

    private let gpuContext: HeliosGPUContext
    private let metalLayer: CAMetalLayer
    private let commandQueue: MTLCommandQueue
    private let targets: HeliosViewRenderTargets
    private let screen: DisplayGeometry
    private let topology: DisplayTopology
    private let renderQueue: DispatchQueue
    private let stateLock: OSAllocatedUnfairLock<WorkerState>
    private let onHeroOverlay: (@Sendable (HeroOverlayFrame) -> Void)?

    init?(
        gpuContext: HeliosGPUContext,
        metalLayer: CAMetalLayer,
        screen: DisplayGeometry,
        topology: DisplayTopology,
        initialMetrics: SurfaceMetrics,
        onHeroOverlay: (@Sendable (HeroOverlayFrame) -> Void)?
    ) {
        guard let queue = gpuContext.device.makeCommandQueue(),
              let targets = HeliosViewRenderTargets(device: gpuContext.device)
        else { return nil }
        queue.label = "Helios Queue (\(screen.id))"

        self.gpuContext = gpuContext
        self.metalLayer = metalLayer
        self.commandQueue = queue
        self.targets = targets
        self.screen = screen
        self.topology = topology
        self.renderQueue = DispatchQueue(
            label: "io.github.njugray.workinonit.render.\(screen.id)",
            qos: .userInteractive
        )
        self.stateLock = OSAllocatedUnfairLock(initialState: WorkerState(metrics: initialMetrics))
        self.onHeroOverlay = onHeroOverlay
    }

    func updateMetrics(_ metrics: SurfaceMetrics) {
        stateLock.withLock { state in
            state.metrics = metrics
        }
    }

    /// Ultra-lightweight (<10µs) coalescing trigger invoked from `CADisplayLink` on `@MainActor`.
    func scheduleFrame() {
        let shouldDispatch = stateLock.withLock { state -> Bool in
            guard !state.isStopped, !state.isWorkPending else { return false }
            state.isWorkPending = true
            return true
        }
        guard shouldDispatch else { return }

        renderQueue.async { [self] in
            self.executeFrame()
        }
    }

    func stop() {
        stateLock.withLock { state in
            state.isStopped = true
        }
        renderQueue.async { [self] in
            self.targets.releaseTargets()
        }
    }

    private func executeFrame() {
        defer {
            stateLock.withLock { state in
                state.isWorkPending = false
            }
        }

        let snapshot = stateLock.withLock { state -> (stopped: Bool, metrics: SurfaceMetrics) in
            (state.isStopped, state.metrics)
        }
        guard !snapshot.stopped else { return }

        let overlayFrame = gpuContext.renderFrame(
            to: metalLayer,
            commandQueue: commandQueue,
            targets: targets,
            screen: screen,
            topology: topology,
            boundsSize: snapshot.metrics.boundsSize,
            drawablePixelSize: snapshot.metrics.drawablePixelSize,
            edrHeadroom: snapshot.metrics.edrHeadroom
        )

        if screen.isHeroDisplay, let overlayFrame, let onHeroOverlay {
            onHeroOverlay(overlayFrame)
        }
    }
}

/// Per-display native Metal rendering view hosting a `CAMetalLayer`, on-demand EDR/SDR swapchain,
/// dedicated per-display background render queue, gesture camera controls on Hero displays,
/// and clean target teardown.
@MainActor
final class HeliosMetalView: NSView, AnimationSurface {
    var view: NSView { self }

    private let engine: HeliosMetalEngine
    private let screenGeometry: DisplayGeometry
    private let topology: DisplayTopology
    private let canvasView: HeliosMetalCanvasView
    private var renderWorker: HeliosDisplayRenderWorker?
    private var displayLink: CADisplayLink?
    private var displayLinkProxy: HeliosDisplayLinkProxy?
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
        self.canvasView = HeliosMetalCanvasView(frame: CGRect(origin: .zero, size: frame.size))

        super.init(frame: frame)
        engine.updatePreferences(preferences)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        canvasView.autoresizingMask = [.width, .height]
        if let metalLayer = canvasView.metalLayer {
            metalLayer.device = engine.device
        }
        addSubview(canvasView)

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

        if let metalLayer = canvasView.metalLayer {
            let initScale = max(1.0, screen.scale)
            let initMetrics = HeliosDisplayRenderWorker.SurfaceMetrics(
                boundsSize: frame.size,
                drawablePixelSize: CGSize(
                    width: max(16, (frame.size.width * initScale).rounded()),
                    height: max(16, (frame.size.height * initScale).rounded())
                ),
                edrHeadroom: 1.0
            )
            let heroCallback: (@Sendable (HeroOverlayFrame) -> Void)?
            if screen.isHeroDisplay {
                heroCallback = { [weak self] (overlay: HeroOverlayFrame) in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isInvalidated else { return }
                        self.overlayView?.updateAgentLabels(
                            overlay.labels,
                            sunScreenPoint: overlay.sunScreenPoint
                        )
                    }
                }
            } else {
                heroCallback = nil
            }
            self.renderWorker = HeliosDisplayRenderWorker(
                gpuContext: engine.gpuContext,
                metalLayer: metalLayer,
                screen: screen,
                topology: displays,
                initialMetrics: initMetrics,
                onHeroOverlay: heroCallback
            )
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

    override func layout() {
        super.layout()
        guard !isInvalidated else { return }
        syncLayerGeometryAndColorSpace()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard !isInvalidated else { return }
        syncLayerGeometryAndColorSpace()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !isInvalidated else { return }
        if window != nil {
            syncLayerGeometryAndColorSpace()
            startDisplayLink()
            renderWorker?.scheduleFrame()
        } else {
            stopDisplayLink()
        }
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
        stopDisplayLink()
        renderWorker?.stop()
        renderWorker = nil
        engine.setHighlightedAgent(nil)
        engine.removeCameraObserver(self)
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        overlayView?.invalidate()
        overlayView?.removeFromSuperview()
        overlayView = nil
        canvasView.removeFromSuperview()
    }

    // MARK: - DisplayLink & On-Demand EDR/SDR Swapchain Configuration

    private func syncLayerGeometryAndColorSpace() {
        guard let metalLayer = canvasView.metalLayer else { return }

        let scale = window?.backingScaleFactor ?? CGFloat(max(1.0, screenGeometry.scale))
        overlayView?.updateScale(scale)

        let boundsSize = canvasView.bounds.size
        let pxW = max(16, Int((boundsSize.width * scale).rounded()))
        let pxH = max(16, Int((boundsSize.height * scale).rounded()))

        if abs(metalLayer.contentsScale - scale) > 0.001 {
            metalLayer.contentsScale = scale
        }
        let targetDrawableSize = CGSize(width: pxW, height: pxH)
        if Int(metalLayer.drawableSize.width) != pxW || Int(metalLayer.drawableSize.height) != pxH {
            metalLayer.drawableSize = targetDrawableSize
        }

        // On-demand HDR: only allocate 64-bit .rgba16Float swapchains on true EDR displays (e.g., XDR).
        // Standard SDR displays use 32-bit .bgra8Unorm_srgb (halving swapchain VRAM & memory bandwidth).
        let rawEDR = Float(window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0)
        let useEDR = rawEDR > 1.05
        let targetFormat: MTLPixelFormat = useEDR ? .rgba16Float : .bgra8Unorm_srgb
        if metalLayer.pixelFormat != targetFormat {
            metalLayer.pixelFormat = targetFormat
            metalLayer.wantsExtendedDynamicRangeContent = useEDR
            metalLayer.colorspace = CGColorSpace(
                name: useEDR ? CGColorSpace.extendedLinearSRGB : CGColorSpace.sRGB
            )
        }

        renderWorker?.updateMetrics(HeliosDisplayRenderWorker.SurfaceMetrics(
            boundsSize: boundsSize,
            drawablePixelSize: targetDrawableSize,
            edrHeadroom: useEDR ? min(max(rawEDR, 1.0), 1.42) : 1.0
        ))
    }

    private func startDisplayLink() {
        stopDisplayLink()
        guard window != nil, !isInvalidated else { return }
        let proxy = HeliosDisplayLinkProxy(owner: self)
        let link = self.displayLink(target: proxy, selector: #selector(HeliosDisplayLinkProxy.onDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.displayLinkProxy = proxy
        self.displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil
    }

    fileprivate func handleDisplayLinkTick() {
        guard !isInvalidated else { return }
        renderWorker?.scheduleFrame()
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
}
