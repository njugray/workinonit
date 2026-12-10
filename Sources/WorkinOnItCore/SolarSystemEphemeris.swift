import Foundation
import simd

/// Celestial bodies rendered by the native Metal Helios engine.
public enum PlanetBodyID: Int, CaseIterable, Sendable, Codable {
    case mercury = 0
    case venus = 1
    case earth = 2
    case mars = 3
    case jupiter = 4
    case saturn = 5
    case uranus = 6
    case neptune = 7
    case moon = 8

    public static let planets: [PlanetBodyID] = [
        .mercury, .venus, .earth, .mars, .jupiter, .saturn, .uranus, .neptune,
    ]
}

/// Orbital, physical, and visual parameters for a Solar System body (NASA JPL Standish J2000.0).
public struct PlanetOrbitalSpec: Sendable {
    public let id: PlanetBodyID
    public let name: String
    /// Mean longitude at J2000.0 epoch (degrees).
    public let meanLongitudeJ2000Deg: Double
    /// Mean longitude rate (degrees per Julian century).
    public let rateDegPerCentury: Double
    /// Orbital eccentricity.
    public let eccentricity: Double
    /// Longitude of perihelion (degrees).
    public let perihelionLongitudeDeg: Double
    /// Semi-major axis in Astronomical Units.
    public let semiMajorAxisAU: Double
    /// True axial obliquity / tilt (degrees).
    public let axialTiltDeg: Double
    /// Visual sidereal spin rate (radians / second, negative for retrograde).
    public let spinRateRadPerSec: Float
    /// Rendered visual sphere radius in Helios world units.
    public let visualRadius: Float
    /// Linear RGB atmospheric rim tint.
    public let atmosphereRGB: SIMD3<Float>
    /// Atmospheric scattering strength [0...1].
    public let atmosphereStrength: Float
    /// Terminator atmospheric softness.
    public let terminatorSoftness: Float
    /// Fallback solid albedo tint.
    public let fallbackRGB: SIMD3<Float>

    public static let allSpecs: [PlanetOrbitalSpec] = [
        PlanetOrbitalSpec(
            id: .mercury,
            name: "Mercury",
            meanLongitudeJ2000Deg: 252.250906,
            rateDegPerCentury: 149472.674636,
            eccentricity: 0.205631,
            perihelionLongitudeDeg: 77.4561,
            semiMajorAxisAU: 0.387098,
            axialTiltDeg: 0.03,
            spinRateRadPerSec: 0.032,
            visualRadius: 0.0135,
            atmosphereRGB: SIMD3<Float>(0.78, 0.74, 0.68),
            atmosphereStrength: 0.04,
            terminatorSoftness: 0.04,
            fallbackRGB: SIMD3<Float>(0.55, 0.52, 0.48)
        ),
        PlanetOrbitalSpec(
            id: .venus,
            name: "Venus",
            meanLongitudeJ2000Deg: 181.979801,
            rateDegPerCentury: 58517.815676,
            eccentricity: 0.006772,
            perihelionLongitudeDeg: 131.5637,
            semiMajorAxisAU: 0.723332,
            axialTiltDeg: 177.36,
            spinRateRadPerSec: -0.020,
            visualRadius: 0.0240,
            atmosphereRGB: SIMD3<Float>(0.98, 0.80, 0.48),
            atmosphereStrength: 0.56,
            terminatorSoftness: 0.24,
            fallbackRGB: SIMD3<Float>(0.85, 0.72, 0.55)
        ),
        PlanetOrbitalSpec(
            id: .earth,
            name: "Earth",
            meanLongitudeJ2000Deg: 100.466457,
            rateDegPerCentury: 35999.372857,
            eccentricity: 0.016709,
            perihelionLongitudeDeg: 102.9373,
            semiMajorAxisAU: 1.000000,
            axialTiltDeg: 23.44,
            spinRateRadPerSec: 0.068,
            visualRadius: 0.0255,
            atmosphereRGB: SIMD3<Float>(0.26, 0.60, 1.00),
            atmosphereStrength: 0.92,
            terminatorSoftness: 0.16,
            fallbackRGB: SIMD3<Float>(0.25, 0.48, 0.82)
        ),
        PlanetOrbitalSpec(
            id: .mars,
            name: "Mars",
            meanLongitudeJ2000Deg: 355.433000,
            rateDegPerCentury: 19140.299304,
            eccentricity: 0.093401,
            perihelionLongitudeDeg: 336.0602,
            semiMajorAxisAU: 1.523679,
            axialTiltDeg: 25.19,
            spinRateRadPerSec: 0.062,
            visualRadius: 0.0175,
            atmosphereRGB: SIMD3<Float>(0.94, 0.52, 0.32),
            atmosphereStrength: 0.36,
            terminatorSoftness: 0.12,
            fallbackRGB: SIMD3<Float>(0.76, 0.38, 0.24)
        ),
        PlanetOrbitalSpec(
            id: .jupiter,
            name: "Jupiter",
            meanLongitudeJ2000Deg: 34.351519,
            rateDegPerCentury: 3034.905661,
            eccentricity: 0.048498,
            perihelionLongitudeDeg: 14.3312,
            semiMajorAxisAU: 5.204400,
            axialTiltDeg: 3.13,
            spinRateRadPerSec: 0.098,
            visualRadius: 0.0800,
            atmosphereRGB: SIMD3<Float>(0.94, 0.82, 0.66),
            atmosphereStrength: 0.34,
            terminatorSoftness: 0.16,
            fallbackRGB: SIMD3<Float>(0.80, 0.64, 0.48)
        ),
        PlanetOrbitalSpec(
            id: .saturn,
            name: "Saturn",
            meanLongitudeJ2000Deg: 50.077444,
            rateDegPerCentury: 1222.113849,
            eccentricity: 0.055548,
            perihelionLongitudeDeg: 93.0572,
            semiMajorAxisAU: 9.582600,
            axialTiltDeg: 26.73,
            spinRateRadPerSec: 0.082,
            visualRadius: 0.0680,
            atmosphereRGB: SIMD3<Float>(0.95, 0.86, 0.68),
            atmosphereStrength: 0.30,
            terminatorSoftness: 0.16,
            fallbackRGB: SIMD3<Float>(0.86, 0.76, 0.58)
        ),
        PlanetOrbitalSpec(
            id: .uranus,
            name: "Uranus",
            meanLongitudeJ2000Deg: 314.055005,
            rateDegPerCentury: 428.466998,
            eccentricity: 0.046381,
            perihelionLongitudeDeg: 173.0052,
            semiMajorAxisAU: 19.218400,
            axialTiltDeg: 97.77,
            spinRateRadPerSec: -0.052,
            visualRadius: 0.0370,
            atmosphereRGB: SIMD3<Float>(0.54, 0.88, 0.94),
            atmosphereStrength: 0.54,
            terminatorSoftness: 0.18,
            fallbackRGB: SIMD3<Float>(0.56, 0.82, 0.86)
        ),
        PlanetOrbitalSpec(
            id: .neptune,
            name: "Neptune",
            meanLongitudeJ2000Deg: 304.348665,
            rateDegPerCentury: 218.486200,
            eccentricity: 0.008988,
            perihelionLongitudeDeg: 48.1202,
            semiMajorAxisAU: 30.110000,
            axialTiltDeg: 28.32,
            spinRateRadPerSec: 0.058,
            visualRadius: 0.0355,
            atmosphereRGB: SIMD3<Float>(0.34, 0.60, 1.00),
            atmosphereStrength: 0.68,
            terminatorSoftness: 0.18,
            fallbackRGB: SIMD3<Float>(0.28, 0.46, 0.82)
        ),
        PlanetOrbitalSpec(
            id: .moon,
            name: "Moon",
            meanLongitudeJ2000Deg: 218.3164477,
            rateDegPerCentury: 481267.88123421,
            eccentricity: 0.0549,
            perihelionLongitudeDeg: 83.353243,
            semiMajorAxisAU: 0.00257,
            axialTiltDeg: 6.68,
            spinRateRadPerSec: 0.012,
            visualRadius: 0.0085,
            atmosphereRGB: SIMD3<Float>(0.72, 0.72, 0.72),
            atmosphereStrength: 0.0,
            terminatorSoftness: 0.03,
            fallbackRGB: SIMD3<Float>(0.68, 0.67, 0.65)
        ),
    ]

    public static func spec(for body: PlanetBodyID) -> PlanetOrbitalSpec {
        allSpecs[body.rawValue]
    }
}

/// Resolved orbital radii and belt parameters for single vs multi-display topologies.
public struct SolarSystemLayout: Sendable, Equatable {
    public let isMultiDisplay: Bool
    public let sunRadius: Float
    public let minOrbitRadius: Double
    public let maxOrbitRadius: Double
    public let powerLawGamma: Double
    public let beltRadius: Float
    public let beltWidth: Float
    public let kuiperRadius: Float
    public let kuiperWidth: Float
    public let baseCameraDistance: Float
    /// Visual orbit radii indexed by `PlanetBodyID.rawValue` (0...7 for planets, 8 is Moon geocentric radius).
    public let orbitRadii: [Float]

    public static let singleDisplay = SolarSystemLayout(isMultiDisplay: false)
    public static let multiDisplay = SolarSystemLayout(isMultiDisplay: true)

    public init(isMultiDisplay: Bool) {
        self.isMultiDisplay = isMultiDisplay
        self.sunRadius = 0.140
        let minR: Double
        let maxR: Double
        let gamma: Double
        if isMultiDisplay {
            minR = 0.26
            maxR = 2.22
            gamma = 0.56
            self.beltRadius = 0.70
            self.beltWidth = 0.088
            self.kuiperRadius = 2.55
            self.kuiperWidth = 0.26
            self.baseCameraDistance = 4.75
        } else {
            minR = 0.25
            maxR = 1.50
            gamma = 0.50
            self.beltRadius = 0.58
            self.beltWidth = 0.072
            self.kuiperRadius = 1.72
            self.kuiperWidth = 0.20
            self.baseCameraDistance = 4.25
        }
        self.minOrbitRadius = minR
        self.maxOrbitRadius = maxR
        self.powerLawGamma = gamma

        let planets = PlanetBodyID.planets.map { PlanetOrbitalSpec.spec(for: $0) }
        let minAU = pow(planets.first!.semiMajorAxisAU, gamma)
        let maxAU = pow(planets.last!.semiMajorAxisAU, gamma)
        var radii = planets.map { spec -> Float in
            let t = (pow(spec.semiMajorAxisAU, gamma) - minAU) / (maxAU - minAU)
            return Float(minR + (maxR - minR) * t)
        }
        let earthR = PlanetOrbitalSpec.spec(for: .earth).visualRadius
        radii.append(max(earthR * 2.75, 0.070))
        self.orbitRadii = radii
    }

    public static func forTopology(_ topology: DisplayTopology) -> SolarSystemLayout {
        topology.count > 1 ? .multiDisplay : .singleDisplay
    }
}

/// Real-time resolved 3D state of one Solar System body in right-handed Y-up ecliptic space.
public struct PlanetRenderState: Sendable, Equatable {
    public let id: PlanetBodyID
    public let position: SIMD3<Float>
    public let visualRadius: Float
    public let orbitRadius: Float
    public let longitudeRad: Double
    public let axialTiltRad: Float
    public let spinAngleRad: Float
    public let spec: PlanetOrbitalSpec

    public static func == (lhs: PlanetRenderState, rhs: PlanetRenderState) -> Bool {
        lhs.id == rhs.id
            && lhs.position == rhs.position
            && lhs.visualRadius == rhs.visualRadius
            && lhs.orbitRadius == rhs.orbitRadius
            && lhs.longitudeRad == rhs.longitudeRad
            && lhs.axialTiltRad == rhs.axialTiltRad
            && lhs.spinAngleRad == rhs.spinAngleRad
    }
}

/// Offline NASA JPL Standish J2000.0 ephemeris solver for the Solar System.
public enum SolarSystemEphemeris {
    public static let j2000JulianDate: Double = 2451545.0
    private static let unixEpochJulianDate: Double = 2440587.5
    private static let daysPerJulianCentury: Double = 36525.0
    private static let deg2Rad: Double = .pi / 180.0

    public static func julianCenturiesJ2000(for date: Date) -> Double {
        let jd = date.timeIntervalSince1970 / 86400.0 + unixEpochJulianDate
        return (jd - j2000JulianDate) / daysPerJulianCentury
    }

    public static func wrapRadiansZeroToTwoPi(_ radians: Double) -> Double {
        let twoPi = Double.pi * 2.0
        let mod = radians.truncatingRemainder(dividingBy: twoPi)
        return mod >= 0 ? mod : mod + twoPi
    }

    /// True heliocentric ecliptic longitude in radians `[0, 2π)` using 2-term equation of center.
    public static func heliocentricLongitudeRad(for body: PlanetBodyID, julianCenturies T: Double) -> Double {
        if body == .moon {
            return moonGeocentricLongitudeRad(julianCenturies: T)
        }
        let spec = PlanetOrbitalSpec.spec(for: body)
        let meanLonDeg = spec.meanLongitudeJ2000Deg + spec.rateDegPerCentury * T
        let meanAnomalyRad = (meanLonDeg - spec.perihelionLongitudeDeg) * deg2Rad
        let e = spec.eccentricity
        let eqCenter = 2.0 * e * sin(meanAnomalyRad) + 1.25 * e * e * sin(2.0 * meanAnomalyRad)
        return wrapRadiansZeroToTwoPi(meanLonDeg * deg2Rad + eqCenter)
    }

    /// Geocentric lunar ecliptic longitude in radians `[0, 2π)`.
    public static func moonGeocentricLongitudeRad(julianCenturies T: Double) -> Double {
        let meanLonDeg = 218.3164477 + 481267.88123421 * T
        let anomalyDeg = 134.9633964 + 477198.8675055 * T
        let anomalyRad = anomalyDeg * deg2Rad
        let lonRad = meanLonDeg * deg2Rad + (6.289 * deg2Rad) * sin(anomalyRad)
        return wrapRadiansZeroToTwoPi(lonRad)
    }

    /// Counter-clockwise orbital point in right-handed Y-up ecliptic coordinates (`+Y` = North Ecliptic Pole).
    public static func eclipticPosition(orbitRadius: Float, longitudeRad: Double, yOffset: Float = 0) -> SIMD3<Float> {
        let x = Float(cos(longitudeRad)) * orbitRadius
        let z = -Float(sin(longitudeRad)) * orbitRadius
        return SIMD3<Float>(x, yOffset, z)
    }

    /// Resolves all 8 planets plus Earth's Moon in right-handed Y-up ecliptic world coordinates.
    public static func planetStates(
        at date: Date,
        animTime: Double,
        isMultiDisplay: Bool
    ) -> [PlanetRenderState] {
        let T = julianCenturiesJ2000(for: date)
        let layout = isMultiDisplay ? SolarSystemLayout.multiDisplay : SolarSystemLayout.singleDisplay

        var result: [PlanetRenderState] = []
        result.reserveCapacity(PlanetBodyID.allCases.count)

        for body in PlanetBodyID.planets {
            let spec = PlanetOrbitalSpec.spec(for: body)
            let orbitR = layout.orbitRadii[body.rawValue]
            let lon = heliocentricLongitudeRad(for: body, julianCenturies: T)
            let pos = eclipticPosition(orbitRadius: orbitR, longitudeRad: lon)
            let rWorld = spec.visualRadius * (isMultiDisplay && body.rawValue >= 4 ? 1.12 : 1.0)
            let spinPeriod = (Double.pi * 2.0) / Double(max(abs(spec.spinRateRadPerSec), 1e-4))
            let spinAngle = Float(animTime.truncatingRemainder(dividingBy: spinPeriod) * Double(spec.spinRateRadPerSec))

            result.append(PlanetRenderState(
                id: body,
                position: pos,
                visualRadius: rWorld,
                orbitRadius: orbitR,
                longitudeRad: lon,
                axialTiltRad: Float(spec.axialTiltDeg * deg2Rad),
                spinAngleRad: spinAngle,
                spec: spec
            ))
        }

        // Earth's Moon in tilted geocentric orbit around Earth
        let earthState = result[PlanetBodyID.earth.rawValue]
        let moonSpec = PlanetOrbitalSpec.spec(for: .moon)
        let moonLon = moonGeocentricLongitudeRad(julianCenturies: T)
        let moonOrbitR = layout.orbitRadii[PlanetBodyID.moon.rawValue]
        let moonInclinationRad = 5.14 * deg2Rad
        let moonLocalX = Float(cos(moonLon)) * moonOrbitR
        let moonLocalZ = -Float(sin(moonLon)) * moonOrbitR
        let moonLocalY = Float(sin(moonLon) * sin(moonInclinationRad)) * moonOrbitR
        let moonPos = earthState.position + SIMD3<Float>(moonLocalX, moonLocalY, moonLocalZ)

        result.append(PlanetRenderState(
            id: .moon,
            position: moonPos,
            visualRadius: moonSpec.visualRadius,
            orbitRadius: moonOrbitR,
            longitudeRad: moonLon,
            axialTiltRad: Float(moonSpec.axialTiltDeg * deg2Rad),
            spinAngleRad: Float(moonLon),
            spec: moonSpec
        ))

        return result
    }
}

/// Persistent interactive camera parameters and Metal matrix builders.
public struct HeliosCameraState: Codable, Sendable, Equatable {
    public static let minZoom: Double = 0.45
    public static let maxZoom: Double = 2.10
    public static let minPitchDeg: Double = 6.0
    public static let maxPitchDeg: Double = 88.0
    public static let autoYawDegPerSec: Double = 1.6
    public static let autoPitchBreathDeg: Double = 4.5
    public static let autoPitchBreathFreqRadPerSec: Double = 0.07
    public static let storageKey = "helios.cameraState.v1"

    public var zoom: Double
    public var yawDeg: Double
    public var pitchDeg: Double
    public var autoRotate: Bool
    public var anchorTimestamp: TimeInterval
    public var anchorYawDeg: Double
    public var anchorPitchDeg: Double

    public static let `default` = HeliosCameraState(
        zoom: 1.0,
        yawDeg: 0.0,
        pitchDeg: 32.0,
        autoRotate: false,
        anchorTimestamp: 0.0,
        anchorYawDeg: 0.0,
        anchorPitchDeg: 32.0
    )

    public init(
        zoom: Double = 1.0,
        yawDeg: Double = 0.0,
        pitchDeg: Double = 32.0,
        autoRotate: Bool = false,
        anchorTimestamp: TimeInterval = 0.0,
        anchorYawDeg: Double = 0.0,
        anchorPitchDeg: Double = 32.0
    ) {
        self.zoom = Self.clampZoom(zoom)
        self.yawDeg = Self.wrapDeg180(yawDeg)
        self.pitchDeg = Self.clampPitch(pitchDeg)
        self.autoRotate = autoRotate
        self.anchorTimestamp = anchorTimestamp
        self.anchorYawDeg = Self.wrapDeg180(anchorYawDeg)
        self.anchorPitchDeg = Self.clampPitch(anchorPitchDeg)
    }

    public static func clampZoom(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(maxZoom, max(minZoom, value))
    }

    public static func clampPitch(_ value: Double) -> Double {
        guard value.isFinite else { return 32.0 }
        return min(maxPitchDeg, max(minPitchDeg, value))
    }

    public static func wrapDeg180(_ deg: Double) -> Double {
        guard deg.isFinite else { return 0.0 }
        let mod = ((deg + 180.0).truncatingRemainder(dividingBy: 360.0) + 360.0)
            .truncatingRemainder(dividingBy: 360.0) - 180.0
        return mod
    }

    public mutating func setAutoRotate(_ enabled: Bool, now wallTime: TimeInterval) {
        if enabled == autoRotate { return }
        if enabled {
            anchorTimestamp = wallTime
            anchorYawDeg = yawDeg
            anchorPitchDeg = pitchDeg
            autoRotate = true
        } else {
            let cur = effective(at: wallTime)
            yawDeg = Self.wrapDeg180(Double(cur.yawDeg))
            pitchDeg = Self.clampPitch(Double(cur.pitchDeg))
            autoRotate = false
        }
    }

    public func effective(at wallTime: TimeInterval) -> (zoom: Float, yawDeg: Float, pitchDeg: Float) {
        let clampedZoom = Float(Self.clampZoom(zoom))
        guard autoRotate else {
            return (clampedZoom, Float(Self.wrapDeg180(yawDeg)), Float(Self.clampPitch(pitchDeg)))
        }
        let elapsed = max(0.0, wallTime - anchorTimestamp)
        let yaw = Self.wrapDeg180(anchorYawDeg + elapsed * Self.autoYawDegPerSec)
        let pitch = min(
            84.0,
            max(8.0, anchorPitchDeg + sin(elapsed * Self.autoPitchBreathFreqRadPerSec) * Self.autoPitchBreathDeg)
        )
        return (clampedZoom, Float(yaw), Float(pitch))
    }

    public func cameraEye(baseDistance: Float, wallTime: TimeInterval) -> SIMD3<Float> {
        let eff = effective(at: wallTime)
        let yawRad = Double(eff.yawDeg) * Double.pi / 180.0
        let pitchRad = Double(eff.pitchDeg) * Double.pi / 180.0
        let dist = max(0.8, baseDistance / max(eff.zoom, 0.25))
        let cosP = cos(pitchRad)
        let sinP = sin(pitchRad)
        let x = Float(sin(yawRad) * cosP) * dist
        let y = Float(sinP) * dist
        let z = Float(cos(yawRad) * cosP) * dist
        return SIMD3<Float>(x, y, z)
    }

    /// Right-handed Y-up view matrix looking from `eye` toward `target`.
    public static func lookAt(
        eye: SIMD3<Float>,
        target: SIMD3<Float> = .zero,
        up: SIMD3<Float> = SIMD3<Float>(0, 1, 0)
    ) -> simd_float4x4 {
        let f = simd_normalize(target - eye)
        let s = simd_normalize(simd_cross(f, up))
        let u = simd_cross(s, f)

        return simd_float4x4(
            SIMD4<Float>(s.x, u.x, -f.x, 0),
            SIMD4<Float>(s.y, u.y, -f.y, 0),
            SIMD4<Float>(s.z, u.z, -f.z, 0),
            SIMD4<Float>(-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)
        )
    }

    /// Asymmetric off-center perspective projection (`[0, 1]` Metal NDC depth) centered on the Hero display.
    /// Guarantees pixel-exact continuous seams across arbitrary multi-display virtual-desktop topologies.
    public static func offCenterPerspective(
        screen: DisplayGeometry,
        topology: DisplayTopology,
        fovYRadians: Float,
        near: Float,
        far: Float,
        viewportAspect: Float? = nil
    ) -> simd_float4x4 {
        let hero: DisplayGeometry
        if !topology.items.isEmpty {
            let idx = max(0, min(topology.heroIndex, topology.items.count - 1))
            hero = topology.items[idx]
        } else {
            hero = screen
        }

        let sunX = Float(hero.x + hero.width * 0.5)
        let sunY = Float(hero.y + hero.height * 0.5)
        let heroHeight = Float(max(hero.height, 1.0))
        let halfH = tan(fovYRadians * 0.5)
        let scale = (2.0 * halfH) / heroHeight

        var l = (Float(screen.x) - sunX) * scale
        var r = (Float(screen.x + screen.width) - sunX) * scale
        let t = (sunY - Float(screen.y)) * scale
        let b = (sunY - Float(screen.y + screen.height)) * scale

        if let viewportAspect, viewportAspect.isFinite, viewportAspect > 0.05 {
            let hSpan = max(t - b, 1e-4)
            let midX = 0.5 * (l + r)
            let halfW = 0.5 * hSpan * viewportAspect
            l = midX - halfW
            r = midX + halfW
        }

        let invW = 1.0 / max(r - l, 1e-6)
        let invH = 1.0 / max(t - b, 1e-6)
        let invDepth = 1.0 / max(far - near, 1e-6)

        return simd_float4x4(
            SIMD4<Float>(2.0 * invW, 0, 0, 0),
            SIMD4<Float>(0, 2.0 * invH, 0, 0),
            SIMD4<Float>((r + l) * invW, (t + b) * invH, -far * invDepth, -1.0),
            SIMD4<Float>(0, 0, -(far * near) * invDepth, 0)
        )
    }

    public static func load(from defaults: UserDefaults = .standard) -> HeliosCameraState {
        guard let data = defaults.data(forKey: storageKey),
              let state = try? JSONDecoder().decode(HeliosCameraState.self, from: data)
        else { return .default }
        return state
    }

    public func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

/// Active Agent vessel slot & C1-continuous closed Hermite + orbital loop math in 3D ecliptic coordinates.
public struct AgentVesselSlot: Sendable {
    public let homePlanet: PlanetBodyID
    public let beltAngleOffsetRad: Float
    public let cycleOffset: Double

    public static let slots: [AgentVesselSlot] = [
        AgentVesselSlot(homePlanet: .earth, beltAngleOffsetRad: 0.38, cycleOffset: 0.05),
        AgentVesselSlot(homePlanet: .mars, beltAngleOffsetRad: -0.32, cycleOffset: 0.42),
        AgentVesselSlot(homePlanet: .venus, beltAngleOffsetRad: 0.52, cycleOffset: 0.58),
        AgentVesselSlot(homePlanet: .mercury, beltAngleOffsetRad: -0.46, cycleOffset: 0.27),
        AgentVesselSlot(homePlanet: .earth, beltAngleOffsetRad: -0.58, cycleOffset: 0.74),
        AgentVesselSlot(homePlanet: .mars, beltAngleOffsetRad: 0.49, cycleOffset: 0.16),
        AgentVesselSlot(homePlanet: .venus, beltAngleOffsetRad: -0.36, cycleOffset: 0.89),
        AgentVesselSlot(homePlanet: .mercury, beltAngleOffsetRad: 0.44, cycleOffset: 0.63),
    ]
}

public struct AgentVesselPose: Sendable {
    public let tool: AgentToolKind
    public let label: String
    public let state: AgentSessionState
    public let rgb: SIMD3<Float>
    public let position: SIMD3<Float>
    public let trail: [SIMD3<Float>]
    public let loopSamples: [SIMD3<Float>]
    public let distanceMeters: UInt64
    public let isHighlighted: Bool
    public let isDimmed: Bool

    public init(
        tool: AgentToolKind,
        label: String,
        state: AgentSessionState,
        rgb: SIMD3<Float>,
        position: SIMD3<Float>,
        trail: [SIMD3<Float>],
        loopSamples: [SIMD3<Float>],
        distanceMeters: UInt64 = 0,
        isHighlighted: Bool = false,
        isDimmed: Bool = false
    ) {
        self.tool = tool
        self.label = label
        self.state = state
        self.rgb = rgb
        self.position = position
        self.trail = trail
        self.loopSamples = loopSamples
        self.distanceMeters = distanceMeters
        self.isHighlighted = isHighlighted
        self.isDimmed = isDimmed
    }
}

public enum AgentVesselMath {
    private static let s1: Double = 0.34
    private static let s2: Double = 0.52
    private static let s3: Double = 0.84

    public static func linearColor(for tool: AgentToolKind) -> SIMD3<Float> {
        func srgbToLinear(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
            let sr = r / 255.0, sg = g / 255.0, sb = b / 255.0
            return SIMD3<Float>(powf(sr, 2.2), powf(sg, 2.2), powf(sb, 2.2))
        }
        switch tool {
        case .claude: return srgbToLinear(238, 152, 108)
        case .codex: return srgbToLinear(126, 224, 186)
        case .antigravity: return srgbToLinear(158, 150, 242)
        case .cursor: return srgbToLinear(148, 198, 246)
        case .gemini: return srgbToLinear(142, 184, 248)
        case .windsurf: return srgbToLinear(122, 212, 224)
        case .opencode: return srgbToLinear(216, 178, 134)
        case .copilot: return srgbToLinear(164, 186, 232)
        case .qwen: return srgbToLinear(168, 146, 250)
        case .kimi: return srgbToLinear(134, 218, 244)
        case .kilocode: return srgbToLinear(246, 214, 114)
        case .mimocode: return srgbToLinear(248, 166, 112)
        case .zcode: return srgbToLinear(142, 226, 152)
        case .cline: return srgbToLinear(186, 174, 240)
        case .minimax: return srgbToLinear(244, 116, 156)
        case .pi: return srgbToLinear(236, 198, 118)
        case .omp: return srgbToLinear(242, 168, 146)
        case .goose: return srgbToLinear(154, 214, 232)
        case .kiro: return srgbToLinear(176, 152, 246)
        case .droid: return srgbToLinear(238, 142, 118)
        case .muse: return srgbToLinear(132, 192, 248)
        case .grok: return srgbToLinear(224, 228, 242)
        case .trae: return srgbToLinear(118, 226, 198)
        case .qoder: return srgbToLinear(162, 174, 248)
        case .codebuddy: return srgbToLinear(124, 206, 244)
        case .continuecli: return srgbToLinear(192, 204, 242)
        case .devin: return srgbToLinear(114, 224, 212)
        case .crush: return srgbToLinear(242, 134, 196)
        case .vibe: return srgbToLinear(248, 184, 108)
        case .auggie: return srgbToLinear(152, 228, 172)
        case .rovodev: return srgbToLinear(128, 182, 250)
        case .hermes: return srgbToLinear(232, 194, 138)
        case .codebuff: return srgbToLinear(164, 232, 142)
        case .openclaude: return srgbToLinear(242, 168, 124)
        case .reasonix: return srgbToLinear(138, 176, 246)
        case .primeagent: return srgbToLinear(198, 158, 248)
        case .jcode: return srgbToLinear(246, 204, 136)
        case .ante: return srgbToLinear(148, 222, 216)
        case .autohand: return srgbToLinear(224, 166, 236)
        case .commandcode: return srgbToLinear(168, 216, 162)
        case .openclaw: return srgbToLinear(244, 136, 132)
        case .custom: return srgbToLinear(196, 204, 218)
        }
    }

    public static func singleWordLabel(for tool: AgentToolKind, displayName: String? = nil) -> String {
        switch tool {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .cursor: return "Cursor"
        case .gemini: return "Gemini"
        case .windsurf: return "Windsurf"
        case .opencode: return "OpenCode"
        case .copilot: return "Copilot"
        case .qwen: return "Qwen"
        case .kimi: return "Kimi"
        case .kilocode: return "Kilo"
        case .mimocode: return "MiMo"
        case .zcode: return "ZCode"
        case .cline: return "Cline"
        case .minimax: return "MiniMax"
        case .pi: return "Pi"
        case .omp: return "OMP"
        case .goose: return "Goose"
        case .kiro: return "Kiro"
        case .droid: return "Droid"
        case .muse: return "Muse"
        case .grok: return "Grok"
        case .trae: return "TRAE"
        case .qoder: return "Qoder"
        case .codebuddy: return "CodeBuddy"
        case .continuecli: return "Continue"
        case .devin: return "Devin"
        case .crush: return "Crush"
        case .vibe: return "Vibe"
        case .auggie: return "Auggie"
        case .rovodev: return "RovoDev"
        case .hermes: return "Hermes"
        case .codebuff: return "Codebuff"
        case .openclaude: return "OpenClaude"
        case .reasonix: return "Reasonix"
        case .primeagent: return "Prime"
        case .jcode: return "Jcode"
        case .ante: return "Ante"
        case .autohand: return "Autohand"
        case .commandcode: return "Command"
        case .openclaw: return "OpenClaw"
        case .custom:
            let raw = displayName ?? tool.defaultDisplayName
            let first = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: { $0.isWhitespace })
                .first
                .map(String.init) ?? "Agent"
            return String(first.prefix(14))
        }
    }

    public static func singleWordLabel(for session: AgentSessionSnapshot) -> String {
        singleWordLabel(for: session.tool, displayName: session.displayName)
    }

    public struct ClosedLoop: Sendable {
        public let hx: Double
        public let hz: Double
        public let homeDockR: Double
        private let bx: Double
        private let bz: Double
        private let beltLoopR: Double
        private let aArr: Double
        private let dAlpha: Double
        private let bIn: Double
        private let dBeta: Double
        private let pDep: SIMD2<Double>
        private let vDep: SIMD2<Double>
        private let pArr: SIMD2<Double>
        private let vArr: SIMD2<Double>
        private let qIn: SIMD2<Double>
        private let wIn: SIMD2<Double>
        private let qOut: SIMD2<Double>
        private let wOut: SIMD2<Double>
        private let lenOut: Double = s1
        private let lenMine: Double = s2 - s1
        private let lenIn: Double = s3 - s2
        private let lenDock: Double = 1.0 - s3

        public init(homePlanet: PlanetRenderState, beltRadius: Float, beltAngleOffsetRad: Float) {
            let homeR = Double(homePlanet.orbitRadius)
            let homeAng = homePlanet.longitudeRad
            let bR = Double(beltRadius)
            let bAng = homeAng + Double(beltAngleOffsetRad)

            self.homeDockR = max(Double(homePlanet.visualRadius) * 1.95, 0.044)
            self.beltLoopR = 0.032

            // Same CCW ecliptic coordinates: x = cos(a)*R, z = -sin(a)*R
            self.hx = cos(homeAng) * homeR
            self.hz = -sin(homeAng) * homeR
            self.bx = cos(bAng) * bR
            self.bz = -sin(bAng) * bR

            let dirAng = atan2(bz - hz, bx - hx)
            let bow = 0.24
            self.aArr = dirAng + Double.pi * 0.5 + bow
            self.dAlpha = Double.pi - 2.0 * bow
            let aDep = aArr + dAlpha
            self.bIn = dirAng - Double.pi * 0.5 + bow
            self.dBeta = Double.pi - 2.0 * bow
            let bOut = bIn + dBeta

            self.pDep = SIMD2<Double>(hx + cos(aDep) * homeDockR, hz + sin(aDep) * homeDockR)
            self.vDep = SIMD2<Double>(-sin(aDep) * homeDockR * (dAlpha / lenDock), cos(aDep) * homeDockR * (dAlpha / lenDock))
            self.pArr = SIMD2<Double>(hx + cos(aArr) * homeDockR, hz + sin(aArr) * homeDockR)
            self.vArr = SIMD2<Double>(-sin(aArr) * homeDockR * (dAlpha / lenDock), cos(aArr) * homeDockR * (dAlpha / lenDock))
            self.qIn = SIMD2<Double>(bx + cos(bIn) * beltLoopR, bz + sin(bIn) * beltLoopR)
            self.wIn = SIMD2<Double>(-sin(bIn) * beltLoopR * (dBeta / lenMine), cos(bIn) * beltLoopR * (dBeta / lenMine))
            self.qOut = SIMD2<Double>(bx + cos(bOut) * beltLoopR, bz + sin(bOut) * beltLoopR)
            self.wOut = SIMD2<Double>(-sin(bOut) * beltLoopR * (dBeta / lenMine), cos(bOut) * beltLoopR * (dBeta / lenMine))
        }

        private static func hermite(
            _ p0: SIMD2<Double>,
            _ m0: SIMD2<Double>,
            _ p1: SIMD2<Double>,
            _ m1: SIMD2<Double>,
            _ u: Double
        ) -> SIMD2<Double> {
            let u2 = u * u
            let u3 = u2 * u
            let h00 = 2 * u3 - 3 * u2 + 1
            let h10 = u3 - 2 * u2 + u
            let h01 = -2 * u3 + 3 * u2
            let h11 = u3 - u2
            return h00 * p0 + h10 * m0 + h01 * p1 + h11 * m1
        }

        public func sample(_ rawS: Double) -> SIMD3<Float> {
            let s = ((rawS.truncatingRemainder(dividingBy: 1.0)) + 1.0).truncatingRemainder(dividingBy: 1.0)
            let pt2: SIMD2<Double>
            let y: Double
            if s < s1 {
                let u = s / lenOut
                let arch = sin(u * Double.pi)
                pt2 = Self.hermite(pDep, vDep * lenOut, qIn, wIn * lenOut, u)
                y = 0.016 * arch * arch
            } else if s < s2 {
                let a = bIn + dBeta * ((s - s1) / lenMine)
                pt2 = SIMD2<Double>(bx + cos(a) * beltLoopR, bz + sin(a) * beltLoopR)
                y = 0.0
            } else if s < s3 {
                let u = (s - s2) / lenIn
                let arch = sin(u * Double.pi)
                pt2 = Self.hermite(qOut, wOut * lenIn, pArr, vArr * lenIn, u)
                y = -0.012 * arch * arch
            } else {
                let a = aArr + dAlpha * ((s - s3) / lenDock)
                pt2 = SIMD2<Double>(hx + cos(a) * homeDockR, hz + sin(a) * homeDockR)
                y = 0.0
            }
            return SIMD3<Float>(Float(pt2.x), Float(y), Float(pt2.y))
        }
    }

    private static func statePriority(_ state: AgentSessionState) -> Int {
        switch state {
        case .error: 5
        case .waiting: 4
        case .working: 3
        case .completed: 2
        case .idle: 1
        }
    }

    static func sortRank(_ tool: AgentToolKind) -> Int {
        switch tool {
        case .claude: 0
        case .codex: 1
        case .antigravity: 2
        case .cursor: 3
        case .gemini: 4
        case .windsurf: 5
        case .opencode: 6
        case .copilot: 7
        case .qwen: 8
        case .kimi: 9
        case .kilocode: 10
        case .mimocode: 11
        case .zcode: 12
        case .cline: 13
        case .minimax: 14
        case .pi: 15
        case .omp: 16
        case .goose: 17
        case .kiro: 18
        case .droid: 19
        case .muse: 20
        case .grok: 21
        case .trae: 22
        case .qoder: 23
        case .codebuddy: 24
        case .continuecli: 25
        case .devin: 26
        case .crush: 27
        case .vibe: 28
        case .auggie: 29
        case .rovodev: 30
        case .hermes: 31
        case .codebuff: 32
        case .openclaude: 33
        case .reasonix: 34
        case .primeagent: 35
        case .jcode: 36
        case .ante: 37
        case .autohand: 38
        case .commandcode: 39
        case .openclaw: 40
        case .custom: 41
        }
    }

    public static func activeVessels(
        snapshot: AgentStatusSnapshot,
        planets: [PlanetRenderState],
        beltRadius: Float,
        wallSec: Double
    ) -> [AgentVesselPose] {
        let layout: SolarSystemLayout = abs(beltRadius - SolarSystemLayout.multiDisplay.beltRadius) < 0.01
            ? .multiDisplay
            : .singleDisplay
        return activeVessels(
            snapshot: snapshot,
            planets: planets,
            layout: layout,
            wallSec: wallSec,
            highlightedTool: nil
        )
    }

    public static func activeVessels(
        snapshot: AgentStatusSnapshot,
        planets: [PlanetRenderState],
        layout: SolarSystemLayout,
        wallSec: Double,
        highlightedTool: AgentToolKind? = nil
    ) -> [AgentVesselPose] {
        guard planets.count > PlanetBodyID.earth.rawValue else { return [] }
        let earth = planets[PlanetBodyID.earth.rawValue]
        let voyageByTool = Dictionary(
            snapshot.voyage.ships.map { ($0.tool, $0) },
            uniquingKeysWith: { lhs, _ in lhs }
        )

        var byTool: [AgentToolKind: AgentSessionSnapshot] = [:]
        for session in snapshot.sessions where session.state != .idle {
            if let existing = byTool[session.tool] {
                if statePriority(session.state) > statePriority(existing.state) {
                    byTool[session.tool] = session
                }
            } else {
                byTool[session.tool] = session
            }
        }

        let ordered = byTool.values
            .sorted { lhs, rhs in
                let rl = sortRank(lhs.tool)
                let rr = sortRank(rhs.tool)
                if rl != rr { return rl < rr }
                return lhs.displayName < rhs.displayName
            }
            .prefix(AgentVesselSlot.slots.count)

        var result: [AgentVesselPose] = []
        result.reserveCapacity(ordered.count + 1)

        for (index, session) in ordered.enumerated() {
            let slot = AgentVesselSlot.slots[index % AgentVesselSlot.slots.count]
            let rgb: SIMD3<Float> = switch session.state {
            case .error: SIMD3<Float>(0.78, 0.16, 0.16)
            case .waiting: SIMD3<Float>(0.88, 0.64, 0.27)
            default: linearColor(for: session.tool)
            }

            let label = singleWordLabel(for: session)
            let voyageShip = voyageByTool[session.tool]
            let distanceMeters = voyageShip?.distanceMeters ?? 0
            let isHighlighted = (highlightedTool == session.tool)
            let isDimmed = (highlightedTool != nil && !isHighlighted)

            if distanceMeters > 0 {
                let flightPath = VoyageTrajectoryMath.sampleFlightPath(
                    tool: session.tool,
                    distanceMeters: distanceMeters,
                    earth: earth,
                    layout: layout,
                    sampleCount: 64
                )
                let tip = flightPath.last ?? earth.position
                let pos: SIMD3<Float>
                let trail: [SIMD3<Float>]

                if session.state == .completed {
                    pos = tip
                    trail = Array(flightPath.suffix(10).reversed())
                } else if session.state == .waiting || session.state == .error {
                    let hold = Float(0.004 * sin(wallSec * 0.42))
                    pos = tip + SIMD3<Float>(hold, 0, -hold * 0.5)
                    trail = [pos] + Array(flightPath.suffix(12).reversed())
                } else {
                    let phase = wallSec * 0.55 + slot.cycleOffset * Double.pi * 2.0
                    let jitter = SIMD3<Float>(
                        Float(cos(phase)) * 0.009,
                        Float(sin(phase * 0.7)) * 0.004,
                        Float(sin(phase)) * 0.009
                    )
                    pos = tip + jitter
                    trail = [pos] + Array(flightPath.suffix(16).reversed())
                }

                result.append(AgentVesselPose(
                    tool: session.tool,
                    label: label,
                    state: session.state,
                    rgb: rgb,
                    position: pos,
                    trail: trail,
                    loopSamples: flightPath,
                    distanceMeters: distanceMeters,
                    isHighlighted: isHighlighted,
                    isDimmed: isDimmed
                ))
            } else {
                let homePlanet = planets[slot.homePlanet.rawValue]
                let loop = ClosedLoop(
                    homePlanet: homePlanet,
                    beltRadius: layout.beltRadius,
                    beltAngleOffsetRad: slot.beltAngleOffsetRad
                )

                var loopSamples: [SIMD3<Float>] = []
                if session.state != .completed || isHighlighted {
                    let segs = 64
                    loopSamples.reserveCapacity(segs + 1)
                    for k in 0...segs {
                        loopSamples.append(loop.sample(Double(k) / Double(segs)))
                    }
                }

                let pos: SIMD3<Float>
                var trail: [SIMD3<Float>] = []

                if session.state == .completed {
                    let ang = wallSec * 0.14 + slot.cycleOffset * Double.pi * 2.0
                    pos = SIMD3<Float>(
                        Float(loop.hx + cos(ang) * loop.homeDockR),
                        0,
                        Float(loop.hz + sin(ang) * loop.homeDockR)
                    )
                    for k in 0...10 {
                        let a = ang - Double(k) * 0.06
                        trail.append(SIMD3<Float>(
                            Float(loop.hx + cos(a) * loop.homeDockR),
                            0,
                            Float(loop.hz + sin(a) * loop.homeDockR)
                        ))
                    }
                } else if session.state == .waiting || session.state == .error {
                    let holdS = 0.17 + 0.004 * sin(wallSec * 0.42)
                    pos = loop.sample(holdS)
                    for k in 0...12 {
                        trail.append(loop.sample(holdS - Double(k) * 0.0040))
                    }
                } else {
                    let s = (wallSec * 0.024 + slot.cycleOffset).truncatingRemainder(dividingBy: 1.0)
                    pos = loop.sample(s)
                    for k in 0...16 {
                        trail.append(loop.sample(s - Double(k) * 0.0062))
                    }
                }

                result.append(AgentVesselPose(
                    tool: session.tool,
                    label: label,
                    state: session.state,
                    rgb: rgb,
                    position: pos,
                    trail: trail,
                    loopSamples: loopSamples,
                    distanceMeters: 0,
                    isHighlighted: isHighlighted,
                    isDimmed: isDimmed
                ))
            }
        }

        // Emit standby translucent vessels for detected live agent processes with no active session yet.
        let standbyTools = snapshot.liveProcessTools
            .filter { tool in !result.contains(where: { $0.tool == tool }) }
            .sorted { sortRank($0) < sortRank($1) }

        for (extraIdx, tool) in standbyTools.enumerated() where result.count < 15 {
            let slotIndex = (ordered.count + extraIdx) % AgentVesselSlot.slots.count
            let slot = AgentVesselSlot.slots[slotIndex]
            let isHighlighted = (highlightedTool == tool)
            let isDimmed = (highlightedTool != nil && !isHighlighted)
            let ship = voyageByTool[tool]
            let distanceMeters = ship?.distanceMeters ?? 0
            let label = singleWordLabel(for: tool, displayName: ship?.displayName ?? tool.defaultDisplayName)
            let rgb = linearColor(for: tool)

            if distanceMeters > 0 {
                let flightPath = VoyageTrajectoryMath.sampleFlightPath(
                    tool: tool,
                    distanceMeters: distanceMeters,
                    earth: earth,
                    layout: layout,
                    sampleCount: 64
                )
                let tip = flightPath.last ?? earth.position
                let trail = Array(flightPath.suffix(12).reversed())
                result.append(AgentVesselPose(
                    tool: tool,
                    label: label,
                    state: .idle,
                    rgb: rgb,
                    position: tip,
                    trail: trail,
                    loopSamples: flightPath,
                    distanceMeters: distanceMeters,
                    isHighlighted: isHighlighted,
                    isDimmed: isDimmed
                ))
            } else {
                let homePlanet = planets[slot.homePlanet.rawValue]
                let loop = ClosedLoop(
                    homePlanet: homePlanet,
                    beltRadius: layout.beltRadius,
                    beltAngleOffsetRad: slot.beltAngleOffsetRad
                )
                let segs = 64
                var loopSamples: [SIMD3<Float>] = []
                loopSamples.reserveCapacity(segs + 1)
                for k in 0...segs {
                    loopSamples.append(loop.sample(Double(k) / Double(segs)))
                }
                let ang = wallSec * 0.10 + slot.cycleOffset * Double.pi * 2.0
                let pos = SIMD3<Float>(
                    Float(loop.hx + cos(ang) * loop.homeDockR),
                    0,
                    Float(loop.hz + sin(ang) * loop.homeDockR)
                )
                var trail: [SIMD3<Float>] = []
                for k in 0...8 {
                    let a = ang - Double(k) * 0.055
                    trail.append(SIMD3<Float>(
                        Float(loop.hx + cos(a) * loop.homeDockR),
                        0,
                        Float(loop.hz + sin(a) * loop.homeDockR)
                    ))
                }
                result.append(AgentVesselPose(
                    tool: tool,
                    label: label,
                    state: .idle,
                    rgb: rgb,
                    position: pos,
                    trail: trail,
                    loopSamples: loopSamples,
                    distanceMeters: 0,
                    isHighlighted: isHighlighted,
                    isDimmed: isDimmed
                ))
            }
        }

        if let targetTool = highlightedTool,
           !result.contains(where: { $0.tool == targetTool }),
           let ship = voyageByTool[targetTool],
           ship.distanceMeters > 0 {
            let flightPath = VoyageTrajectoryMath.sampleFlightPath(
                tool: ship.tool,
                distanceMeters: ship.distanceMeters,
                earth: earth,
                layout: layout,
                sampleCount: 64
            )
            let tip = flightPath.last ?? earth.position
            let trail = Array(flightPath.suffix(16).reversed())
            result.append(AgentVesselPose(
                tool: ship.tool,
                label: singleWordLabel(for: ship.tool, displayName: ship.displayName),
                state: .idle,
                rgb: linearColor(for: ship.tool),
                position: tip,
                trail: trail,
                loopSamples: flightPath,
                distanceMeters: ship.distanceMeters,
                isHighlighted: true,
                isDimmed: false
            ))
        }

        return result
    }
}

public enum VoyageTrajectoryMath {
    public static func targetHeliocentricRadius(distanceMeters: UInt64, layout: SolarSystemLayout) -> Float {
        let rEarth = Double(layout.orbitRadii[PlanetBodyID.earth.rawValue])
        let rMars = max(rEarth + 0.06, Double(layout.orbitRadii[PlanetBodyID.mars.rawValue]))
        let rBelt = Double(layout.beltRadius)
        let rJup = Double(layout.orbitRadii[PlanetBodyID.jupiter.rawValue])
        let rSat = Double(layout.orbitRadii[PlanetBodyID.saturn.rawValue])
        let rUra = Double(layout.orbitRadii[PlanetBodyID.uranus.rawValue])
        let rNep = Double(layout.orbitRadii[PlanetBodyID.neptune.rawValue])
        let rKuiperOuter = Double(layout.kuiperRadius) * 1.16

        let dockR = max(Double(PlanetOrbitalSpec.spec(for: .earth).visualRadius) * 1.95, 0.044)
        let rStart = min(rEarth + dockR, rEarth + (rMars - rEarth) * 0.48)
        guard distanceMeters > 0 else { return Float(rStart) }

        let anchors: [(meters: Double, radius: Double)] = [
            (1.0, rStart),
            (408_000.0, rStart + (rMars - rStart) * 0.12),
            (35_786_000.0, rStart + (rMars - rStart) * 0.30),
            (384_400_000.0, rStart + (rMars - rStart) * 0.56),
            (54_600_000_000.0, rMars),
            (300_000_000_000.0, rBelt),
            (628_730_000_000.0, rJup),
            (1_275_000_000_000.0, rSat),
            (2_723_950_000_000.0, rUra),
            (4_351_400_000_000.0, rNep),
            (25_000_000_000_000.0, rKuiperOuter),
        ]

        let d = Double(distanceMeters)
        if d <= anchors[0].meters {
            return Float(anchors[0].radius)
        }
        if let last = anchors.last, d >= last.meters {
            let extra = min(0.22, log10(d / last.meters) * 0.09)
            return Float(last.radius + extra)
        }

        for idx in 0..<(anchors.count - 1) {
            let a0 = anchors[idx]
            let a1 = anchors[idx + 1]
            if d <= a1.meters {
                let l0 = log10(a0.meters)
                let l1 = log10(a1.meters)
                let frac = min(1.0, max(0.0, (log10(d) - l0) / max(1e-6, l1 - l0)))
                return Float(a0.radius + (a1.radius - a0.radius) * frac)
            }
        }
        return Float(rKuiperOuter)
    }

    public static func sampleFlightPath(
        tool: AgentToolKind,
        distanceMeters: UInt64,
        earth: PlanetRenderState,
        layout: SolarSystemLayout,
        sampleCount: Int = 64
    ) -> [SIMD3<Float>] {
        let rank = AgentVesselMath.sortRank(tool)
        let lane = Double(rank)
        // Lane offset separates departure azimuth & inclination only — never distorts arc length!
        let departureOffsetRad = ((lane * 0.61803398875).truncatingRemainder(dividingBy: 1.0) - 0.5) * 0.24
        let inclinationSign: Double = (rank % 2 == 0) ? 1.0 : -1.0
        let inclinationAmp = Float((0.018 + Double(rank % 4) * 0.009) * inclinationSign)

        let r0 = Double(earth.orbitRadius) + Double(earth.visualRadius) * 1.15
        let theta0 = earth.longitudeRad + departureOffsetRad
        let rEnd = Double(targetHeliocentricRadius(distanceMeters: distanceMeters, layout: layout))
        let reachFrac = min(1.0, max(0.0, (rEnd - r0) / max(Double(layout.kuiperRadius) - r0, 0.2)))
        // Strictly monotonic angular sweep depending ONLY on voyage distance so shorter distance never looks farther.
        let totalSweep = 0.08 + 1.48 * pow(reachFrac, 0.85)

        let steps = max(2, sampleCount)
        var samples: [SIMD3<Float>] = []
        samples.reserveCapacity(steps + 1)

        for i in 0...steps {
            let u = Double(i) / Double(steps)
            let rEase = u * u * (3.0 - 2.0 * u)
            let rBlend = 0.35 * u + 0.65 * rEase
            let r = Float(r0 + (rEnd - r0) * rBlend)
            let theta = theta0 + totalSweep * pow(u, 0.92)
            let y = Float(sin(u * Double.pi)) * inclinationAmp * Float(0.45 + 0.55 * reachFrac)
            samples.append(SolarSystemEphemeris.eclipticPosition(orbitRadius: r, longitudeRad: theta, yOffset: y))
        }
        return samples
    }
}
