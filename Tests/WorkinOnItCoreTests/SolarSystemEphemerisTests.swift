import XCTest
import simd
@testable import WorkinOnItCore

final class SolarSystemEphemerisTests: XCTestCase {
    func testPlanetarySizeHierarchy() {
        let sunR = SolarSystemLayout.singleDisplay.sunRadius
        let moonR = PlanetOrbitalSpec.spec(for: .moon).visualRadius
        let mercuryR = PlanetOrbitalSpec.spec(for: .mercury).visualRadius
        let marsR = PlanetOrbitalSpec.spec(for: .mars).visualRadius
        let venusR = PlanetOrbitalSpec.spec(for: .venus).visualRadius
        let earthR = PlanetOrbitalSpec.spec(for: .earth).visualRadius
        let neptuneR = PlanetOrbitalSpec.spec(for: .neptune).visualRadius
        let uranusR = PlanetOrbitalSpec.spec(for: .uranus).visualRadius
        let saturnR = PlanetOrbitalSpec.spec(for: .saturn).visualRadius
        let jupiterR = PlanetOrbitalSpec.spec(for: .jupiter).visualRadius

        XCTAssertLessThan(moonR, mercuryR)
        XCTAssertLessThan(mercuryR, marsR)
        XCTAssertLessThan(marsR, venusR)
        XCTAssertLessThan(venusR, earthR)
        XCTAssertLessThan(earthR, neptuneR)
        XCTAssertLessThan(neptuneR, uranusR)
        XCTAssertLessThan(uranusR, saturnR)
        XCTAssertLessThan(saturnR, jupiterR)
        XCTAssertLessThan(jupiterR, sunR)
    }

    func testMonotonicOrbitalRadii() {
        for layout in [SolarSystemLayout.singleDisplay, SolarSystemLayout.multiDisplay] {
            for i in 0..<(PlanetBodyID.planets.count - 1) {
                XCTAssertLessThan(layout.orbitRadii[i], layout.orbitRadii[i + 1])
            }
            let marsR = layout.orbitRadii[PlanetBodyID.mars.rawValue]
            let jupiterR = layout.orbitRadii[PlanetBodyID.jupiter.rawValue]
            let neptuneR = layout.orbitRadii[PlanetBodyID.neptune.rawValue]
            XCTAssertGreaterThan(layout.beltRadius, marsR)
            XCTAssertLessThan(layout.beltRadius, jupiterR)
            XCTAssertGreaterThan(layout.kuiperRadius, neptuneR)
        }
    }

    func testJ2000EphemerisLongitudes() {
        let j2000Date = Date(timeIntervalSince1970: 946728000) // 2000-01-01T12:00:00Z
        let T0 = SolarSystemEphemeris.julianCenturiesJ2000(for: j2000Date)
        XCTAssertEqual(T0, 0.0, accuracy: 1e-6)

        let nowT = SolarSystemEphemeris.julianCenturiesJ2000(for: Date(timeIntervalSince1970: 1796745600)) // 2026-12-08
        for body in PlanetBodyID.allCases {
            let lon0 = SolarSystemEphemeris.heliocentricLongitudeRad(for: body, julianCenturies: T0)
            let lonNow = SolarSystemEphemeris.heliocentricLongitudeRad(for: body, julianCenturies: nowT)
            XCTAssertTrue(lon0.isFinite && lon0 >= 0 && lon0 < Double.pi * 2.0)
            XCTAssertTrue(lonNow.isFinite && lonNow >= 0 && lonNow < Double.pi * 2.0)
        }
    }

    func testOffCenterPerspectiveAndMultiDisplaySeam() {
        let topology = DisplayTopology.fromAppKitFrames([
            RawDisplayFrame(id: "left", x: -1440, y: 0, width: 1440, height: 900, scale: 2),
            RawDisplayFrame(id: "hero", x: 0, y: 0, width: 2560, height: 1440, scale: 2),
        ], preferredHeroDisplayID: "hero")

        let left = topology.items[0]
        let hero = topology.items[1]
        let fovY: Float = 40.0 * .pi / 180.0
        let n: Float = 0.1
        let f: Float = 40.0

        let projHero = HeliosCameraState.offCenterPerspective(screen: hero, topology: topology, fovYRadians: fovY, near: n, far: f)
        let projLeft = HeliosCameraState.offCenterPerspective(screen: left, topology: topology, fovYRadians: fovY, near: n, far: f)

        func project(_ m: simd_float4x4, _ p: SIMD3<Float>) -> SIMD3<Float> {
            let c = m * SIMD4<Float>(p.x, p.y, p.z, 1)
            return SIMD3<Float>(c.x / c.w, c.y / c.w, c.z / c.w)
        }

        // Hero symmetric frustum corners
        let halfH = tan(fovY * 0.5)
        let heroAspect = Float(hero.width / hero.height)
        let rHero = heroAspect * halfH
        let lHero = -rHero
        let ndcLB = project(projHero, SIMD3<Float>(lHero * n, -halfH * n, -n))
        let ndcRT = project(projHero, SIMD3<Float>(rHero * n, halfH * n, -n))
        let ndcFar = project(projHero, SIMD3<Float>(0, 0, -f))

        XCTAssertEqual(ndcLB.x, -1, accuracy: 1e-4)
        XCTAssertEqual(ndcLB.y, -1, accuracy: 1e-4)
        XCTAssertEqual(ndcLB.z, 0, accuracy: 1e-4)
        XCTAssertEqual(ndcRT.x, 1, accuracy: 1e-4)
        XCTAssertEqual(ndcRT.y, 1, accuracy: 1e-4)
        XCTAssertEqual(ndcRT.z, 0, accuracy: 1e-4)
        XCTAssertEqual(ndcFar.z, 1, accuracy: 1e-4)

        // World point on the physical boundary between left and hero screens must project to
        // right edge (+1) of left display AND left edge (-1) of hero display, AND land at the
        // exact same unified virtual-desktop Y pixel despite differing display heights (900 vs 1440).
        let seamX = lHero * 2.0
        let seamWorld = SIMD3<Float>(seamX, 0.2, -2.0)
        let seamOnLeft = project(projLeft, seamWorld)
        let seamOnHero = project(projHero, seamWorld)
        XCTAssertEqual(seamOnLeft.x, 1.0, accuracy: 1e-4)
        XCTAssertEqual(seamOnHero.x, -1.0, accuracy: 1e-4)
        let leftDesktopY = Float(left.y) + (0.5 - 0.5 * seamOnLeft.y) * Float(left.height)
        let heroDesktopY = Float(hero.y) + (0.5 - 0.5 * seamOnHero.y) * Float(hero.height)
        XCTAssertEqual(leftDesktopY, heroDesktopY, accuracy: 1e-3)
    }

    func testCameraStateClampingAndAutoRotate() {
        let clamped = HeliosCameraState(zoom: 10.0, yawDeg: 270.0, pitchDeg: 1.0)
        XCTAssertEqual(clamped.zoom, HeliosCameraState.maxZoom, accuracy: 1e-6)
        XCTAssertEqual(clamped.yawDeg, -90.0, accuracy: 1e-6)
        XCTAssertEqual(clamped.pitchDeg, HeliosCameraState.minPitchDeg, accuracy: 1e-6)

        var cam = HeliosCameraState.default
        cam.setAutoRotate(true, now: 100.0)
        let e0 = cam.effective(at: 100.0)
        let e10 = cam.effective(at: 110.0)
        XCTAssertEqual(Double(e10.yawDeg - e0.yawDeg), HeliosCameraState.autoYawDegPerSec * 10.0, accuracy: 1e-3)
    }

    func testClosedLoopC0AndC1Continuity() {
        let states = SolarSystemEphemeris.planetStates(at: Date(timeIntervalSince1970: 1796745600), animTime: 10.0, isMultiDisplay: false)
        let earth = states[PlanetBodyID.earth.rawValue]
        let loop = AgentVesselMath.ClosedLoop(
            homePlanet: earth,
            beltRadius: SolarSystemLayout.singleDisplay.beltRadius,
            beltAngleOffsetRad: 0.38
        )

        let boundaries = [0.0, 0.34, 0.52, 0.84]
        let eps = 1e-5
        for b in boundaries {
            let pMinus = loop.sample(b - eps)
            let pPlus = loop.sample(b + eps)
            XCTAssertLessThan(simd_distance(pMinus, pPlus), 1e-4, "C0 continuity failed at \(b)")

            let dMinus = (loop.sample(b - eps) - loop.sample(b - 2 * eps)) / Float(eps)
            let dPlus = (loop.sample(b + 2 * eps) - loop.sample(b + eps)) / Float(eps)
            XCTAssertLessThan(simd_distance(dMinus, dPlus), 0.05, "C1 continuity failed at \(b)")
        }
    }

    func testVoyageFlightPathStrictlyMonotonicWithDistance() {
        let states = SolarSystemEphemeris.planetStates(
            at: Date(timeIntervalSince1970: 1796745600),
            animTime: 25.0,
            isMultiDisplay: false
        )
        let earth = states[PlanetBodyID.earth.rawValue]
        let layout = SolarSystemLayout.singleDisplay

        // Exact user-reported pair: OMP (6,074 km) vs Codex (276,708 km)
        let ompPath = VoyageTrajectoryMath.sampleFlightPath(
            tool: .omp,
            distanceMeters: 6_074_000,
            earth: earth,
            layout: layout,
            sampleCount: 40
        )
        let codexPath = VoyageTrajectoryMath.sampleFlightPath(
            tool: .codex,
            distanceMeters: 276_708_000,
            earth: earth,
            layout: layout,
            sampleCount: 40
        )

        func arcLength(_ pts: [SIMD3<Float>]) -> Float {
            zip(pts, pts.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
        }
        func helioRadius(_ p: SIMD3<Float>) -> Float {
            hypot(p.x, p.z)
        }

        XCTAssertGreaterThan(
            arcLength(codexPath),
            arcLength(ompPath),
            "Codex (276,708 km) must have strictly longer rendered trajectory than OMP (6,074 km)"
        )
        XCTAssertGreaterThan(
            helioRadius(codexPath.last!),
            helioRadius(ompPath.last!),
            "Codex (276,708 km) must reach strictly greater heliocentric radius than OMP (6,074 km)"
        )
    }

    func testStandbyVesselsRenderedForLiveIdleProcesses() {
        let now = Date(timeIntervalSince1970: 1796745600)
        let states = SolarSystemEphemeris.planetStates(at: now, animTime: 10.0, isMultiDisplay: false)

        // Two live processes with NO active sessions:
        // - antigravity has 0 prior voyage distance (docking standby loop)
        // - codex has 50,000 km prior voyage distance (standby voyage arc)
        let voyage = VoyageSnapshot(
            ships: [
                VoyageShipSnapshot(
                    tool: .codex,
                    totalTokens: 50_000_000,
                    lastBurnAt: now
                )
            ]
        )
        let snapshot = AgentStatusSnapshot.empty(
            revision: 1,
            at: now,
            sources: CollectorSourcesStatus(hasConfiguredSource: true, items: []),
            voyage: voyage,
            liveProcessTools: [.antigravity, .codex]
        )

        let vessels = AgentVesselMath.activeVessels(
            snapshot: snapshot,
            planets: states,
            layout: .singleDisplay,
            wallSec: 10.0
        )

        XCTAssertEqual(vessels.count, 2)
        let byTool = Dictionary(uniqueKeysWithValues: vessels.map { ($0.tool, $0) })
        XCTAssertEqual(byTool[.antigravity]?.state, .idle)
        XCTAssertEqual(byTool[.antigravity]?.distanceMeters, 0)
        XCTAssertEqual(byTool[.codex]?.state, .idle)
        XCTAssertEqual(byTool[.codex]?.distanceMeters, 50_000_000)
        XCTAssertGreaterThan(byTool[.codex]?.loopSamples.count ?? 0, 2)
    }

    func testZeroDistanceVesselsDockInLowEarthOrbitNotAsteroidBelt() {
        let now = Date(timeIntervalSince1970: 1796745600)
        let states = SolarSystemEphemeris.planetStates(at: now, animTime: 10.0, isMultiDisplay: false)
        let earth = states[PlanetBodyID.earth.rawValue]

        let claudeSession = AgentSessionSnapshot(
            id: "claude-active-0m",
            tool: .claude,
            surface: .cli,
            displayName: "Claude",
            state: .working,
            activity: .toolUse,
            toolCategory: .shell,
            projectLabel: nil,
            subagentCount: 0,
            startedAt: now.addingTimeInterval(-30),
            stateChangedAt: now,
            updatedAt: now,
            expiresAt: nil,
            signalOrigin: .passive
        )
        let voyage = VoyageSnapshot(
            ships: [
                VoyageShipSnapshot(
                    tool: .codex,
                    totalTokens: 791_526_085,
                    lastBurnAt: now
                )
            ]
        )
        let snapshot = AgentStatusSnapshot(
            revision: 2,
            updatedAt: now,
            privacyLevel: .strict,
            summary: StatusSummary(
                overallState: .working,
                needsAttention: false,
                intensity: 0.6,
                activeCount: 1,
                counts: StateCounts(working: 1, waiting: 0, completed: 0, error: 0, idle: 0),
                activeTools: [.claude]
            ),
            sources: CollectorSourcesStatus(hasConfiguredSource: true, items: []),
            sessions: [claudeSession],
            voyage: voyage,
            liveProcessTools: [.opencode, .codex]
        )

        let vessels = AgentVesselMath.activeVessels(
            snapshot: snapshot,
            planets: states,
            layout: .singleDisplay,
            wallSec: 10.0,
            highlightedTool: .gemini
        )
        let byTool = Dictionary(uniqueKeysWithValues: vessels.map { ($0.tool, $0) })

        for zeroTool in [AgentToolKind.claude, .opencode, .gemini] {
            guard let vessel = byTool[zeroTool] else {
                XCTFail("Expected 0 m vessel for \(zeroTool)")
                continue
            }
            XCTAssertEqual(vessel.distanceMeters, 0)
            XCTAssertLessThan(simd_length(vessel.position - earth.position), 0.09)
            XCTAssertFalse(vessel.loopSamples.isEmpty)
            for sample in vessel.loopSamples {
                XCTAssertLessThan(simd_length(sample - earth.position), 0.09)
            }
        }

        let codex = byTool[.codex]
        XCTAssertNotNil(codex)
        XCTAssertEqual(codex?.distanceMeters, 791_526_085)
        if let codexPos = codex?.position, let claudePos = byTool[.claude]?.position {
            XCTAssertGreaterThan(
                simd_length(codexPos - earth.position),
                simd_length(claudePos - earth.position)
            )
        }
    }
}
