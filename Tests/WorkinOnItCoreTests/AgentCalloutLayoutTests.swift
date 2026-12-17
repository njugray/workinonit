import Foundation
import XCTest
@testable import WorkinOnItCore

final class AgentCalloutLayoutTests: XCTestCase {
    private func assertNoOverlapsAndInBounds(
        _ layouts: [CalloutResolvedLayout],
        expectedCount: Int,
        viewportWidth: Double,
        viewportHeight: Double,
        safeTopInset: Double,
        safeBottomInset: Double,
        highlightedID: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(layouts.count, expectedCount, file: file, line: line)

        let minSafeY = max(18.0, min(safeBottomInset, viewportHeight - 36.0))
        let maxSafeY = max(minSafeY + 20.0, viewportHeight - safeTopInset)

        for item in layouts {
            XCTAssertGreaterThanOrEqual(item.textOriginX, 0.0, file: file, line: line)
            XCTAssertLessThanOrEqual(item.textOriginX + item.textWidth, viewportWidth, file: file, line: line)
            XCTAssertGreaterThanOrEqual(item.shelfEndY, minSafeY - 0.01, file: file, line: line)
            XCTAssertLessThanOrEqual(item.shelfEndY, maxSafeY + 0.01, file: file, line: line)
            XCTAssertGreaterThanOrEqual(item.textOriginY, 0.0, file: file, line: line)
            XCTAssertLessThanOrEqual(item.textOriginY + item.textHeight, viewportHeight, file: file, line: line)

            // Style A underline sits strictly below the shelf in AppKit bottom-left (+Y up) coordinates
            XCTAssertLessThan(item.underlineY, item.shelfEndY, file: file, line: line)
            XCTAssertEqual(item.shelfEndY - item.underlineY, 8.5, accuracy: 0.01, file: file, line: line)

            let startDist = hypot(item.lineStartX - item.anchorX, item.lineStartY - item.anchorY)
            let expectedGap = (item.id == highlightedID) ? 6.5 : 5.5
            XCTAssertEqual(startDist, expectedGap, accuracy: 0.05, file: file, line: line)
        }

        for i in 0..<layouts.count {
            for j in (i + 1)..<layouts.count {
                let a = layouts[i]
                let b = layouts[j]
                let horizOverlap = a.textOriginX < (b.textOriginX + b.textWidth)
                    && b.textOriginX < (a.textOriginX + a.textWidth)
                let vertOverlap = a.textOriginY < (b.textOriginY + b.textHeight)
                    && b.textOriginY < (a.textOriginY + a.textHeight)
                XCTAssertFalse(
                    horizOverlap && vertOverlap,
                    "Callout labels overlapped: \(a.id) vs \(b.id)",
                    file: file,
                    line: line
                )
            }
        }
    }

    func testDenseSevenAndTenAgentClustersHaveZeroOverlapAndRespectSafeBounds() {
        for clusterCount in [7, 10] {
            var solver = AgentCalloutLayoutSolver()
            let anchors = (0..<clusterCount).map { idx in
                let angle = Double(idx) * (2.0 * Double.pi / Double(clusterCount))
                let radius = 6.0 + Double(idx % 3) * 4.0
                return CalloutAnchorInput(
                    id: "agent-\(idx)",
                    anchorX: 720.0 + cos(angle) * radius,
                    anchorY: 450.0 + sin(angle) * radius,
                    textWidth: idx == 0 ? 110.0 : 58.0,
                    textHeight: 16.0,
                    isHighlighted: idx == 0
                )
            }

            let resolved = solver.solve(
                anchors: anchors,
                sunScreenPoint: (x: 720.0, y: 450.0),
                viewportWidth: 1440.0,
                viewportHeight: 900.0,
                dt: 1.0 / 60.0,
                safeTopInset: 96.0,
                safeBottomInset: 64.0
            )

            assertNoOverlapsAndInBounds(
                resolved,
                expectedCount: clusterCount,
                viewportWidth: 1440.0,
                viewportHeight: 900.0,
                safeTopInset: 96.0,
                safeBottomInset: 64.0,
                highlightedID: "agent-0"
            )
        }
    }

    func testSameWingMonotonicYOrderPreventsLeaderCrossings() {
        var solver = AgentCalloutLayoutSolver()
        // Include 2 left-flank anchors so right-flank rebalancing preserves all 6 right-wing items.
        let rightYs: [Double] = [445.0, 380.0, 510.0, 405.0, 470.0, 420.0]
        var anchors: [CalloutAnchorInput] = [
            CalloutAnchorInput(id: "left-1", anchorX: 180.0, anchorY: 410.0, textWidth: 54.0, textHeight: 16.0),
            CalloutAnchorInput(id: "left-2", anchorX: 200.0, anchorY: 480.0, textWidth: 54.0, textHeight: 16.0),
        ]
        for (idx, y) in rightYs.enumerated() {
            anchors.append(CalloutAnchorInput(
                id: "right-\(idx)",
                anchorX: 760.0 + Double((idx * 11) % 35),
                anchorY: y,
                textWidth: 64.0,
                textHeight: 16.0
            ))
        }

        let resolved = solver.solve(
            anchors: anchors,
            sunScreenPoint: (x: 300.0, y: 450.0),
            viewportWidth: 1440.0,
            viewportHeight: 900.0,
            dt: 1.0 / 60.0,
            safeTopInset: 96.0,
            safeBottomInset: 64.0
        )

        let rightResolved = resolved
            .filter { $0.id.hasPrefix("right-") }
            .sorted { $0.anchorY < $1.anchorY }

        XCTAssertEqual(rightResolved.count, 6)
        for item in rightResolved {
            XCTAssertEqual(item.side, 1)
        }
        for i in 1..<rightResolved.count {
            XCTAssertLessThan(
                rightResolved[i - 1].shelfEndY,
                rightResolved[i].shelfEndY,
                "Monotonic Y order violated between \(rightResolved[i - 1].id) and \(rightResolved[i].id)"
            )
        }
    }

    func testHysteresisDeadZonePreventsSideFlipping() {
        var solver = AgentCalloutLayoutSolver()
        let sunPoint = (x: 720.0, y: 450.0)

        let initial = solver.solve(
            anchors: [CalloutAnchorInput(id: "codex", anchorX: 735.0, anchorY: 450.0, textWidth: 56.0, textHeight: 16.0)],
            sunScreenPoint: sunPoint,
            viewportWidth: 1440.0,
            viewportHeight: 900.0,
            dt: 1.0 / 60.0
        )
        XCTAssertEqual(initial.first?.side, 1)

        // Move across center to x=695 (relX = -25, inside +-48pt dead-zone): wing side must hold.
        for _ in 0..<5 {
            let held = solver.solve(
                anchors: [CalloutAnchorInput(id: "codex", anchorX: 695.0, anchorY: 450.0, textWidth: 56.0, textHeight: 16.0)],
                sunScreenPoint: sunPoint,
                viewportWidth: 1440.0,
                viewportHeight: 900.0,
                dt: 1.0 / 60.0
            )
            XCTAssertEqual(held.first?.side, 1)
        }

        // Cross beyond -48pt dead-zone to x=650 (relX = -70): must cleanly flip to left wing (-1).
        let flipped = solver.solve(
            anchors: [CalloutAnchorInput(id: "codex", anchorX: 650.0, anchorY: 450.0, textWidth: 56.0, textHeight: 16.0)],
            sunScreenPoint: sunPoint,
            viewportWidth: 1440.0,
            viewportHeight: 900.0,
            dt: 1.0 / 60.0
        )
        XCTAssertEqual(flipped.first?.side, -1)
    }
}
