import AppKit
import Foundation
import QuartzCore
import WorkinOnItCore

/// Hero-display-only AppKit HUD overlay containing:
/// 1) Floating edge-aware Agent vessel labels (with live + hovered trajectory emphasis)
/// 2) Auto-hiding bottom-right frosted-glass control group (`活动` | `视角`)
/// 3) Mutually exclusive frosted panels for the Token Voyage Leaderboard (`航行活动`) and Camera controls (`视角控制`)
@MainActor
final class HeliosCameraOverlayView: NSView {
    private enum ActivePanel {
        case none
        case activity
        case camera
    }

    private let onUpdateCamera: (((inout HeliosCameraState) -> Void), Bool) -> Void
    private let onResetCamera: () -> Void
    private let currentEffectiveCamera: () -> (zoom: Float, yawDeg: Float, pitchDeg: Float, autoRotate: Bool)
    private let onHoverAgent: (AgentToolKind?) -> Void
    private let onRequestUnlock: (() -> Void)?
    private let exitShortcutTitle: String?
    private let onExpandedChanged: ((Bool) -> Void)?

    private final class LabelSlot {
        let container: CALayer
        let ringLayer: CAShapeLayer
        let leaderLayer: CAShapeLayer
        let underlineLayer: CAShapeLayer
        let textLayer: CATextLayer
        var lastLabel: String = ""
        var lastState: AgentSessionState?
        var lastHighlighted: Bool = false
        var lastDimmed: Bool = false
        var lastSide: Int?
        var lastColor: NSColor?
        var lastGeometry: CalloutResolvedLayout?
        var lastGeomHighlighted: Bool = false

        init(
            container: CALayer,
            ringLayer: CAShapeLayer,
            leaderLayer: CAShapeLayer,
            underlineLayer: CAShapeLayer,
            textLayer: CATextLayer
        ) {
            self.container = container
            self.ringLayer = ringLayer
            self.leaderLayer = leaderLayer
            self.underlineLayer = underlineLayer
            self.textLayer = textLayer
        }
    }

    // Floating Agent labels layer (bottom-left AppKit coordinates)
    private let labelsHostLayer = CALayer()
    private var labelSlots: [LabelSlot] = []
    private var calloutSolver = AgentCalloutLayoutSolver()
    private var lastCalloutUptime: TimeInterval = 0
    private var cachedLabelWidths: [AgentToolKind: (label: String, highlighted: Bool, width: CGFloat)] = [:]

    // Unified bottom-right pill bar (default hidden, fades in on mouse activity, hides after 3s stillness)
    private let controlGroupEffectView = NSVisualEffectView()
    private let unlockPillBtn = NSButton(title: "解锁", target: nil, action: nil)
    private let activityPillBtn = NSButton(title: "活动", target: nil, action: nil)
    private let cameraPillBtn = NSButton(title: "视角", target: nil, action: nil)

    // Camera panel
    private let cameraPanelEffectView = NSVisualEffectView()
    private let cameraAccentLayer = CAGradientLayer()
    private let zoomSlider = NSSlider(value: 1.0, minValue: HeliosCameraState.minZoom, maxValue: HeliosCameraState.maxZoom, target: nil, action: nil)
    private let yawSlider = NSSlider(value: 0.0, minValue: -180.0, maxValue: 180.0, target: nil, action: nil)
    private let pitchSlider = NSSlider(value: 32.0, minValue: HeliosCameraState.minPitchDeg, maxValue: HeliosCameraState.maxPitchDeg, target: nil, action: nil)
    private let zoomReadout = NSTextField(labelWithString: "1.00×")
    private let yawReadout = NSTextField(labelWithString: "0°")
    private let pitchReadout = NSTextField(labelWithString: "32°")
    private let autoRotateSwitch = NSSwitch()

    // Activity leaderboard panel
    private let activityPanelEffectView = NSVisualEffectView()
    private let activityAccentLayer = CAGradientLayer()
    private let activityCountLabel = NSTextField(labelWithString: "0 个 Agent")
    private let activityScrollView = NSScrollView()
    private let activityDocumentView = FlippedDocumentView()
    private let activityRowsStack = NSStackView()
    private let activityEmptyView = NSView()
    private var activityScrollHeightConstraint: NSLayoutConstraint?

    // Dynamic state
    private var showHeadline: Bool = true
    private var latestSnapshot: AgentStatusSnapshot = .empty()
    private var activePanel: ActivePanel = .none
    private var controlsVisible = false
    private var controlsHideTask: Task<Void, Never>?
    private var lastAutoSyncTime: TimeInterval = 0
    private var hoveredTool: AgentToolKind?
    private var rowViewsByTool: [AgentToolKind: VoyageAgentRowView] = [:]
    private var orderedRowTools: [AgentToolKind] = []

    var hasExpandedPanel: Bool {
        activePanel != .none
    }

    init(
        frame: NSRect,
        preferences: ThemePreferences,
        exitShortcutTitle: String? = nil,
        onUpdateCamera: @escaping (((inout HeliosCameraState) -> Void), Bool) -> Void,
        onResetCamera: @escaping () -> Void,
        currentEffectiveCamera: @escaping () -> (zoom: Float, yawDeg: Float, pitchDeg: Float, autoRotate: Bool),
        onHoverAgent: @escaping (AgentToolKind?) -> Void,
        onRequestUnlock: (() -> Void)? = nil,
        onExpandedChanged: ((Bool) -> Void)? = nil
    ) {
        self.onUpdateCamera = onUpdateCamera
        self.onResetCamera = onResetCamera
        self.currentEffectiveCamera = currentEffectiveCamera
        self.onHoverAgent = onHoverAgent
        self.onRequestUnlock = onRequestUnlock
        self.exitShortcutTitle = exitShortcutTitle
        self.onExpandedChanged = onExpandedChanged
        self.showHeadline = preferences.showHeadline
        super.init(frame: frame)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        setupLabelsLayer()
        setupControlGroup()
        setupCameraPanel()
        setupActivityPanel()
        setupConstraints()
        syncFromCamera(force: true)
        updateControlPillStyles()
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localSelf = superview.map { convert(point, from: $0) } ?? point
        if controlsVisible, controlGroupEffectView.alphaValue > 0.05,
           let hit = controlGroupEffectView.hitTest(localSelf) {
            return hit
        }
        if !cameraPanelEffectView.isHidden, let hit = cameraPanelEffectView.hitTest(localSelf) {
            return hit
        }
        if !activityPanelEffectView.isHidden, let hit = activityPanelEffectView.hitTest(localSelf) {
            return hit
        }
        // Let canvas drag-orbit & scroll-zoom pass directly through to HeliosMetalView
        return nil
    }

    override func scrollWheel(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if (!activityPanelEffectView.isHidden && activityPanelEffectView.frame.contains(pt))
            || (!cameraPanelEffectView.isHidden && cameraPanelEffectView.frame.contains(pt)) {
            return
        }
        super.scrollWheel(with: event)
    }

    func updatePreferences(_ preferences: ThemePreferences) {
        self.showHeadline = preferences.showHeadline
    }

    func updateStatus(_ snapshot: AgentStatusSnapshot) {
        latestSnapshot = snapshot
        if activePanel == .activity {
            refreshActivityPanel()
        }
    }

    func notifyPointerActivity() {
        if !controlsVisible {
            controlsVisible = true
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                controlGroupEffectView.animator().alphaValue = 0.90
            }
        }
        scheduleControlsAutoHide()
    }

    func invalidate() {
        controlsHideTask?.cancel()
        controlsHideTask = nil
        setHoveredTool(nil)
        calloutSolver.reset()
        lastCalloutUptime = 0
        cachedLabelWidths.removeAll()
    }

    func updateScale(_ scale: CGFloat) {
        let clamped = max(1.0, scale)
        labelsHostLayer.contentsScale = clamped
        for slot in labelSlots {
            slot.container.contentsScale = clamped
            slot.ringLayer.contentsScale = clamped
            slot.leaderLayer.contentsScale = clamped
            slot.underlineLayer.contentsScale = clamped
            slot.textLayer.contentsScale = clamped
        }
        cameraAccentLayer.contentsScale = clamped
        activityAccentLayer.contentsScale = clamped
    }

    func syncFromCamera(force: Bool = false) {
        guard activePanel == .camera || force else { return }
        let now = Date().timeIntervalSince1970
        if !force, now - lastAutoSyncTime < 0.10 { return }
        lastAutoSyncTime = now

        let cam = currentEffectiveCamera()
        zoomSlider.doubleValue = Double(cam.zoom)
        yawSlider.doubleValue = Double(cam.yawDeg)
        pitchSlider.doubleValue = Double(cam.pitchDeg)

        zoomReadout.stringValue = String(format: "%.2f×", cam.zoom)
        yawReadout.stringValue = String(format: "%+.0f°", cam.yawDeg == 0 ? 0 : cam.yawDeg)
        pitchReadout.stringValue = String(format: "%.0f°", cam.pitchDeg)
        autoRotateSwitch.state = cam.autoRotate ? .on : .off
    }

    func updateAgentLabels(_ labels: [HeroAgentLabel], sunScreenPoint: CGPoint? = nil) {
        let viewW = bounds.width
        let viewH = bounds.height
        let scale = max(1.0, window?.backingScaleFactor ?? labelsHostLayer.contentsScale)
        let textH: CGFloat = 16.0

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let dt: Double
        if lastCalloutUptime > 0 {
            dt = max(0.001, min(0.05, nowUptime - lastCalloutUptime))
        } else {
            dt = 1.0 / 60.0
        }
        lastCalloutUptime = nowUptime

        var uniqueLabels: [HeroAgentLabel] = []
        uniqueLabels.reserveCapacity(labels.count)
        var seenTools: Set<AgentToolKind> = []
        seenTools.reserveCapacity(labels.count)
        for item in labels where seenTools.insert(item.tool).inserted {
            uniqueLabels.append(item)
        }

        var anchors: [CalloutAnchorInput] = []
        anchors.reserveCapacity(uniqueLabels.count)
        for item in uniqueLabels {
            let width: CGFloat
            if let cached = cachedLabelWidths[item.tool],
               cached.label == item.label,
               cached.highlighted == item.isHighlighted {
                width = cached.width
            } else {
                let font = NSFont.systemFont(ofSize: 11.5, weight: item.isHighlighted ? .semibold : .medium)
                let measured = ceil((item.label as NSString).size(withAttributes: [.font: font]).width) + 2.0
                cachedLabelWidths[item.tool] = (item.label, item.isHighlighted, measured)
                width = measured
            }
            anchors.append(CalloutAnchorInput(
                id: item.tool.rawValue,
                anchorX: Double(item.point.x),
                anchorY: Double(item.point.y),
                textWidth: Double(width),
                textHeight: Double(textH),
                isHighlighted: item.isHighlighted
            ))
        }

        let sunPt = sunScreenPoint.map { (x: Double($0.x), y: Double($0.y)) }
        let resolvedList = calloutSolver.solve(
            anchors: anchors,
            sunScreenPoint: sunPt,
            viewportWidth: Double(viewW),
            viewportHeight: Double(viewH),
            dt: dt,
            safeTopInset: showHeadline ? 96.0 : 32.0,
            safeBottomInset: 64.0
        )
        let resolvedByID = Dictionary(uniqueKeysWithValues: resolvedList.map { ($0.id, $0) })

        if uniqueLabels.count > labelSlots.count {
            for _ in labelSlots.count..<uniqueLabels.count {
                labelSlots.append(makeLabelSlot(scale: scale))
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for (index, slot) in labelSlots.enumerated() {
            guard index < uniqueLabels.count,
                  let resolved = resolvedByID[uniqueLabels[index].tool.rawValue]
            else {
                if !slot.container.isHidden {
                    slot.container.isHidden = true
                }
                continue
            }

            let item = uniqueLabels[index]
            if slot.container.isHidden {
                slot.container.isHidden = false
            }
            if slot.container.frame != bounds {
                slot.container.frame = bounds
                slot.ringLayer.frame = bounds
                slot.leaderLayer.frame = bounds
                slot.underlineLayer.frame = bounds
            }

            let contentChanged = (slot.lastLabel != item.label || slot.lastHighlighted != item.isHighlighted)
            if contentChanged {
                let font = NSFont.systemFont(ofSize: 11.5, weight: item.isHighlighted ? .semibold : .medium)
                slot.textLayer.font = font
                slot.textLayer.string = item.label
                slot.lastLabel = item.label
            }

            if contentChanged || slot.lastSide != resolved.side {
                slot.textLayer.alignmentMode = resolved.side > 0 ? .left : .right
                slot.lastSide = resolved.side
            }

            // Snap CATextLayer origin to physical Retina pixels so glyphs never shimmer.
            let snappedX = (CGFloat(resolved.textOriginX) * scale).rounded() / scale
            let snappedY = (CGFloat(resolved.textOriginY) * scale).rounded() / scale
            let nextTextFrame = CGRect(x: snappedX, y: snappedY, width: CGFloat(resolved.textWidth), height: textH)
            if slot.textLayer.frame != nextTextFrame {
                slot.textLayer.frame = nextTextFrame
            }

            if slot.lastGeometry != resolved || slot.lastGeomHighlighted != item.isHighlighted {
                let ringRadius: CGFloat = item.isHighlighted ? 4.8 : 3.6
                let ringRect = CGRect(
                    x: CGFloat(resolved.anchorX) - ringRadius,
                    y: CGFloat(resolved.anchorY) - ringRadius,
                    width: ringRadius * 2.0,
                    height: ringRadius * 2.0
                )
                slot.ringLayer.path = CGPath(ellipseIn: ringRect, transform: nil)
                slot.ringLayer.lineWidth = item.isHighlighted ? 1.2 : 0.9

                let leaderPath = CGMutablePath()
                leaderPath.move(to: CGPoint(x: resolved.lineStartX, y: resolved.lineStartY))
                leaderPath.addLine(to: CGPoint(x: resolved.kneeX, y: resolved.kneeY))
                leaderPath.addLine(to: CGPoint(x: resolved.shelfEndX, y: resolved.shelfEndY))
                slot.leaderLayer.path = leaderPath
                slot.leaderLayer.lineWidth = item.isHighlighted ? 1.15 : 0.85

                let underlinePath = CGMutablePath()
                underlinePath.move(to: CGPoint(x: resolved.shelfEndX, y: resolved.shelfEndY))
                underlinePath.addLine(to: CGPoint(x: resolved.underlineKneeX, y: resolved.underlineY))
                underlinePath.addLine(to: CGPoint(x: resolved.underlineEndX, y: resolved.underlineY))
                slot.underlineLayer.path = underlinePath
                slot.underlineLayer.lineWidth = item.isHighlighted ? 0.90 : 0.65

                slot.lastGeometry = resolved
                slot.lastGeomHighlighted = item.isHighlighted
            }

            let styleChanged = contentChanged
                || slot.lastState != item.state
                || slot.lastDimmed != item.isDimmed
                || slot.lastColor != item.srgbColor
            if styleChanged {
                let ringAlpha: CGFloat
                let leaderAlpha: CGFloat
                let underlineAlpha: CGFloat
                let textAlpha: CGFloat
                if item.isHighlighted {
                    ringAlpha = 0.98
                    leaderAlpha = 0.86
                    underlineAlpha = 0.64
                    textAlpha = 0.98
                } else if item.isDimmed {
                    ringAlpha = 0.24
                    leaderAlpha = 0.14
                    underlineAlpha = 0.09
                    textAlpha = 0.24
                } else if item.state == .idle {
                    ringAlpha = 0.36
                    leaderAlpha = 0.22
                    underlineAlpha = 0.14
                    textAlpha = 0.42
                } else {
                    let isElevated = (item.state == .waiting || item.state == .error)
                    ringAlpha = item.state == .completed ? 0.58 : 0.84
                    leaderAlpha = item.state == .completed ? 0.34 : (isElevated ? 0.56 : 0.48)
                    underlineAlpha = item.state == .completed ? 0.20 : 0.30
                    textAlpha = isElevated ? 0.84 : 0.74
                }

                let champagneGold = NSColor(srgbRed: 0.965, green: 0.863, blue: 0.604, alpha: 1.0)
                let strokeBase = item.isHighlighted ? champagneGold : item.srgbColor
                slot.ringLayer.strokeColor = strokeBase.withAlphaComponent(ringAlpha).cgColor
                slot.leaderLayer.strokeColor = strokeBase.withAlphaComponent(leaderAlpha).cgColor
                slot.underlineLayer.strokeColor = strokeBase.withAlphaComponent(underlineAlpha).cgColor

                let textTint = item.isHighlighted
                    ? NSColor(srgbRed: 0.980, green: 0.929, blue: 0.780, alpha: textAlpha)
                    : NSColor(white: 0.94, alpha: textAlpha)
                slot.textLayer.foregroundColor = textTint.cgColor
                slot.container.zPosition = item.isHighlighted ? 10 : 0

                slot.lastState = item.state
                slot.lastHighlighted = item.isHighlighted
                slot.lastDimmed = item.isDimmed
                slot.lastColor = item.srgbColor
            }
        }

        CATransaction.commit()

        if activePanel == .camera {
            let cam = currentEffectiveCamera()
            if cam.autoRotate {
                syncFromCamera(force: false)
            }
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        labelsHostLayer.frame = bounds
        for slot in labelSlots {
            slot.container.frame = bounds
            slot.ringLayer.frame = bounds
            slot.leaderLayer.frame = bounds
            slot.underlineLayer.frame = bounds
        }
        CATransaction.commit()

        layoutAccentBar(cameraAccentLayer, in: cameraPanelEffectView)
        layoutAccentBar(activityAccentLayer, in: activityPanelEffectView)

        let docWidth = activityScrollView.contentView.bounds.width
        if docWidth > 1, abs(activityDocumentView.frame.size.width - docWidth) > 0.5 {
            var docFrame = activityDocumentView.frame
            docFrame.size.width = docWidth
            activityDocumentView.frame = docFrame
        }
    }

    // MARK: - Private Setup

    private func setupLabelsLayer() {
        labelsHostLayer.frame = bounds
        labelsHostLayer.masksToBounds = false
        layer?.addSublayer(labelsHostLayer)

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        for _ in 0..<16 {
            labelSlots.append(makeLabelSlot(scale: scale))
        }
    }

    private func makeLabelSlot(scale: CGFloat) -> LabelSlot {
        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let hostBounds = labelsHostLayer.bounds

        let container = CALayer()
        container.frame = hostBounds
        container.masksToBounds = false
        container.isHidden = true
        container.contentsScale = scale

        func makeShapeLayer() -> CAShapeLayer {
            let shape = CAShapeLayer()
            shape.frame = hostBounds
            shape.masksToBounds = false
            shape.contentsScale = scale
            shape.fillColor = NSColor.clear.cgColor
            shape.lineCap = .round
            shape.lineJoin = .round
            return shape
        }

        let ringLayer = makeShapeLayer()
        let leaderLayer = makeShapeLayer()
        let underlineLayer = makeShapeLayer()

        let textLayer = CATextLayer()
        textLayer.font = font
        textLayer.fontSize = 11.5
        textLayer.contentsScale = scale
        textLayer.isWrapped = false
        textLayer.truncationMode = .none
        textLayer.shadowColor = NSColor.black.cgColor
        textLayer.shadowOpacity = 0.78
        textLayer.shadowRadius = 3
        textLayer.shadowOffset = CGSize(width: 0, height: -1)

        container.addSublayer(underlineLayer)
        container.addSublayer(leaderLayer)
        container.addSublayer(ringLayer)
        container.addSublayer(textLayer)
        labelsHostLayer.addSublayer(container)

        return LabelSlot(
            container: container,
            ringLayer: ringLayer,
            leaderLayer: leaderLayer,
            underlineLayer: underlineLayer,
            textLayer: textLayer
        )
    }

    private func configureGlass(_ view: NSVisualEffectView, radius: CGFloat, borderAlpha: CGFloat = 0.18) {
        view.material = .hudWindow
        view.blendingMode = .withinWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.masksToBounds = true
        view.layer?.backgroundColor = NSColor(srgbRed: 0.055, green: 0.060, blue: 0.075, alpha: 0.44).cgColor
        view.layer?.borderWidth = 0.75
        view.layer?.borderColor = NSColor(srgbRed: 0.96, green: 0.88, blue: 0.70, alpha: borderAlpha).cgColor
        view.translatesAutoresizingMaskIntoConstraints = false
    }

    private func installEclipseAccentBar(on panel: NSVisualEffectView, layer accentLayer: CAGradientLayer) {
        accentLayer.colors = [
            NSColor.clear.cgColor,
            NSColor(srgbRed: 0.910, green: 0.757, blue: 0.431, alpha: 0.65).cgColor,
            NSColor(srgbRed: 0.973, green: 0.886, blue: 0.667, alpha: 0.90).cgColor,
            NSColor(srgbRed: 0.910, green: 0.757, blue: 0.431, alpha: 0.65).cgColor,
            NSColor.clear.cgColor,
        ]
        accentLayer.locations = [0.0, 0.16, 0.50, 0.84, 1.0]
        accentLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        accentLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        panel.layer?.addSublayer(accentLayer)
    }

    private func layoutAccentBar(_ accentLayer: CAGradientLayer, in panel: NSVisualEffectView) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = max(0, panel.bounds.width - 24)
        accentLayer.frame = CGRect(x: 12, y: max(0, panel.bounds.height - 1.5), width: w, height: 1.5)
        CATransaction.commit()
    }

    private func setupControlGroup() {
        configureGlass(controlGroupEffectView, radius: 16, borderAlpha: 0.20)
        controlGroupEffectView.alphaValue = 0.0

        func configurePillButton(_ button: NSButton, title: String, symbolName: String, fallbackSymbol: String? = nil, action: Selector) {
            button.title = title
            button.target = self
            button.action = action
            button.isBordered = false
            button.alignment = .center
            button.imagePosition = .imageLeading
            button.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            let symbolImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)
                ?? fallbackSymbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: title) }
            if let symbol = symbolImage?.withSymbolConfiguration(.init(pointSize: 11, weight: .medium)) {
                button.image = symbol
            }
            button.wantsLayer = true
            button.layer?.cornerRadius = 11.5
            button.translatesAutoresizingMaskIntoConstraints = false
        }

        func makePillDivider() -> NSView {
            let line = NSView()
            line.wantsLayer = true
            line.layer?.backgroundColor = NSColor(srgbRed: 0.96, green: 0.88, blue: 0.70, alpha: 0.18).cgColor
            line.translatesAutoresizingMaskIntoConstraints = false
            return line
        }

        configurePillButton(activityPillBtn, title: "活动", symbolName: "paperplane", action: #selector(toggleActivityPanel))
        configurePillButton(cameraPillBtn, title: "视角", symbolName: "viewfinder", action: #selector(toggleCameraPanel))

        let mainDivider = makePillDivider()
        controlGroupEffectView.addSubview(activityPillBtn)
        controlGroupEffectView.addSubview(mainDivider)
        controlGroupEffectView.addSubview(cameraPillBtn)
        addSubview(controlGroupEffectView)

        var constraints: [NSLayoutConstraint] = [
            activityPillBtn.centerYAnchor.constraint(equalTo: controlGroupEffectView.centerYAnchor),
            activityPillBtn.widthAnchor.constraint(equalToConstant: 66),
            activityPillBtn.heightAnchor.constraint(equalToConstant: 24),

            mainDivider.leadingAnchor.constraint(equalTo: activityPillBtn.trailingAnchor, constant: 4),
            mainDivider.centerYAnchor.constraint(equalTo: controlGroupEffectView.centerYAnchor),
            mainDivider.widthAnchor.constraint(equalToConstant: 1),
            mainDivider.heightAnchor.constraint(equalToConstant: 14),

            cameraPillBtn.leadingAnchor.constraint(equalTo: mainDivider.trailingAnchor, constant: 4),
            cameraPillBtn.trailingAnchor.constraint(equalTo: controlGroupEffectView.trailingAnchor, constant: -4),
            cameraPillBtn.centerYAnchor.constraint(equalTo: controlGroupEffectView.centerYAnchor),
            cameraPillBtn.widthAnchor.constraint(equalToConstant: 66),
            cameraPillBtn.heightAnchor.constraint(equalToConstant: 24),
        ]

        if onRequestUnlock != nil {
            configurePillButton(
                unlockPillBtn,
                title: "解锁",
                symbolName: "touchid",
                fallbackSymbol: "lock.open",
                action: #selector(requestUnlockPressed)
            )
            if let exitShortcutTitle, !exitShortcutTitle.isEmpty {
                unlockPillBtn.toolTip = "使用触控 ID 或密码解锁退出（快捷键：\(exitShortcutTitle)）"
            } else {
                unlockPillBtn.toolTip = "使用触控 ID 或密码解锁退出"
            }
            let unlockDivider = makePillDivider()
            controlGroupEffectView.addSubview(unlockPillBtn)
            controlGroupEffectView.addSubview(unlockDivider)
            constraints.append(contentsOf: [
                unlockPillBtn.leadingAnchor.constraint(equalTo: controlGroupEffectView.leadingAnchor, constant: 4),
                unlockPillBtn.centerYAnchor.constraint(equalTo: controlGroupEffectView.centerYAnchor),
                unlockPillBtn.widthAnchor.constraint(equalToConstant: 66),
                unlockPillBtn.heightAnchor.constraint(equalToConstant: 24),

                unlockDivider.leadingAnchor.constraint(equalTo: unlockPillBtn.trailingAnchor, constant: 4),
                unlockDivider.centerYAnchor.constraint(equalTo: controlGroupEffectView.centerYAnchor),
                unlockDivider.widthAnchor.constraint(equalToConstant: 1),
                unlockDivider.heightAnchor.constraint(equalToConstant: 14),

                activityPillBtn.leadingAnchor.constraint(equalTo: unlockDivider.trailingAnchor, constant: 4),
            ])
        } else {
            constraints.append(
                activityPillBtn.leadingAnchor.constraint(equalTo: controlGroupEffectView.leadingAnchor, constant: 4)
            )
        }

        NSLayoutConstraint.activate(constraints)
    }

    private func setupCameraPanel() {
        configureGlass(cameraPanelEffectView, radius: 14, borderAlpha: 0.18)
        installEclipseAccentBar(on: cameraPanelEffectView, layer: cameraAccentLayer)
        cameraPanelEffectView.isHidden = true
        cameraPanelEffectView.alphaValue = 0.96

        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: "视角控制")
        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = NSColor(srgbRed: 0.965, green: 0.953, blue: 0.925, alpha: 0.94)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let collapseBtn = makeCollapseButton()
        headerView.addSubview(titleLabel)
        headerView.addSubview(collapseBtn)

        func makeSliderRow(label: String, slider: NSSlider, readout: NSTextField, action: Selector) -> NSStackView {
            let nameLabel = NSTextField(labelWithString: label)
            nameLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
            nameLabel.textColor = NSColor(white: 0.88, alpha: 0.78)
            nameLabel.widthAnchor.constraint(equalToConstant: 32).isActive = true

            slider.target = self
            slider.action = action
            slider.controlSize = .small
            slider.isContinuous = true
            slider.widthAnchor.constraint(equalToConstant: 138).isActive = true

            readout.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            readout.textColor = NSColor(white: 0.92, alpha: 0.84)
            readout.alignment = .right
            readout.widthAnchor.constraint(equalToConstant: 44).isActive = true

            let row = NSStackView(views: [nameLabel, slider, readout])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            return row
        }

        let zoomRow = makeSliderRow(label: "远近", slider: zoomSlider, readout: zoomReadout, action: #selector(zoomChanged))
        let yawRow = makeSliderRow(label: "旋转", slider: yawSlider, readout: yawReadout, action: #selector(yawChanged))
        let pitchRow = makeSliderRow(label: "俯仰", slider: pitchSlider, readout: pitchReadout, action: #selector(pitchChanged))

        let footerView = NSView()
        footerView.translatesAutoresizingMaskIntoConstraints = false

        let autoLabel = NSTextField(labelWithString: "自动旋转")
        autoLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        autoLabel.textColor = NSColor(white: 0.88, alpha: 0.78)
        autoLabel.translatesAutoresizingMaskIntoConstraints = false

        autoRotateSwitch.target = self
        autoRotateSwitch.action = #selector(autoRotateToggled)
        autoRotateSwitch.controlSize = .small
        autoRotateSwitch.translatesAutoresizingMaskIntoConstraints = false

        let resetBtn = NSButton(title: "重置", target: self, action: #selector(resetPressed))
        resetBtn.isBordered = false
        resetBtn.alignment = .center
        resetBtn.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        resetBtn.contentTintColor = NSColor(srgbRed: 0.965, green: 0.863, blue: 0.604, alpha: 0.95)
        resetBtn.wantsLayer = true
        resetBtn.layer?.backgroundColor = NSColor(srgbRed: 0.925, green: 0.761, blue: 0.424, alpha: 0.16).cgColor
        resetBtn.layer?.cornerRadius = 6
        resetBtn.translatesAutoresizingMaskIntoConstraints = false

        footerView.addSubview(autoLabel)
        footerView.addSubview(autoRotateSwitch)
        footerView.addSubview(resetBtn)

        let stack = NSStackView(views: [headerView, zoomRow, yawRow, pitchRow, footerView])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        cameraPanelEffectView.addSubview(stack)
        addSubview(cameraPanelEffectView)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cameraPanelEffectView.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: cameraPanelEffectView.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: cameraPanelEffectView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: cameraPanelEffectView.trailingAnchor, constant: -14),

            headerView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 26),
            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            collapseBtn.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            collapseBtn.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            collapseBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
            collapseBtn.heightAnchor.constraint(equalToConstant: 23),

            footerView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerView.heightAnchor.constraint(equalToConstant: 26),
            autoLabel.leadingAnchor.constraint(equalTo: footerView.leadingAnchor),
            autoLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            autoRotateSwitch.leadingAnchor.constraint(equalTo: autoLabel.trailingAnchor, constant: 8),
            autoRotateSwitch.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            resetBtn.trailingAnchor.constraint(equalTo: footerView.trailingAnchor),
            resetBtn.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            resetBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
            resetBtn.heightAnchor.constraint(equalToConstant: 23),
        ])
    }

    private func setupActivityPanel() {
        configureGlass(activityPanelEffectView, radius: 14, borderAlpha: 0.18)
        installEclipseAccentBar(on: activityPanelEffectView, layer: activityAccentLayer)
        activityPanelEffectView.isHidden = true
        activityPanelEffectView.alphaValue = 0.96

        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: "航行活动")
        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = NSColor(srgbRed: 0.965, green: 0.953, blue: 0.925, alpha: 0.94)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        activityCountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        activityCountLabel.textColor = NSColor(srgbRed: 0.925, green: 0.776, blue: 0.471, alpha: 0.80)
        activityCountLabel.translatesAutoresizingMaskIntoConstraints = false

        let collapseBtn = makeCollapseButton()
        headerView.addSubview(titleLabel)
        headerView.addSubview(activityCountLabel)
        headerView.addSubview(collapseBtn)

        let topSeparator = makeHairlineSeparator()

        let bodyContainer = NSView()
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false

        activityScrollView.drawsBackground = false
        activityScrollView.backgroundColor = .clear
        activityScrollView.hasVerticalScroller = true
        activityScrollView.hasHorizontalScroller = false
        activityScrollView.autohidesScrollers = true
        activityScrollView.scrollerStyle = .overlay
        activityScrollView.borderType = .noBorder
        activityScrollView.translatesAutoresizingMaskIntoConstraints = false

        activityDocumentView.translatesAutoresizingMaskIntoConstraints = true
        activityDocumentView.autoresizingMask = [.width]
        activityDocumentView.frame = CGRect(x: 0, y: 0, width: 288, height: 104)
        activityScrollView.documentView = activityDocumentView

        activityRowsStack.orientation = .vertical
        activityRowsStack.alignment = .leading
        activityRowsStack.spacing = 5
        activityRowsStack.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        activityRowsStack.translatesAutoresizingMaskIntoConstraints = false
        activityDocumentView.addSubview(activityRowsStack)

        activityEmptyView.translatesAutoresizingMaskIntoConstraints = false
        activityEmptyView.isHidden = true

        let emptyTitle = NSTextField(labelWithString: "尚无航行记录")
        emptyTitle.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        emptyTitle.textColor = NSColor(srgbRed: 0.95, green: 0.93, blue: 0.89, alpha: 0.78)
        emptyTitle.alignment = .center
        emptyTitle.translatesAutoresizingMaskIntoConstraints = false

        let emptySubtitle = NSTextField(wrappingLabelWithString: "检测到 Agent 消耗 Token 后，将按 1 Token = 1 m 累计里程")
        emptySubtitle.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        emptySubtitle.textColor = NSColor(white: 0.82, alpha: 0.56)
        emptySubtitle.alignment = .center
        emptySubtitle.maximumNumberOfLines = 2
        emptySubtitle.translatesAutoresizingMaskIntoConstraints = false

        activityEmptyView.addSubview(emptyTitle)
        activityEmptyView.addSubview(emptySubtitle)

        bodyContainer.addSubview(activityScrollView)
        bodyContainer.addSubview(activityEmptyView)

        let bottomSeparator = makeHairlineSeparator()

        let footerView = NSView()
        footerView.translatesAutoresizingMaskIntoConstraints = false

        let hintLabel = NSTextField(labelWithString: "悬浮可查看 3D 飞行轨迹")
        hintLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        hintLabel.textColor = NSColor(srgbRed: 0.94, green: 0.83, blue: 0.58, alpha: 0.72)
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        let scaleLabel = NSTextField(labelWithString: "1 Token = 1 m")
        scaleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        scaleLabel.textColor = NSColor(white: 0.85, alpha: 0.52)
        scaleLabel.alignment = .right
        scaleLabel.translatesAutoresizingMaskIntoConstraints = false

        footerView.addSubview(hintLabel)
        footerView.addSubview(scaleLabel)

        activityPanelEffectView.addSubview(headerView)
        activityPanelEffectView.addSubview(topSeparator)
        activityPanelEffectView.addSubview(bodyContainer)
        activityPanelEffectView.addSubview(bottomSeparator)
        activityPanelEffectView.addSubview(footerView)
        addSubview(activityPanelEffectView)

        let heightConstraint = bodyContainer.heightAnchor.constraint(equalToConstant: 104)
        activityScrollHeightConstraint = heightConstraint

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: activityPanelEffectView.topAnchor, constant: 6),
            headerView.leadingAnchor.constraint(equalTo: activityPanelEffectView.leadingAnchor, constant: 14),
            headerView.trailingAnchor.constraint(equalTo: activityPanelEffectView.trailingAnchor, constant: -14),
            headerView.heightAnchor.constraint(equalToConstant: 32),

            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            activityCountLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            activityCountLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor, constant: 0.5),

            collapseBtn.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            collapseBtn.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            collapseBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
            collapseBtn.heightAnchor.constraint(equalToConstant: 23),

            topSeparator.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 2),
            topSeparator.leadingAnchor.constraint(equalTo: activityPanelEffectView.leadingAnchor, constant: 12),
            topSeparator.trailingAnchor.constraint(equalTo: activityPanelEffectView.trailingAnchor, constant: -12),
            topSeparator.heightAnchor.constraint(equalToConstant: 1),

            bodyContainer.topAnchor.constraint(equalTo: topSeparator.bottomAnchor, constant: 6),
            bodyContainer.leadingAnchor.constraint(equalTo: activityPanelEffectView.leadingAnchor, constant: 10),
            bodyContainer.trailingAnchor.constraint(equalTo: activityPanelEffectView.trailingAnchor, constant: -10),
            heightConstraint,

            activityScrollView.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            activityScrollView.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
            activityScrollView.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            activityScrollView.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),

            activityRowsStack.topAnchor.constraint(equalTo: activityDocumentView.topAnchor),
            activityRowsStack.leadingAnchor.constraint(equalTo: activityDocumentView.leadingAnchor),
            activityRowsStack.trailingAnchor.constraint(equalTo: activityDocumentView.trailingAnchor),

            activityEmptyView.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            activityEmptyView.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
            activityEmptyView.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            activityEmptyView.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),

            emptyTitle.centerXAnchor.constraint(equalTo: activityEmptyView.centerXAnchor),
            emptyTitle.centerYAnchor.constraint(equalTo: activityEmptyView.centerYAnchor, constant: -13),
            emptySubtitle.topAnchor.constraint(equalTo: emptyTitle.bottomAnchor, constant: 5),
            emptySubtitle.leadingAnchor.constraint(equalTo: activityEmptyView.leadingAnchor, constant: 18),
            emptySubtitle.trailingAnchor.constraint(equalTo: activityEmptyView.trailingAnchor, constant: -18),

            bottomSeparator.topAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: 6),
            bottomSeparator.leadingAnchor.constraint(equalTo: activityPanelEffectView.leadingAnchor, constant: 12),
            bottomSeparator.trailingAnchor.constraint(equalTo: activityPanelEffectView.trailingAnchor, constant: -12),
            bottomSeparator.heightAnchor.constraint(equalToConstant: 1),

            footerView.topAnchor.constraint(equalTo: bottomSeparator.bottomAnchor, constant: 2),
            footerView.bottomAnchor.constraint(equalTo: activityPanelEffectView.bottomAnchor, constant: -6),
            footerView.leadingAnchor.constraint(equalTo: activityPanelEffectView.leadingAnchor, constant: 14),
            footerView.trailingAnchor.constraint(equalTo: activityPanelEffectView.trailingAnchor, constant: -14),
            footerView.heightAnchor.constraint(equalToConstant: 24),

            hintLabel.leadingAnchor.constraint(equalTo: footerView.leadingAnchor),
            hintLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            scaleLabel.trailingAnchor.constraint(equalTo: footerView.trailingAnchor),
            scaleLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
        ])
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            controlGroupEffectView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            controlGroupEffectView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),
            controlGroupEffectView.heightAnchor.constraint(equalToConstant: 32),

            cameraPanelEffectView.widthAnchor.constraint(equalToConstant: 268),
            cameraPanelEffectView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            cameraPanelEffectView.bottomAnchor.constraint(equalTo: controlGroupEffectView.topAnchor, constant: -10),

            activityPanelEffectView.widthAnchor.constraint(equalToConstant: 308),
            activityPanelEffectView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            activityPanelEffectView.bottomAnchor.constraint(equalTo: controlGroupEffectView.topAnchor, constant: -10),
        ])
    }

    private func makeCollapseButton() -> NSButton {
        let btn = NSButton(title: "收起", target: self, action: #selector(collapsePanel))
        btn.isBordered = false
        btn.alignment = .center
        btn.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        btn.contentTintColor = NSColor(white: 0.90, alpha: 0.86)
        btn.wantsLayer = true
        btn.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.11).cgColor
        btn.layer?.cornerRadius = 6
        btn.translatesAutoresizingMaskIntoConstraints = false
        return btn
    }

    private func makeHairlineSeparator() -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor(srgbRed: 0.96, green: 0.88, blue: 0.70, alpha: 0.10).cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        return line
    }

    // MARK: - Controls Visibility & Panel Switching

    private func scheduleControlsAutoHide() {
        controlsHideTask?.cancel()
        guard activePanel == .none else { return }
        controlsHideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(3000))
            guard !Task.isCancelled, let self, self.activePanel == .none else { return }
            self.hideControlsAnimated()
        }
    }

    private func hideControlsAnimated() {
        controlsVisible = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.45
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            controlGroupEffectView.animator().alphaValue = 0.0
        }
    }

    private func setActivePanel(_ next: ActivePanel) {
        let wasExpanded = activePanel != .none
        let isExpandedNow = next != .none

        activePanel = next
        activityPanelEffectView.isHidden = (next != .activity)
        cameraPanelEffectView.isHidden = (next != .camera)
        updateControlPillStyles()

        if next != .activity {
            setHoveredTool(nil)
        }
        if next == .camera {
            syncFromCamera(force: true)
        } else if next == .activity {
            refreshActivityPanel()
        }

        if isExpandedNow {
            controlsHideTask?.cancel()
            controlsHideTask = nil
            if !controlsVisible {
                controlsVisible = true
                controlGroupEffectView.alphaValue = 0.90
            }
        } else {
            scheduleControlsAutoHide()
        }

        if wasExpanded != isExpandedNow {
            onExpandedChanged?(isExpandedNow)
        }
    }

    private func updateControlPillStyles() {
        func apply(button: NSButton, isSelected: Bool) {
            if isSelected {
                button.layer?.backgroundColor = NSColor(srgbRed: 0.925, green: 0.761, blue: 0.424, alpha: 0.22).cgColor
                button.contentTintColor = NSColor(srgbRed: 0.965, green: 0.863, blue: 0.604, alpha: 0.98)
            } else {
                button.layer?.backgroundColor = NSColor.clear.cgColor
                button.contentTintColor = NSColor(srgbRed: 0.957, green: 0.949, blue: 0.933, alpha: 0.84)
            }
        }
        apply(button: unlockPillBtn, isSelected: false)
        apply(button: activityPillBtn, isSelected: activePanel == .activity)
        apply(button: cameraPillBtn, isSelected: activePanel == .camera)
    }

    // MARK: - Activity Leaderboard Reuse & Hover Handling

    private func refreshActivityPanel() {
        let recordedShips = latestSnapshot.voyage.ships
        let liveStates = resolvedToolStates(from: latestSnapshot.sessions)
        let recordedTools = Set(recordedShips.map(\.tool))

        func livePriority(_ state: AgentSessionState) -> Int {
            switch state {
            case .error: 5
            case .waiting: 4
            case .working: 3
            case .completed: 2
            case .idle: 1
            }
        }

        var extraTools: Set<AgentToolKind> = []
        for (tool, state) in liveStates where state != .idle && !recordedTools.contains(tool) {
            extraTools.insert(tool)
        }
        for tool in latestSnapshot.liveProcessTools where !recordedTools.contains(tool) {
            extraTools.insert(tool)
        }

        let standbyShips: [VoyageShipSnapshot] = extraTools
            .sorted { lhs, rhs in
                let lp = livePriority(liveStates[lhs] ?? .idle)
                let rp = livePriority(liveStates[rhs] ?? .idle)
                if lp != rp { return lp > rp }
                let ln = lhs.defaultDisplayName
                let rn = rhs.defaultDisplayName
                if ln != rn { return ln.localizedCaseInsensitiveCompare(rn) == .orderedAscending }
                return lhs.rawValue < rhs.rawValue
            }
            .map { tool in
                VoyageShipSnapshot(
                    tool: tool,
                    displayName: tool.defaultDisplayName,
                    totalTokens: 0,
                    lastBurnAt: latestSnapshot.updatedAt
                )
            }

        let ships = recordedShips + standbyShips
        activityCountLabel.stringValue = "\(ships.count) 个 Agent"

        if ships.isEmpty {
            activityEmptyView.isHidden = false
            activityScrollView.isHidden = true
            activityScrollHeightConstraint?.constant = 104
            orderedRowTools = []
            for view in activityRowsStack.arrangedSubviews {
                activityRowsStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            if hoveredTool != nil {
                setHoveredTool(nil)
            }
            return
        }

        activityEmptyView.isHidden = true
        activityScrollView.isHidden = false

        let contentHeight = CGFloat(ships.count) * VoyageAgentRowView.rowHeight
            + CGFloat(max(0, ships.count - 1)) * 5.0
            + 8.0
        let targetHeight = min(368.0, contentHeight)
        activityScrollHeightConstraint?.constant = targetHeight

        let newOrder = ships.map(\.tool)
        if newOrder != orderedRowTools {
            for existing in activityRowsStack.arrangedSubviews {
                activityRowsStack.removeArrangedSubview(existing)
                existing.removeFromSuperview()
            }
            orderedRowTools = newOrder
            for ship in ships {
                let rowView = rowViewsByTool[ship.tool] ?? createRowView(for: ship.tool)
                activityRowsStack.addArrangedSubview(rowView)
                rowView.widthAnchor.constraint(equalTo: activityRowsStack.widthAnchor).isActive = true
            }
        }

        for (idx, ship) in ships.enumerated() {
            let rowView = rowViewsByTool[ship.tool] ?? createRowView(for: ship.tool)
            let state = liveStates[ship.tool] ?? .idle
            rowView.configure(
                rank: idx + 1,
                ship: ship,
                state: state,
                accentColor: Self.srgbColor(for: ship.tool),
                isHovered: hoveredTool == ship.tool
            )
        }

        let docWidth = max(
            260.0,
            activityScrollView.contentView.bounds.width > 0
                ? activityScrollView.contentView.bounds.width
                : 288.0
        )
        let targetDocFrame = CGRect(x: 0, y: 0, width: docWidth, height: contentHeight)
        if activityDocumentView.frame != targetDocFrame {
            activityDocumentView.frame = targetDocFrame
        }
        activityDocumentView.needsLayout = true

        if let hoveredTool, !newOrder.contains(hoveredTool) {
            setHoveredTool(nil)
        }
    }

    private func createRowView(for tool: AgentToolKind) -> VoyageAgentRowView {
        let row = VoyageAgentRowView(tool: tool) { [weak self] hoveredTarget, entered in
            self?.handleRowHover(tool: hoveredTarget, entered: entered)
        }
        rowViewsByTool[tool] = row
        return row
    }

    private func handleRowHover(tool: AgentToolKind, entered: Bool) {
        if entered {
            if hoveredTool != tool {
                setHoveredTool(tool)
            }
        } else if hoveredTool == tool {
            setHoveredTool(nil)
        }
    }

    private func setHoveredTool(_ nextTool: AgentToolKind?) {
        guard hoveredTool != nextTool else { return }
        if let prev = hoveredTool {
            rowViewsByTool[prev]?.setHovered(false)
        }
        hoveredTool = nextTool
        if let nextTool {
            rowViewsByTool[nextTool]?.setHovered(true)
        }
        onHoverAgent(nextTool)
    }

    private func resolvedToolStates(from sessions: [AgentSessionSnapshot]) -> [AgentToolKind: AgentSessionState] {
        func priority(_ s: AgentSessionState) -> Int {
            switch s {
            case .error: 5
            case .waiting: 4
            case .working: 3
            case .completed: 2
            case .idle: 1
            }
        }
        var result: [AgentToolKind: AgentSessionState] = [:]
        for session in sessions {
            if let existing = result[session.tool] {
                if priority(session.state) > priority(existing) {
                    result[session.tool] = session.state
                }
            } else {
                result[session.tool] = session.state
            }
        }
        return result
    }

    private static func srgbColor(for tool: AgentToolKind) -> NSColor {
        let lin = AgentVesselMath.linearColor(for: tool)
        let r = CGFloat(powf(max(0, lin.x), 1.0 / 2.2))
        let g = CGFloat(powf(max(0, lin.y), 1.0 / 2.2))
        let b = CGFloat(powf(max(0, lin.z), 1.0 / 2.2))
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    // MARK: - Actions

    @objc private func requestUnlockPressed() {
        if activePanel != .none {
            setActivePanel(.none)
        }
        onRequestUnlock?()
    }

    @objc private func toggleActivityPanel() {
        setActivePanel(activePanel == .activity ? .none : .activity)
    }

    @objc private func toggleCameraPanel() {
        setActivePanel(activePanel == .camera ? .none : .camera)
    }

    @objc private func collapsePanel() {
        setActivePanel(.none)
    }

    @objc private func zoomChanged() {
        let nextZoom = zoomSlider.doubleValue
        let persist = NSApp.currentEvent?.type == .leftMouseUp
        onUpdateCamera({ $0.zoom = HeliosCameraState.clampZoom(nextZoom) }, persist)
        zoomReadout.stringValue = String(format: "%.2f×", nextZoom)
    }

    @objc private func yawChanged() {
        let nextYaw = yawSlider.doubleValue
        let now = Date().timeIntervalSince1970
        let persist = NSApp.currentEvent?.type == .leftMouseUp
        onUpdateCamera({ state in
            if state.autoRotate { state.setAutoRotate(false, now: now) }
            state.yawDeg = HeliosCameraState.wrapDeg180(nextYaw)
        }, persist)
        yawReadout.stringValue = String(format: "%+.0f°", nextYaw == 0 ? 0 : nextYaw)
    }

    @objc private func pitchChanged() {
        let nextPitch = pitchSlider.doubleValue
        let now = Date().timeIntervalSince1970
        let persist = NSApp.currentEvent?.type == .leftMouseUp
        onUpdateCamera({ state in
            if state.autoRotate { state.setAutoRotate(false, now: now) }
            state.pitchDeg = HeliosCameraState.clampPitch(nextPitch)
        }, persist)
        pitchReadout.stringValue = String(format: "%.0f°", nextPitch)
    }

    @objc private func autoRotateToggled() {
        let enabled = autoRotateSwitch.state == .on
        let now = Date().timeIntervalSince1970
        onUpdateCamera({ $0.setAutoRotate(enabled, now: now) }, true)
        syncFromCamera(force: true)
    }

    @objc private func resetPressed() {
        onResetCamera()
        syncFromCamera(force: true)
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class VoyageAgentRowView: NSView {
    static let rowHeight: CGFloat = 58

    private let tool: AgentToolKind
    private let onHoverChanged: (AgentToolKind, Bool) -> Void

    private let rankLabel = NSTextField(labelWithString: "#1")
    private let dotView = NSView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    private let badgeContainer = NSView()
    private let distanceLabel = NSTextField(labelWithString: "")
    private let milestoneLabel = NSTextField(labelWithString: "")
    private let progressTrackView = NSView()
    private let progressFillView = NSView()

    private var accentColor: NSColor = .white
    private var progressFraction: CGFloat = 0
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(tool: AgentToolKind, onHoverChanged: @escaping (AgentToolKind, Bool) -> Void) {
        self.tool = tool
        self.onHoverChanged = onHoverChanged
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 0.75
        translatesAutoresizingMaskIntoConstraints = false

        rankLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        rankLabel.alignment = .left
        rankLabel.translatesAutoresizingMaskIntoConstraints = false

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5
        dotView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        nameLabel.textColor = NSColor(srgbRed: 0.965, green: 0.953, blue: 0.925, alpha: 0.94)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeContainer.wantsLayer = true
        badgeContainer.layer?.cornerRadius = 5
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        badgeLabel.alignment = .center
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(badgeLabel)

        distanceLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        distanceLabel.textColor = NSColor(srgbRed: 0.965, green: 0.945, blue: 0.895, alpha: 0.96)
        distanceLabel.alignment = .right
        distanceLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        distanceLabel.setContentHuggingPriority(.required, for: .horizontal)
        distanceLabel.translatesAutoresizingMaskIntoConstraints = false

        milestoneLabel.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        milestoneLabel.textColor = NSColor(white: 0.86, alpha: 0.62)
        milestoneLabel.lineBreakMode = .byTruncatingTail
        milestoneLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        milestoneLabel.translatesAutoresizingMaskIntoConstraints = false

        progressTrackView.wantsLayer = true
        progressTrackView.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.08).cgColor
        progressTrackView.layer?.cornerRadius = 1.5
        progressTrackView.layer?.masksToBounds = true
        progressTrackView.translatesAutoresizingMaskIntoConstraints = false

        progressFillView.wantsLayer = true
        progressFillView.layer?.cornerRadius = 1.5
        progressTrackView.addSubview(progressFillView)

        addSubview(rankLabel)
        addSubview(dotView)
        addSubview(nameLabel)
        addSubview(badgeContainer)
        addSubview(distanceLabel)
        addSubview(milestoneLabel)
        addSubview(progressTrackView)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.rowHeight),

            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            rankLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            rankLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),

            dotView.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 5),
            dotView.centerYAnchor.constraint(equalTo: rankLabel.centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: 7),
            dotView.heightAnchor.constraint(equalToConstant: 7),

            nameLabel.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 7),
            nameLabel.centerYAnchor.constraint(equalTo: rankLabel.centerYAnchor),

            badgeContainer.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 6),
            badgeContainer.centerYAnchor.constraint(equalTo: rankLabel.centerYAnchor),
            badgeContainer.trailingAnchor.constraint(lessThanOrEqualTo: distanceLabel.leadingAnchor, constant: -8),

            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 1.5),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -1.5),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 5),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -5),

            distanceLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            distanceLabel.centerYAnchor.constraint(equalTo: rankLabel.centerYAnchor),

            milestoneLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            milestoneLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            milestoneLabel.topAnchor.constraint(equalTo: rankLabel.bottomAnchor, constant: 6),

            progressTrackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            progressTrackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            progressTrackView.topAnchor.constraint(equalTo: milestoneLabel.bottomAnchor, constant: 5),
            progressTrackView.heightAnchor.constraint(equalToConstant: 3),
        ])

        applyHoverVisuals()
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged(tool, true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged(tool, false)
    }

    override func layout() {
        super.layout()
        let trackBounds = progressTrackView.bounds
        let fillW: CGFloat = progressFraction > 0 ? max(3.0, trackBounds.width * progressFraction) : 0
        progressFillView.frame = CGRect(x: 0, y: 0, width: min(trackBounds.width, fillW), height: trackBounds.height)
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        applyHoverVisuals()
    }

    func configure(
        rank: Int,
        ship: VoyageShipSnapshot,
        state: AgentSessionState,
        accentColor: NSColor,
        isHovered: Bool
    ) {
        self.accentColor = accentColor
        self.isHovered = isHovered

        if ship.distanceMeters == 0 {
            rankLabel.stringValue = "·"
            rankLabel.textColor = Self.rankColor(99)
        } else {
            rankLabel.stringValue = "#\(rank)"
            rankLabel.textColor = Self.rankColor(rank)
        }

        dotView.layer?.backgroundColor = accentColor.cgColor
        nameLabel.stringValue = ship.displayName
        distanceLabel.stringValue = ship.distanceMeters == 0
            ? "0 m"
            : VoyageDistanceFormatter.format(meters: ship.distanceMeters)

        let badgeStyle = Self.badgeStyle(for: state)
        badgeLabel.stringValue = badgeStyle.title
        badgeLabel.textColor = badgeStyle.fg
        badgeContainer.layer?.backgroundColor = badgeStyle.bg.cgColor

        if ship.distanceMeters == 0 {
            milestoneLabel.stringValue = "地球近地轨道待命 · 等待 Token 燃料"
            progressFraction = 0
        } else {
            if let next = ship.nextMilestone {
                milestoneLabel.stringValue = "\(ship.milestone.chineseTitle) → \(next.chineseTitle)"
            } else {
                milestoneLabel.stringValue = ship.milestone.chineseTitle
            }
            progressFraction = CGFloat(min(1.0, max(0.0, ship.progressToNext)))
        }

        progressFillView.layer?.backgroundColor = accentColor.withAlphaComponent(0.92).cgColor
        needsLayout = true
        applyHoverVisuals()
    }

    private func applyHoverVisuals() {
        if isHovered {
            layer?.backgroundColor = accentColor.withAlphaComponent(0.14).cgColor
            layer?.borderColor = accentColor.withAlphaComponent(0.62).cgColor
            layer?.borderWidth = 1.0
        } else {
            layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.035).cgColor
            layer?.borderColor = NSColor(white: 1.0, alpha: 0.06).cgColor
            layer?.borderWidth = 0.75
        }
    }

    private static func rankColor(_ rank: Int) -> NSColor {
        switch rank {
        case 1:
            return NSColor(srgbRed: 0.961, green: 0.824, blue: 0.478, alpha: 0.98)
        case 2:
            return NSColor(srgbRed: 0.812, green: 0.847, blue: 0.894, alpha: 0.90)
        case 3:
            return NSColor(srgbRed: 0.831, green: 0.608, blue: 0.431, alpha: 0.88)
        default:
            return NSColor(srgbRed: 0.706, green: 0.745, blue: 0.808, alpha: 0.62)
        }
    }

    private static func badgeStyle(for state: AgentSessionState) -> (title: String, fg: NSColor, bg: NSColor) {
        switch state {
        case .working:
            let c = NSColor(srgbRed: 0.431, green: 0.902, blue: 0.722, alpha: 0.96)
            return ("航行中", c, c.withAlphaComponent(0.14))
        case .waiting:
            let c = NSColor(srgbRed: 0.886, green: 0.659, blue: 0.294, alpha: 0.96)
            return ("等待中", c, c.withAlphaComponent(0.15))
        case .error:
            let c = NSColor(srgbRed: 0.902, green: 0.353, blue: 0.353, alpha: 0.96)
            return ("异常", c, c.withAlphaComponent(0.16))
        case .completed:
            let c = NSColor(srgbRed: 0.545, green: 0.722, blue: 1.0, alpha: 0.92)
            return ("已完成", c, c.withAlphaComponent(0.13))
        case .idle:
            let c = NSColor(white: 0.82, alpha: 0.58)
            return ("待命", c, NSColor(white: 1.0, alpha: 0.06))
        }
    }
}
