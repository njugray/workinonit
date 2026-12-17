import Foundation

/// Input display frame in macOS AppKit coordinates (bottom-left origin, +Y upward).
public struct RawDisplayFrame: Sendable, Equatable {
    public let id: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let scale: Double

    public init(id: String, x: Double, y: Double, width: Double, height: Double, scale: Double) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.scale = scale
    }
}

public struct DisplaySize: Codable, Sendable, Equatable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public struct NormalizedRect: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public enum DisplayOrientation: String, Codable, Sendable, Equatable {
    case landscape
    case portrait
}

/// Single display geometry normalized into unified Web virtual-desktop coordinates (top-left origin, +Y downward).
public struct DisplayGeometry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let index: Int
    public let isPrimary: Bool
    public let isHeroDisplay: Bool
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let scale: Double
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let aspectRatio: Double
    public let orientation: DisplayOrientation
    public let normalizedBounds: NormalizedRect

    public init(
        id: String,
        index: Int,
        isPrimary: Bool,
        isHeroDisplay: Bool? = nil,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        scale: Double,
        pixelWidth: Int,
        pixelHeight: Int,
        aspectRatio: Double,
        orientation: DisplayOrientation,
        normalizedBounds: NormalizedRect
    ) {
        self.id = id
        self.index = index
        self.isPrimary = isPrimary
        self.isHeroDisplay = isHeroDisplay ?? isPrimary
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.scale = scale
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.aspectRatio = aspectRatio
        self.orientation = orientation
        self.normalizedBounds = normalizedBounds
    }
}

/// Complete spatial layout of all connected displays in unified Web top-left coordinates.
public struct DisplayTopology: Codable, Sendable, Equatable {
    public let count: Int
    public let primaryIndex: Int
    public let heroIndex: Int
    public let bounds: DisplaySize
    public let items: [DisplayGeometry]

    public init(
        count: Int,
        primaryIndex: Int,
        heroIndex: Int? = nil,
        bounds: DisplaySize,
        items: [DisplayGeometry]
    ) {
        self.count = count
        self.primaryIndex = primaryIndex
        self.heroIndex = heroIndex ?? primaryIndex
        self.bounds = bounds
        self.items = items
    }

    public static let empty = DisplayTopology(
        count: 0,
        primaryIndex: 0,
        heroIndex: 0,
        bounds: DisplaySize(width: 0, height: 0),
        items: []
    )

    /// Converts AppKit NSScreen frames (bottom-left origin, +Y up) into normalized Web coordinates
    /// (top-left origin at (0, 0), +Y down). Index 0 is treated as the macOS primary display (`NSScreen.screens.first`).
    /// If `preferredHeroDisplayID` matches a connected display, that display becomes the app's designated hero display
    /// (`isHeroDisplay == true`, `heroIndex`); otherwise it gracefully falls back to the macOS primary display (index 0).
    public static func fromAppKitFrames(
        _ rawFrames: [RawDisplayFrame],
        preferredHeroDisplayID: String? = nil
    ) -> DisplayTopology {
        guard !rawFrames.isEmpty else { return .empty }

        let minX = rawFrames.map(\.x).min() ?? 0
        let maxX = rawFrames.map { $0.x + $0.width }.max() ?? 0
        let minY = rawFrames.map(\.y).min() ?? 0
        let maxY = rawFrames.map { $0.y + $0.height }.max() ?? 0

        let desktopWidth = max(0, maxX - minX)
        let desktopHeight = max(0, maxY - minY)

        let resolvedHeroIndex: Int
        if let preferredHeroDisplayID,
           !preferredHeroDisplayID.isEmpty,
           let matched = rawFrames.firstIndex(where: { $0.id == preferredHeroDisplayID }) {
            resolvedHeroIndex = matched
        } else {
            resolvedHeroIndex = 0
        }

        let items = rawFrames.enumerated().map { index, raw in
            let webX = raw.x - minX
            let webY = maxY - (raw.y + raw.height)
            let pixelWidth = Int((raw.width * raw.scale).rounded())
            let pixelHeight = Int((raw.height * raw.scale).rounded())
            let aspectRatio = raw.height > 0 ? (raw.width / raw.height) : 1.0
            let orientation: DisplayOrientation = raw.width >= raw.height ? .landscape : .portrait
            let normalized = NormalizedRect(
                x: desktopWidth > 0 ? webX / desktopWidth : 0,
                y: desktopHeight > 0 ? webY / desktopHeight : 0,
                width: desktopWidth > 0 ? raw.width / desktopWidth : 1,
                height: desktopHeight > 0 ? raw.height / desktopHeight : 1
            )
            return DisplayGeometry(
                id: raw.id,
                index: index,
                isPrimary: index == 0,
                isHeroDisplay: index == resolvedHeroIndex,
                x: webX,
                y: webY,
                width: raw.width,
                height: raw.height,
                scale: raw.scale,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight,
                aspectRatio: aspectRatio,
                orientation: orientation,
                normalizedBounds: normalized
            )
        }

        return DisplayTopology(
            count: items.count,
            primaryIndex: 0,
            heroIndex: resolvedHeroIndex,
            bounds: DisplaySize(width: desktopWidth, height: desktopHeight),
            items: items
        )
    }
}

/// User-customizable presentation preferences injected into animation themes via `window.workinOnIt.preferences`.
/// Themes own typography, sizing, and placement; users customize the copy.
public struct ThemePreferences: Codable, Sendable, Equatable {
    public static let defaultHeadline = "My agents are still workin’ on it."

    /// Effective headline text to render (either the user's trimmed custom copy or `defaultHeadline`).
    public let headlineText: String
    /// Default fallback headline so themes can inspect whether custom copy was provided.
    public let defaultHeadline: String
    /// True when the user supplied non-empty custom headline text.
    public let isCustomHeadline: Bool
    /// Whether the lock-screen headline typography should be rendered.
    public let showHeadline: Bool

    public static let `default` = ThemePreferences(customHeadline: nil, showHeadline: true)

    public init(customHeadline: String?, showHeadline: Bool = true) {
        let trimmed = customHeadline?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.defaultHeadline = Self.defaultHeadline
        self.isCustomHeadline = !trimmed.isEmpty
        self.headlineText = trimmed.isEmpty ? Self.defaultHeadline : trimmed
        self.showHeadline = showHeadline
    }

    private enum CodingKeys: String, CodingKey {
        case headlineText
        case defaultHeadline
        case isCustomHeadline
        case showHeadline
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.defaultHeadline = try container.decodeIfPresent(String.self, forKey: .defaultHeadline) ?? Self.defaultHeadline
        self.headlineText = try container.decodeIfPresent(String.self, forKey: .headlineText) ?? Self.defaultHeadline
        self.isCustomHeadline = try container.decodeIfPresent(Bool.self, forKey: .isCustomHeadline) ?? false
        self.showHeadline = try container.decodeIfPresent(Bool.self, forKey: .showHeadline) ?? true
    }
}
