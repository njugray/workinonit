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
    public let bounds: DisplaySize
    public let items: [DisplayGeometry]

    public init(count: Int, primaryIndex: Int, bounds: DisplaySize, items: [DisplayGeometry]) {
        self.count = count
        self.primaryIndex = primaryIndex
        self.bounds = bounds
        self.items = items
    }

    public static let empty = DisplayTopology(
        count: 0,
        primaryIndex: 0,
        bounds: DisplaySize(width: 0, height: 0),
        items: []
    )

    /// Converts AppKit NSScreen frames (bottom-left origin, +Y up) into normalized Web coordinates
    /// (top-left origin at (0, 0), +Y down). Index 0 is treated as the primary display (`NSScreen.screens.first`).
    public static func fromAppKitFrames(_ rawFrames: [RawDisplayFrame]) -> DisplayTopology {
        guard !rawFrames.isEmpty else { return .empty }

        let minX = rawFrames.map(\.x).min() ?? 0
        let maxX = rawFrames.map { $0.x + $0.width }.max() ?? 0
        let minY = rawFrames.map(\.y).min() ?? 0
        let maxY = rawFrames.map { $0.y + $0.height }.max() ?? 0

        let desktopWidth = max(0, maxX - minX)
        let desktopHeight = max(0, maxY - minY)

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
            bounds: DisplaySize(width: desktopWidth, height: desktopHeight),
            items: items
        )
    }
}
