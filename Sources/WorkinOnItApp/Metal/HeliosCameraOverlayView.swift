import AppKit
import Foundation
import WorkinOnItCore

/// Hero-display-only AppKit HUD overlay containing:
/// 1) Floating edge-aware single-word Agent vessel labels
/// 2) Bottom-right collapsible frosted-glass camera panel (collapsed by default to `视角` pill)
@MainActor
final class HeliosCameraOverlayView: NSView {
    private let onUpdateCamera: (((inout HeliosCameraState) -> Void), Bool) -> Void
    private let onResetCamera: () -> Void
    private let currentEffectiveCamera: () -> (zoom: Float, yawDeg: Float, pitchDeg: Float, autoRotate: Bool)

    // Floating Agent labels layer (bottom-left AppKit coordinates)
    private let labelsHostLayer = CALayer()
    private var labelSlots: [(container: CALayer, dot: CALayer, text: CATextLayer)] = []

    // Collapsible frosted-glass camera control
    private let pillEffectView = NSVisualEffectView()
    private let panelEffectView = NSVisualEffectView()
    private let zoomSlider = NSSlider(value: 1.0, minValue: HeliosCameraState.minZoom, maxValue: HeliosCameraState.maxZoom, target: nil, action: nil)
    private let yawSlider = NSSlider(value: 0.0, minValue: -180.0, maxValue: 180.0, target: nil, action: nil)
    private let pitchSlider = NSSlider(value: 32.0, minValue: HeliosCameraState.minPitchDeg, maxValue: HeliosCameraState.maxPitchDeg, target: nil, action: nil)
    private let zoomReadout = NSTextField(labelWithString: "1.00×")
    private let yawReadout = NSTextField(labelWithString: "0°")
    private let pitchReadout = NSTextField(labelWithString: "32°")
    private let autoRotateSwitch = NSSwitch()

    private var isExpanded = false
    private var lastAutoSyncTime: TimeInterval = 0

    init(
        frame: NSRect,
        preferences: ThemePreferences,
        onUpdateCamera: @escaping (((inout HeliosCameraState) -> Void), Bool) -> Void,
        onResetCamera: @escaping () -> Void,
        currentEffectiveCamera: @escaping () -> (zoom: Float, yawDeg: Float, pitchDeg: Float, autoRotate: Bool)
    ) {
        self.onUpdateCamera = onUpdateCamera
        self.onResetCamera = onResetCamera
        self.currentEffectiveCamera = currentEffectiveCamera
        _ = preferences
        super.init(frame: frame)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        setupLabelsLayer()
        setupCameraPillAndPanel()
        syncFromCamera(force: true)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localSelf = superview.map { convert(point, from: $0) } ?? point
        if !pillEffectView.isHidden, let hit = pillEffectView.hitTest(localSelf) {
            return hit
        }
        if !panelEffectView.isHidden, let hit = panelEffectView.hitTest(localSelf) {
            return hit
        }
        // Let canvas drag-orbit & scroll-zoom pass directly through to HeliosMetalView
        return nil
    }

    func updatePreferences(_ preferences: ThemePreferences) {
        _ = preferences
    }

    func updateScale(_ scale: CGFloat) {
        let clamped = max(1.0, scale)
        labelsHostLayer.contentsScale = clamped
        for slot in labelSlots {
            slot.container.contentsScale = clamped
            slot.dot.contentsScale = clamped
            slot.text.contentsScale = clamped
        }
    }

    func syncFromCamera(force: Bool = false) {
        guard isExpanded || force else { return }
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

    func updateAgentLabels(_ labels: [HeroAgentLabel]) {
        let viewW = bounds.width
        let viewH = bounds.height

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for (index, slot) in labelSlots.enumerated() {
            guard index < labels.count else {
                slot.container.isHidden = true
                continue
            }
            let item = labels[index]
            let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            let textSize = (item.label as NSString).size(withAttributes: [.font: font])
            let textW = ceil(textSize.width) + 6
            let textH: CGFloat = 16

            let flipLeft = item.point.x > viewW - (textW + 24)
            let labelX = flipLeft
                ? max(12, item.point.x - 10 - textW)
                : min(viewW - textW - 12, item.point.x + 10)
            let clampedY = max(18, min(viewH - 18, item.point.y))

            slot.container.isHidden = false
            slot.container.frame = CGRect(x: labelX, y: clampedY - textH * 0.5, width: textW, height: textH)

            let dotX: CGFloat = flipLeft ? textW - 4 : -4
            slot.dot.frame = CGRect(x: dotX, y: (textH - 4) * 0.5, width: 4, height: 4)
            slot.dot.backgroundColor = item.srgbColor.withAlphaComponent(item.state == .completed ? 0.55 : 0.85).cgColor

            slot.text.string = item.label
            slot.text.frame = CGRect(x: flipLeft ? -6 : 4, y: -1, width: textW, height: textH)
            slot.text.alignmentMode = flipLeft ? .right : .left
            let alpha: CGFloat = (item.state == .waiting || item.state == .error) ? 0.82 : 0.72
            slot.text.foregroundColor = NSColor(white: 0.94, alpha: alpha).cgColor
        }

        CATransaction.commit()

        if isExpanded {
            let cam = currentEffectiveCamera()
            if cam.autoRotate {
                syncFromCamera(force: false)
            }
        }
    }

    override func layout() {
        super.layout()
        labelsHostLayer.frame = bounds
    }

    // MARK: - Private Setup

    private func setupLabelsLayer() {
        labelsHostLayer.frame = bounds
        layer?.addSublayer(labelsHostLayer)

        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        for _ in 0..<AgentVesselSlot.slots.count {
            let container = CALayer()
            container.isHidden = true
            container.contentsScale = scale

            let dot = CALayer()
            dot.cornerRadius = 2
            dot.contentsScale = scale

            let text = CATextLayer()
            text.font = font
            text.fontSize = 11.5
            text.contentsScale = scale
            text.shadowColor = NSColor.black.cgColor
            text.shadowOpacity = 0.75
            text.shadowRadius = 3
            text.shadowOffset = CGSize(width: 0, height: -1)

            container.addSublayer(dot)
            container.addSublayer(text)
            labelsHostLayer.addSublayer(container)
            labelSlots.append((container, dot, text))
        }
    }

    private func configureGlass(_ view: NSVisualEffectView, radius: CGFloat) {
        view.material = .hudWindow
        view.blendingMode = .withinWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 1.0
        view.layer?.borderColor = NSColor(white: 1.0, alpha: 0.14).cgColor
        view.translatesAutoresizingMaskIntoConstraints = false
    }

    private func setupCameraPillAndPanel() {
        configureGlass(pillEffectView, radius: 15)
        pillEffectView.alphaValue = 0.80

        let pillBtn = NSButton(title: "视角", target: self, action: #selector(expandPanel))
        pillBtn.isBordered = false
        pillBtn.alignment = .center
        pillBtn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        pillBtn.contentTintColor = NSColor(white: 0.94, alpha: 0.86)
        pillBtn.translatesAutoresizingMaskIntoConstraints = false
        pillEffectView.addSubview(pillBtn)

        configureGlass(panelEffectView, radius: 14)
        panelEffectView.isHidden = true
        panelEffectView.alphaValue = 0.94

        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: "视角控制")
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = NSColor(white: 0.95, alpha: 0.88)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let collapseBtn = NSButton(title: "收起", target: self, action: #selector(collapsePanel))
        collapseBtn.isBordered = false
        collapseBtn.alignment = .center
        collapseBtn.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        collapseBtn.contentTintColor = NSColor(white: 0.90, alpha: 0.86)
        collapseBtn.wantsLayer = true
        collapseBtn.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        collapseBtn.layer?.cornerRadius = 6
        collapseBtn.translatesAutoresizingMaskIntoConstraints = false

        headerView.addSubview(titleLabel)
        headerView.addSubview(collapseBtn)

        func makeSliderRow(label: String, slider: NSSlider, readout: NSTextField, action: Selector) -> NSStackView {
            let nameLabel = NSTextField(labelWithString: label)
            nameLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
            nameLabel.textColor = NSColor(white: 0.88, alpha: 0.76)
            nameLabel.widthAnchor.constraint(equalToConstant: 32).isActive = true

            slider.target = self
            slider.action = action
            slider.controlSize = .small
            slider.isContinuous = true
            slider.widthAnchor.constraint(equalToConstant: 138).isActive = true

            readout.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            readout.textColor = NSColor(white: 0.92, alpha: 0.82)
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
        autoLabel.textColor = NSColor(white: 0.88, alpha: 0.76)
        autoLabel.translatesAutoresizingMaskIntoConstraints = false

        autoRotateSwitch.target = self
        autoRotateSwitch.action = #selector(autoRotateToggled)
        autoRotateSwitch.controlSize = .small
        autoRotateSwitch.translatesAutoresizingMaskIntoConstraints = false

        let resetBtn = NSButton(title: "重置", target: self, action: #selector(resetPressed))
        resetBtn.isBordered = false
        resetBtn.alignment = .center
        resetBtn.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        resetBtn.contentTintColor = NSColor(calibratedRed: 0.56, green: 0.78, blue: 1.0, alpha: 0.92)
        resetBtn.wantsLayer = true
        resetBtn.layer?.backgroundColor = NSColor(calibratedRed: 0.56, green: 0.78, blue: 1.0, alpha: 0.14).cgColor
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
        panelEffectView.addSubview(stack)

        addSubview(pillEffectView)
        addSubview(panelEffectView)

        NSLayoutConstraint.activate([
            pillBtn.topAnchor.constraint(equalTo: pillEffectView.topAnchor),
            pillBtn.bottomAnchor.constraint(equalTo: pillEffectView.bottomAnchor),
            pillBtn.leadingAnchor.constraint(equalTo: pillEffectView.leadingAnchor),
            pillBtn.trailingAnchor.constraint(equalTo: pillEffectView.trailingAnchor),
            pillBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 58),
            pillBtn.heightAnchor.constraint(equalToConstant: 30),

            pillEffectView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            pillEffectView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),

            panelEffectView.widthAnchor.constraint(equalToConstant: 268),
            panelEffectView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            panelEffectView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),

            stack.topAnchor.constraint(equalTo: panelEffectView.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: panelEffectView.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: panelEffectView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: panelEffectView.trailingAnchor, constant: -14),

            headerView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 26),
            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            collapseBtn.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            collapseBtn.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            collapseBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 50),
            collapseBtn.heightAnchor.constraint(equalToConstant: 24),

            footerView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerView.heightAnchor.constraint(equalToConstant: 26),
            autoLabel.leadingAnchor.constraint(equalTo: footerView.leadingAnchor),
            autoLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            autoRotateSwitch.leadingAnchor.constraint(equalTo: autoLabel.trailingAnchor, constant: 8),
            autoRotateSwitch.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            resetBtn.trailingAnchor.constraint(equalTo: footerView.trailingAnchor),
            resetBtn.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            resetBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 46),
            resetBtn.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    // MARK: - Actions

    @objc private func expandPanel() {
        isExpanded = true
        pillEffectView.isHidden = true
        panelEffectView.isHidden = false
        syncFromCamera(force: true)
    }

    @objc private func collapsePanel() {
        isExpanded = false
        panelEffectView.isHidden = true
        pillEffectView.isHidden = false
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
