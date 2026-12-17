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
        XCTAssertEqual(topology.heroIndex, 0)
        XCTAssertTrue(primary.isHeroDisplay)
        XCTAssertFalse(left.isHeroDisplay)
        XCTAssertFalse(right.isHeroDisplay)
    }

    func testPreferredHeroDisplaySelectionAndFallback() {
        let raw: [RawDisplayFrame] = [
            RawDisplayFrame(id: "display-1", x: 0, y: 0, width: 1440, height: 900, scale: 2),
            RawDisplayFrame(id: "display-2", x: 1440, y: 0, width: 2560, height: 1440, scale: 2),
        ]

        let customHero = DisplayTopology.fromAppKitFrames(raw, preferredHeroDisplayID: "display-2")
        XCTAssertEqual(customHero.primaryIndex, 0)
        XCTAssertEqual(customHero.heroIndex, 1)
        XCTAssertTrue(customHero.items[0].isPrimary)
        XCTAssertFalse(customHero.items[0].isHeroDisplay)
        XCTAssertFalse(customHero.items[1].isPrimary)
        XCTAssertTrue(customHero.items[1].isHeroDisplay)

        // When preferred hero display is disconnected, fall back cleanly to macOS primary (index 0)
        let fallback = DisplayTopology.fromAppKitFrames(raw, preferredHeroDisplayID: "display-disconnected")
        XCTAssertEqual(fallback.heroIndex, 0)
        XCTAssertTrue(fallback.items[0].isHeroDisplay)
        XCTAssertFalse(fallback.items[1].isHeroDisplay)
    }

    func testThemePreferencesDefaultAndCustomHeadline() throws {
        XCTAssertEqual(ThemePreferences.default.headlineText, ThemePreferences.defaultHeadline)
        XCTAssertFalse(ThemePreferences.default.isCustomHeadline)
        XCTAssertTrue(ThemePreferences.default.showHeadline)

        let whitespace = ThemePreferences(customHeadline: "   \n  ")
        XCTAssertEqual(whitespace.headlineText, ThemePreferences.defaultHeadline)
        XCTAssertFalse(whitespace.isCustomHeadline)
        XCTAssertTrue(whitespace.showHeadline)

        let custom = ThemePreferences(customHeadline: "  AI 正在跑代码  ")
        XCTAssertEqual(custom.headlineText, "AI 正在跑代码")
        XCTAssertTrue(custom.isCustomHeadline)
        XCTAssertTrue(custom.showHeadline)

        let hidden = ThemePreferences(customHeadline: "Hidden", showHeadline: false)
        XCTAssertEqual(hidden.headlineText, "Hidden")
        XCTAssertFalse(hidden.showHeadline)

        let legacyJSON = """
        {
          "headlineText": "Custom Legacy Copy",
          "defaultHeadline": "My agents are still workin’ on it.",
          "isCustomHeadline": true
        }
        """
        let decodedLegacy = try JSONDecoder().decode(ThemePreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.headlineText, "Custom Legacy Copy")
        XCTAssertTrue(decodedLegacy.isCustomHeadline)
        XCTAssertTrue(decodedLegacy.showHeadline)
    }
}
