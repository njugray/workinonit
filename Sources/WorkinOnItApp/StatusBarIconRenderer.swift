import AppKit
import WorkinOnItCore

/// Visual states for the monochrome macOS menu bar template icon (Scheme B: Voyage Launch).
enum StatusBarIconState: Hashable {
    case idle
    case working
    case attention

    init(overallState: OverallStatus) {
        switch overallState {
        case .working:
            self = .working
        case .waiting, .error:
            self = .attention
        case .noSource, .idle, .completed:
            self = .idle
        }
    }
}

/// Renders crisp 18×18pt vector template images for the macOS menu bar (Earth horizon + dual voyage trajectories + 4-point star ship).
@MainActor
enum StatusBarIconRenderer {
    private static var cache: [StatusBarIconState: NSImage] = [:]

    static func image(for state: StatusBarIconState) -> NSImage {
        if let cached = cache[state] {
            return cached
        }
        let rendered = renderTemplateImage(for: state)
        cache[state] = rendered
        return rendered
    }

    private static func renderTemplateImage(for state: StatusBarIconState) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            let isWorking = (state == .working)
            let isAttention = (state == .attention)

            // 1. Earth horizon arc in lower-left
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(1.55)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 2.3, y: 14.8))
            ctx.addQuadCurve(to: CGPoint(x: 11.8, y: 15.6), control: CGPoint(x: 6.9, y: 11.8))
            ctx.strokePath()
            ctx.restoreGState()

            // 2. Primary soaring voyage trajectory from Earth toward upper-right
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(1.0).cgColor)
            ctx.setLineWidth(1.45)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 5.4, y: 12.8))
            ctx.addQuadCurve(to: CGPoint(x: 13.7, y: 4.2), control: CGPoint(x: 7.4, y: 6.6))
            ctx.strokePath()
            ctx.restoreGState()

            // 3. Companion multi-agent trajectory (brightens when agents are actively working)
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(isWorking ? 0.82 : 0.34).cgColor)
            ctx.setLineWidth(1.2)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 7.8, y: 13.5))
            ctx.addQuadCurve(to: CGPoint(x: 14.6, y: 7.5), control: CGPoint(x: 9.8, y: 9.2))
            ctx.strokePath()
            ctx.restoreGState()

            // 4. Crisp 4-point spacecraft star beacon at the leading tip
            ctx.saveGState()
            ctx.setFillColor(NSColor.black.cgColor)
            let cx: CGFloat = 14.4
            let cy: CGFloat = 4.1
            let outer: CGFloat = isWorking ? 2.45 : 2.15
            let inner: CGFloat = outer * 0.28
            ctx.beginPath()
            ctx.move(to: CGPoint(x: cx, y: cy - outer))
            ctx.addLine(to: CGPoint(x: cx + inner, y: cy - inner))
            ctx.addLine(to: CGPoint(x: cx + outer, y: cy))
            ctx.addLine(to: CGPoint(x: cx + inner, y: cy + inner))
            ctx.addLine(to: CGPoint(x: cx, y: cy + outer))
            ctx.addLine(to: CGPoint(x: cx - inner, y: cy + inner))
            ctx.addLine(to: CGPoint(x: cx - outer, y: cy))
            ctx.addLine(to: CGPoint(x: cx - inner, y: cy - inner))
            ctx.closePath()
            ctx.fillPath()
            ctx.restoreGState()

            // 5. Lower-right status dot when an agent is waiting for input/approval or errored
            if isAttention {
                ctx.saveGState()
                ctx.setFillColor(NSColor.black.cgColor)
                ctx.fillEllipse(in: CGRect(x: 13.25, y: 12.25, width: 3.3, height: 3.3))
                ctx.restoreGState()
            }

            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "workin’ on it"
        return image
    }
}
