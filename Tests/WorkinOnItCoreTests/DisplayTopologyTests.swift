import XCTest
@testable import WorkinOnItCore

final class DisplayTopologyTests: XCTestCase {
    func testEmptyFramesReturnsEmptyTopology() {
        let topology = DisplayTopology.fromAppKitFrames([])
        XCTAssertEqual(topology, .empty)
    }

    func testThreeDisplayAppKitToWebNormalization() {
        // AppKit coordinates (bottom-left origin, +Y up):
        // - Primary MacBook (index 0): origin (0, 0), 1440x900 @2x
        // - Left external monitor (index 1): origin (-2560, -180), 2560x1440 @2x
        // - Right portrait monitor (index 2): origin (1440, -180), 1080x1920 @1x
        let raw: [RawDisplayFrame] = [
            RawDisplayFrame(id: "display-1", x: 0, y: 0, width: 1440, height: 900, scale: 2),
            RawDisplayFrame(id: "display-2", x: -2560, y: -180, width: 2560, height: 1440, scale: 2),
            RawDisplayFrame(id: "display-3", x: 1440, y: -180, width: 1080, height: 1920, scale: 1),
        ]

        let topology = DisplayTopology.fromAppKitFrames(raw)
        XCTAssertEqual(topology.count, 3)
        XCTAssertEqual(topology.primaryIndex, 0)
        // minX = -2560, maxX = 2520 => width = 5080
        // minY = -180, maxY = 1740 => height = 1920
        XCTAssertEqual(topology.bounds.width, 5080, accuracy: 0.001)
        XCTAssertEqual(topology.bounds.height, 1920, accuracy: 0.001)

        // Display 0 (Primary): webX = 0 - (-2560) = 2560, webY = 1740 - (0 + 900) = 840
        let primary = topology.items[0]
        XCTAssertTrue(primary.isPrimary)
        XCTAssertEqual(primary.x, 2560, accuracy: 0.001)
        XCTAssertEqual(primary.y, 840, accuracy: 0.001)
        XCTAssertEqual(primary.pixelWidth, 2880)
        XCTAssertEqual(primary.pixelHeight, 1800)
        XCTAssertEqual(primary.orientation, .landscape)

        // Display 1 (Left): webX = 0, webY = 1740 - (-180 + 1440) = 480
        let left = topology.items[1]
        XCTAssertFalse(left.isPrimary)
        XCTAssertEqual(left.x, 0, accuracy: 0.001)
        XCTAssertEqual(left.y, 480, accuracy: 0.001)
        XCTAssertEqual(left.normalizedBounds.x, 0, accuracy: 0.0001)
        XCTAssertEqual(left.orientation, .landscape)

        // Display 2 (Right portrait): webX = 1440 - (-2560) = 4000, webY = 1740 - (-180 + 1920) = 0
        let right = topology.items[2]
        XCTAssertFalse(right.isPrimary)
        XCTAssertEqual(right.x, 4000, accuracy: 0.001)
        XCTAssertEqual(right.y, 0, accuracy: 0.001)
        XCTAssertEqual(right.orientation, .portrait)
        XCTAssertEqual(right.normalizedBounds.y, 0, accuracy: 0.0001)
        XCTAssertEqual(right.normalizedBounds.height, 1.0, accuracy: 0.0001)
    }
}
