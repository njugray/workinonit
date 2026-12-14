import Foundation

/// Input anchor projected onto the Hero display in AppKit bottom-left (`+Y` upward) point coordinates.
public struct CalloutAnchorInput: Sendable, Equatable {
    public let id: String
    public let anchorX: Double
    public let anchorY: Double
    public let textWidth: Double
    public let textHeight: Double
    public let isHighlighted: Bool

    public init(
        id: String,
        anchorX: Double,
        anchorY: Double,
        textWidth: Double,
        textHeight: Double,
        isHighlighted: Bool = false
    ) {
        self.id = id
        self.anchorX = anchorX
        self.anchorY = anchorY
        self.textWidth = textWidth
        self.textHeight = textHeight
        self.isHighlighted = isHighlighted
    }
}

/// Resolved Style A astronomical chart callout geometry (45° leader line + fine underline shelf)
/// in AppKit bottom-left (`+Y` upward) point coordinates.
public struct CalloutResolvedLayout: Sendable, Equatable {
    public let id: String
    /// `+1` for right flank (text left-aligned), `-1` for left flank (text right-aligned).
    public let side: Int
    public let anchorX: Double
    public let anchorY: Double
    public let lineStartX: Double
    public let lineStartY: Double
    public let kneeX: Double
    public let kneeY: Double
    public let shelfEndX: Double
    public let shelfEndY: Double
    public let underlineKneeX: Double
    public let underlineY: Double
    public let underlineEndX: Double
    public let textOriginX: Double
    public let textOriginY: Double
    public let textWidth: Double
    public let textHeight: Double

    public init(
        id: String,
        side: Int,
        anchorX: Double,
        anchorY: Double,
        lineStartX: Double,
        lineStartY: Double,
        kneeX: Double,
        kneeY: Double,
        shelfEndX: Double,
        shelfEndY: Double,
        underlineKneeX: Double,
        underlineY: Double,
        underlineEndX: Double,
        textOriginX: Double,
        textOriginY: Double,
        textWidth: Double,
        textHeight: Double
    ) {
        self.id = id
        self.side = side
        self.anchorX = anchorX
        self.anchorY = anchorY
        self.lineStartX = lineStartX
        self.lineStartY = lineStartY
        self.kneeX = kneeX
        self.kneeY = kneeY
        self.shelfEndX = shelfEndX
        self.shelfEndY = shelfEndY
        self.underlineKneeX = underlineKneeX
        self.underlineY = underlineY
        self.underlineEndX = underlineEndX
        self.textOriginX = textOriginX
        self.textOriginY = textOriginY
        self.textWidth = textWidth
        self.textHeight = textHeight
    }
}

/// Temporally stabilized dual-flank leader-line callout solver with hysteresis and
/// relative-offset exponential smoothing (AppKit bottom-left `+Y` upward coordinates).
public struct AgentCalloutLayoutSolver: Sendable {
    private struct Memory: Sendable {
        var side: Int
        var dx: Double
        var dy: Double
    }

    private var memory: [String: Memory] = [:]

    public init() {}

    public mutating func reset() {
        memory.removeAll()
    }

    public mutating func solve(
        anchors: [CalloutAnchorInput],
        sunScreenPoint: (x: Double, y: Double)?,
        viewportWidth: Double,
        viewportHeight: Double,
        dt: Double,
        safeTopInset: Double = 96.0,
        safeBottomInset: Double = 64.0
    ) -> [CalloutResolvedLayout] {
        guard !anchors.isEmpty, viewportWidth > 32, viewportHeight > 32 else {
            memory.removeAll()
            return []
        }

        // 1. Prune disappeared anchors so departed labels don't leave stale state.
        let activeIDs = Set(anchors.map(\.id))
        memory = memory.filter { activeIDs.contains($0.key) }

        let marginX = 16.0
        let minRowPitch = 24.0
        let minSafeY = max(18.0, min(safeBottomInset, viewportHeight - 36.0))
        let maxSafeY = max(minSafeY + 20.0, viewportHeight - safeTopInset)
        let hysteresis = 48.0
        let clampedDt = Self.clamp(dt, 0.001, 0.05)

        // 2. Bilateral split center (blend 65% local cluster centroid + 35% Sun center).
        var cx = sunScreenPoint?.x ?? (viewportWidth * 0.5)
        if anchors.count >= 2 {
            let meanX = anchors.reduce(0.0) { $0 + $1.anchorX } / Double(anchors.count)
            cx = meanX * 0.65 + cx * 0.35
        }

        // 3. Assign left (-1) vs right (+1) flank with +-48pt hysteresis dead-zone.
        var leftGroup: [CalloutAnchorInput] = []
        var rightGroup: [CalloutAnchorInput] = []
        var assignedSide: [String: Int] = [:]
        assignedSide.reserveCapacity(anchors.count)

        for item in anchors {
            let nearRightEdge = item.anchorX > viewportWidth - item.textWidth - 62.0
            let nearLeftEdge = item.anchorX < item.textWidth + 62.0
            let relX = item.anchorX - cx

            let side: Int
            if nearRightEdge && !nearLeftEdge {
                side = -1
            } else if nearLeftEdge && !nearRightEdge {
                side = 1
            } else if let mem = memory[item.id] {
                if mem.side == 1 && relX < -hysteresis {
                    side = -1
                } else if mem.side == -1 && relX > hysteresis {
                    side = 1
                } else {
                    side = mem.side
                }
            } else {
                side = relX >= 0 ? 1 : -1
            }

            assignedSide[item.id] = side
            if side < 0 {
                leftGroup.append(item)
            } else {
                rightGroup.append(item)
            }
        }

        // Rebalance extreme one-sided crowds while respecting edge clearances.
        func rebalance(heavy: inout [CalloutAnchorInput], light: inout [CalloutAnchorInput], newSide: Int) {
            guard heavy.count >= 6, light.count <= 1 else { return }
            heavy.sort { a, b in
                if newSide < 0 {
                    if abs(a.anchorX - b.anchorX) > 0.5 { return a.anchorX < b.anchorX }
                } else {
                    if abs(a.anchorX - b.anchorX) > 0.5 { return a.anchorX > b.anchorX }
                }
                return a.id < b.id
            }
            let moveCount = max(0, (heavy.count / 2) - light.count)
            var kept: [CalloutAnchorInput] = []
            var movedCount = 0
            for candidate in heavy {
                let edgeOK = (newSide < 0 && candidate.anchorX > candidate.textWidth + 46.0)
                    || (newSide > 0 && candidate.anchorX < viewportWidth - candidate.textWidth - 46.0)
                if movedCount < moveCount && edgeOK {
                    assignedSide[candidate.id] = newSide
                    light.append(candidate)
                    movedCount += 1
                } else {
                    kept.append(candidate)
                }
            }
            heavy = kept
        }

        if rightGroup.count >= 6 && leftGroup.count <= 1 {
            rebalance(heavy: &rightGroup, light: &leftGroup, newSide: -1)
        } else if leftGroup.count >= 6 && rightGroup.count <= 1 {
            rebalance(heavy: &leftGroup, light: &rightGroup, newSide: 1)
        }

        // 4. Solve each wing independently; sort bottom-to-top by anchorY so leader lines NEVER cross.
        var resolvedByID: [String: CalloutResolvedLayout] = [:]
        resolvedByID.reserveCapacity(anchors.count)

        func solveWing(_ rawGroup: [CalloutAnchorInput], side: Int) {
            guard !rawGroup.isEmpty else { return }
            let group = rawGroup.sorted { a, b in
                if abs(a.anchorY - b.anchorY) > 0.5 { return a.anchorY < b.anchorY }
                return a.id < b.id
            }

            let count = group.count
            let midIdx = Double(count - 1) * 0.5
            let effectivePitch = min(minRowPitch, max(12.0, (maxSafeY - minSafeY) / Double(max(1, count))))

            var ys = (0..<count).map { i -> Double in
                let spreadBias = (Double(i) - midIdx) * 3.0
                return Self.clamp(group[i].anchorY + spreadBias, minSafeY, maxSafeY)
            }

            // Bidirectional 1D interval relaxation (bottom-up + top-down clamping).
            for _ in 0..<4 {
                if count >= 2 {
                    for i in 1..<count {
                        if ys[i] < ys[i - 1] + effectivePitch {
                            let overlap = (ys[i - 1] + effectivePitch) - ys[i]
                            ys[i - 1] -= overlap * 0.5
                            ys[i] += overlap * 0.5
                        }
                    }
                }
                if ys[0] < minSafeY {
                    let shift = minSafeY - ys[0]
                    for i in 0..<count { ys[i] += shift }
                }
                if ys[count - 1] > maxSafeY {
                    let shift = ys[count - 1] - maxSafeY
                    for i in 0..<count { ys[i] -= shift }
                }
                for i in 0..<count {
                    let minAllowed = (i == 0) ? minSafeY : (ys[i - 1] + effectivePitch)
                    if ys[i] < minAllowed {
                        ys[i] = minAllowed
                    }
                }
                if ys[count - 1] > maxSafeY {
                    ys[count - 1] = maxSafeY
                    for i in stride(from: count - 2, through: 0, by: -1) {
                        let maxAllowed = ys[i + 1] - effectivePitch
                        if ys[i] > maxAllowed {
                            ys[i] = maxAllowed
                        }
                    }
                }
            }

            for i in 0..<count {
                let item = group[i]
                let targetY = Self.clamp(ys[i], minSafeY, maxSafeY)
                let dy = targetY - item.anchorY

                let diagRunX = Self.clamp(abs(dy) * 0.85, 16.0, 46.0)
                let shelfLen = 14.0

                var localOuter = item.anchorX
                for other in group {
                    if abs(other.anchorY - item.anchorY) < 56.0 && abs(other.anchorX - item.anchorX) < 95.0 {
                        localOuter = side > 0
                            ? max(localOuter, other.anchorX)
                            : min(localOuter, other.anchorX)
                    }
                }

                var targetElbowX = item.anchorX + Double(side) * diagRunX
                let minClearX = localOuter + Double(side) * 22.0
                if side > 0 {
                    targetElbowX = max(targetElbowX, minClearX)
                    let maxLabelStart = viewportWidth - marginX - item.textWidth - 5.0
                    targetElbowX = min(targetElbowX, maxLabelStart - shelfLen)
                } else {
                    targetElbowX = min(targetElbowX, minClearX)
                    let minLabelEnd = marginX + item.textWidth + 5.0
                    targetElbowX = max(targetElbowX, minLabelEnd + shelfLen)
                }

                let targetShelfEndX = targetElbowX + Double(side) * shelfLen
                let desiredDx = targetShelfEndX - item.anchorX
                let desiredDy = targetY - item.anchorY

                // Critically damped smoothing strictly on RELATIVE OFFSET (dx, dy) -> zero lag on camera orbit.
                var mem: Memory
                if let existing = memory[item.id] {
                    mem = existing
                    let alpha = 1.0 - exp(-11.5 * clampedDt)
                    mem.side = side
                    mem.dx += (desiredDx - mem.dx) * alpha
                    mem.dy += (desiredDy - mem.dy) * alpha
                } else {
                    mem = Memory(side: side, dx: desiredDx, dy: desiredDy)
                }
                memory[item.id] = mem

                var shelfEndX = item.anchorX + mem.dx
                let shelfEndY = Self.clamp(item.anchorY + mem.dy, minSafeY, maxSafeY)

                if side > 0 {
                    let maxShelf = viewportWidth - marginX - item.textWidth - 5.0
                    shelfEndX = min(shelfEndX, max(marginX + 12.0, maxShelf))
                } else {
                    let minShelf = marginX + item.textWidth + 5.0
                    shelfEndX = max(shelfEndX, min(viewportWidth - marginX - 12.0, minShelf))
                }

                let smoothDy = shelfEndY - item.anchorY
                let maxKneeSpan = max(8.0, abs(shelfEndX - item.anchorX) - 10.0)
                let kneeSpan = Self.clamp(abs(smoothDy) * 0.85, min(10.0, maxKneeSpan), maxKneeSpan)
                let kneeX = item.anchorX + Double(side) * kneeSpan
                let kneeY = shelfEndY

                let vx = kneeX - item.anchorX
                let vy = kneeY - item.anchorY
                let vLen = hypot(vx, vy)
                let gap = item.isHighlighted ? 6.5 : 5.5
                let lineStartX: Double
                let lineStartY: Double
                if vLen > 1e-4 {
                    lineStartX = item.anchorX + (vx / vLen) * gap
                    lineStartY = item.anchorY + (vy / vLen) * gap
                } else {
                    lineStartX = item.anchorX + Double(side) * gap
                    lineStartY = item.anchorY
                }

                // Style A: 45° elbow + horizontal shelf + fine underline shelf strictly BELOW text in AppKit (+Y up)
                let textOriginX = side > 0 ? (shelfEndX + 5.0) : (shelfEndX - 5.0 - item.textWidth)
                let textOriginY = shelfEndY - item.textHeight * 0.5 + 1.0
                let underlineKneeX = shelfEndX + Double(side) * 4.0
                let underlineY = shelfEndY - 8.5
                let underlineEndX = side > 0 ? (textOriginX + item.textWidth - 2.0) : (textOriginX + 2.0)

                resolvedByID[item.id] = CalloutResolvedLayout(
                    id: item.id,
                    side: side,
                    anchorX: item.anchorX,
                    anchorY: item.anchorY,
                    lineStartX: lineStartX,
                    lineStartY: lineStartY,
                    kneeX: kneeX,
                    kneeY: kneeY,
                    shelfEndX: shelfEndX,
                    shelfEndY: shelfEndY,
                    underlineKneeX: underlineKneeX,
                    underlineY: underlineY,
                    underlineEndX: underlineEndX,
                    textOriginX: textOriginX,
                    textOriginY: textOriginY,
                    textWidth: item.textWidth,
                    textHeight: item.textHeight
                )
            }
        }

        solveWing(leftGroup, side: -1)
        solveWing(rightGroup, side: 1)

        return anchors.compactMap { resolvedByID[$0.id] }
    }

    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        max(lo, min(hi, value))
    }
}
