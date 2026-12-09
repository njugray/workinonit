import Foundation

public enum VoyageMilestone: String, Codable, Sendable, Equatable, CaseIterable {
    case earthDock = "earth_dock"
    case karmanLine = "karman_line"
    case leoISS = "leo_iss"
    case leoUpper = "leo_upper"
    case meoGPS = "meo_gps"
    case geo = "geo"
    case lunarOrbit = "lunar_orbit"
    case sunEarthL2 = "sun_earth_l2"
    case marsOrbit = "mars_orbit"
    case jupiterOrbit = "jupiter_orbit"
    case saturnOrbit = "saturn_orbit"
    case neptuneOrbit = "neptune_orbit"
    case heliopause = "heliopause"

    public var distanceMeters: UInt64 {
        switch self {
        case .earthDock: 0
        case .karmanLine: 100_000
        case .leoISS: 400_000
        case .leoUpper: 2_000_000
        case .meoGPS: 20_200_000
        case .geo: 35_786_000
        case .lunarOrbit: 384_400_000
        case .sunEarthL2: 1_500_000_000
        case .marsOrbit: 54_600_000_000
        case .jupiterOrbit: 588_000_000_000
        case .saturnOrbit: 1_200_000_000_000
        case .neptuneOrbit: 4_350_000_000_000
        case .heliopause: 18_000_000_000_000
        }
    }

    public var chineseTitle: String {
        switch self {
        case .earthDock: "地球轨道船坞"
        case .karmanLine: "卡门线 · 太空边界"
        case .leoISS: "近地轨道 · ISS"
        case .leoUpper: "越过近地轨道"
        case .meoGPS: "中地球轨道 · GPS"
        case .geo: "地球同步轨道"
        case .lunarOrbit: "月球轨道"
        case .sunEarthL2: "日地 L2 点"
        case .marsOrbit: "火星轨道"
        case .jupiterOrbit: "木星轨道"
        case .saturnOrbit: "土星轨道"
        case .neptuneOrbit: "海王星轨道"
        case .heliopause: "日球层顶 · 星际"
        }
    }

    public var shortName: String {
        switch self {
        case .earthDock: "地球船坞"
        case .karmanLine: "卡门线"
        case .leoISS: "ISS 轨道"
        case .leoUpper: "近地上界"
        case .meoGPS: "GPS 轨道"
        case .geo: "同步轨道"
        case .lunarOrbit: "月球轨道"
        case .sunEarthL2: "日地 L2"
        case .marsOrbit: "火星轨道"
        case .jupiterOrbit: "木星轨道"
        case .saturnOrbit: "土星轨道"
        case .neptuneOrbit: "海王星轨道"
        case .heliopause: "日球层顶"
        }
    }

    public static func resolve(forMeters meters: UInt64) -> (
        current: VoyageMilestone,
        next: VoyageMilestone?,
        progress: Double
    ) {
        let all = Self.allCases
        var currentIndex = 0
        for (idx, milestone) in all.enumerated() where milestone.distanceMeters <= meters {
            currentIndex = idx
        }
        let current = all[currentIndex]
        let next = (currentIndex + 1 < all.count) ? all[currentIndex + 1] : nil
        guard let next else {
            return (current, nil, 1.0)
        }
        let d0 = log1p(Double(current.distanceMeters))
        let d1 = log1p(Double(next.distanceMeters))
        let dc = log1p(Double(meters))
        let progress = (d1 > d0) ? min(1.0, max(0.0, (dc - d0) / (d1 - d0))) : 1.0
        return (current, next, progress)
    }
}

public enum VoyageDistanceFormatter {
    private static let auMeters: Double = 149_597_870_700.0
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public static func format(meters: UInt64) -> String {
        if meters < 1_000 {
            return "\(meters) m"
        }
        if meters < 100_000 {
            return String(format: "%.1f km", locale: posixLocale, Double(meters) / 1_000.0)
        }
        if meters < 1_000_000_000 {
            return "\(groupedInteger(meters / 1_000)) km"
        }
        if Double(meters) < auMeters {
            return String(format: "%.2fM km", locale: posixLocale, Double(meters) / 1_000_000_000.0)
        }
        return String(format: "%.2f AU", locale: posixLocale, Double(meters) / auMeters)
    }

    public static func groupedInteger(_ value: UInt64) -> String {
        let digits = Array(String(value))
        var result: [Character] = []
        result.reserveCapacity(digits.count + digits.count / 3)
        for (idx, ch) in digits.reversed().enumerated() {
            if idx > 0 && idx % 3 == 0 {
                result.append(",")
            }
            result.append(ch)
        }
        return String(result.reversed())
    }
}

public struct TokenUsageSample: Sendable, Equatable {
    public let tool: AgentToolKind
    public let scopeKey: String
    public let observedTotalTokens: UInt64
    public let timestamp: Date

    public init(tool: AgentToolKind, scopeKey: String, observedTotalTokens: UInt64, timestamp: Date) {
        self.tool = tool
        self.scopeKey = scopeKey
        self.observedTotalTokens = observedTotalTokens
        self.timestamp = timestamp
    }
}

public struct VoyageShipSnapshot: Codable, Sendable, Equatable, Identifiable {
    public var id: String { tool.rawValue }
    public let tool: AgentToolKind
    public let displayName: String
    public let totalTokens: UInt64
    public let distanceMeters: UInt64
    public let milestone: VoyageMilestone
    public let nextMilestone: VoyageMilestone?
    public let progressToNext: Double
    public let lastBurnAt: Date

    public init(
        tool: AgentToolKind,
        displayName: String? = nil,
        totalTokens: UInt64,
        lastBurnAt: Date
    ) {
        self.tool = tool
        self.displayName = displayName ?? tool.defaultDisplayName
        self.totalTokens = totalTokens
        // Locked specification: strict 1 token = 1 m
        self.distanceMeters = totalTokens
        let resolved = VoyageMilestone.resolve(forMeters: totalTokens)
        self.milestone = resolved.current
        self.nextMilestone = resolved.next
        self.progressToNext = resolved.progress
        self.lastBurnAt = lastBurnAt
    }
}

public struct VoyageSnapshot: Codable, Sendable, Equatable {
    public static let empty = VoyageSnapshot(ships: [])

    public let ships: [VoyageShipSnapshot]
    public let totalDistanceMeters: UInt64

    public init(ships: [VoyageShipSnapshot]) {
        let filtered = ships
            .filter { $0.totalTokens > 0 }
            .sorted { lhs, rhs in
                if lhs.distanceMeters != rhs.distanceMeters {
                    return lhs.distanceMeters > rhs.distanceMeters
                }
                return lhs.tool.rawValue < rhs.tool.rawValue
            }
        self.ships = filtered
        self.totalDistanceMeters = filtered.reduce(0) { $0 &+ $1.distanceMeters }
    }
}

public struct VoyageLedger: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public struct ShipRecord: Codable, Sendable, Equatable {
        public let tool: AgentToolKind
        public var totalTokens: UInt64
        public var lastBurnAt: Date

        public init(tool: AgentToolKind, totalTokens: UInt64, lastBurnAt: Date) {
            self.tool = tool
            self.totalTokens = totalTokens
            self.lastBurnAt = lastBurnAt
        }
    }

    public struct WatermarkRecord: Codable, Sendable, Equatable {
        public var highWater: UInt64
        public var lastSeenAt: Date

        public init(highWater: UInt64, lastSeenAt: Date) {
            self.highWater = highWater
            self.lastSeenAt = lastSeenAt
        }
    }

    public let schemaVersion: Int
    public var ships: [String: ShipRecord]
    public var watermarks: [String: WatermarkRecord]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        ships: [String: ShipRecord] = [:],
        watermarks: [String: WatermarkRecord] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.ships = ships
        self.watermarks = watermarks
    }

    /// Records an observed cumulative token counter under `scopeKey`.
    /// When `baselineOnly` is true and `scopeKey` has not been seen yet, initializes the watermark
    /// without adding historical pre-launch tokens to the ship's voyage distance.
    @discardableResult
    public mutating func record(_ sample: TokenUsageSample, baselineOnly: Bool) -> Bool {
        guard sample.observedTotalTokens > 0, !sample.scopeKey.isEmpty else { return false }

        if let existing = watermarks[sample.scopeKey] {
            var updated = existing
            updated.lastSeenAt = max(existing.lastSeenAt, sample.timestamp)
            guard sample.observedTotalTokens > existing.highWater else {
                watermarks[sample.scopeKey] = updated
                return false
            }
            let delta = sample.observedTotalTokens - existing.highWater
            updated.highWater = sample.observedTotalTokens
            watermarks[sample.scopeKey] = updated
            addTokens(delta, to: sample.tool, at: sample.timestamp)
            return true
        }

        watermarks[sample.scopeKey] = WatermarkRecord(
            highWater: sample.observedTotalTokens,
            lastSeenAt: sample.timestamp
        )
        if baselineOnly {
            return false
        }
        addTokens(sample.observedTotalTokens, to: sample.tool, at: sample.timestamp)
        return true
    }

    private mutating func addTokens(_ delta: UInt64, to tool: AgentToolKind, at date: Date) {
        guard delta > 0 else { return }
        if var ship = ships[tool.rawValue] {
            ship.totalTokens &+= delta
            ship.lastBurnAt = max(ship.lastBurnAt, date)
            ships[tool.rawValue] = ship
        } else {
            ships[tool.rawValue] = ShipRecord(tool: tool, totalTokens: delta, lastBurnAt: date)
        }
    }

    public mutating func pruneWatermarks(olderThan cutoff: Date) {
        watermarks = watermarks.filter { $0.value.lastSeenAt >= cutoff }
    }

    public func snapshot() -> VoyageSnapshot {
        let shipSnapshots = ships.values.map { record in
            VoyageShipSnapshot(
                tool: record.tool,
                displayName: record.tool.defaultDisplayName,
                totalTokens: record.totalTokens,
                lastBurnAt: record.lastBurnAt
            )
        }
        return VoyageSnapshot(ships: shipSnapshots)
    }

    public static func load(from url: URL) -> VoyageLedger {
        guard let data = try? Data(contentsOf: url) else { return VoyageLedger() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(VoyageLedger.self, from: data)) ?? VoyageLedger()
    }

    public func save(to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }
}
