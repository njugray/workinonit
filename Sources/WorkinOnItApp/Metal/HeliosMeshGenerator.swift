import Foundation
import Metal
import simd

/// 32-byte tightly packed vertex matching `MeshVertexIn` attributes (0: float3 pos, 1: float3 normal, 2: float2 uv).
struct MeshVertex {
    var px: Float
    var py: Float
    var pz: Float
    var nx: Float
    var ny: Float
    var nz: Float
    var u: Float
    var v: Float

    static func makeVertexDescriptor() -> MTLVertexDescriptor {
        let descriptor = MTLVertexDescriptor()
        descriptor.attributes[0].format = .float3
        descriptor.attributes[0].offset = 0
        descriptor.attributes[0].bufferIndex = 0

        descriptor.attributes[1].format = .float3
        descriptor.attributes[1].offset = 12
        descriptor.attributes[1].bufferIndex = 0

        descriptor.attributes[2].format = .float2
        descriptor.attributes[2].offset = 24
        descriptor.attributes[2].bufferIndex = 0

        descriptor.layouts[0].stride = MemoryLayout<MeshVertex>.stride
        descriptor.layouts[0].stepFunction = .perVertex
        descriptor.layouts[0].stepRate = 1
        return descriptor
    }
}

struct StarInstance {
    var dirAndRadius: SIMD4<Float>
    var colorAndPhase: SIMD4<Float>
}

struct AsteroidInstance {
    var orbitAndY: SIMD4<Float>
    var scaleAndSpin: SIMD4<Float>
    var spinAxisAndPhase: SIMD4<Float>
    var albedoAndKind: SIMD4<Float>
}

struct SegmentInstance {
    var startAndWidth: SIMD4<Float>
    var endAndMode: SIMD4<Float>
    var colorAndAlpha: SIMD4<Float>
}

struct VesselInstance {
    var posAndSize: SIMD4<Float>
    var colorAndPulse: SIMD4<Float>
}

struct HeliosIndexedMesh {
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let indexCount: Int
    let indexType: MTLIndexType
}

enum HeliosMeshGenerator {
    /// Deterministic SplitMix64 + float helper so starfields and asteroid belts match across all displays & launches.
    private struct DeterministicRNG {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed
        }

        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }

        mutating func nextFloat() -> Float {
            Float(nextUInt64() >> 40) / Float(1 << 24)
        }

        mutating func nextRange(_ low: Float, _ high: Float) -> Float {
            low + (high - low) * nextFloat()
        }

        mutating func nextGaussian() -> Float {
            let u1 = max(1e-6, nextFloat())
            let u2 = nextFloat()
            return sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * u2)
        }
    }

    static func makeUVSphere(device: MTLDevice, stacks: Int = 64, slices: Int = 128) -> HeliosIndexedMesh? {
        var vertices: [MeshVertex] = []
        vertices.reserveCapacity((stacks + 1) * (slices + 1))

        for i in 0...stacks {
            let v = Float(i) / Float(stacks)
            let phi = v * Float.pi
            let ny = cos(phi)
            let sinPhi = sin(phi)

            for j in 0...slices {
                let u = Float(j) / Float(slices)
                let theta = u * 2.0 * Float.pi
                let nx = sinPhi * cos(theta)
                let nz = -sinPhi * sin(theta)
                vertices.append(MeshVertex(
                    px: nx, py: ny, pz: nz,
                    nx: nx, ny: ny, nz: nz,
                    u: u, v: v
                ))
            }
        }

        var indices: [UInt32] = []
        indices.reserveCapacity(stacks * slices * 6)
        let stride = UInt32(slices + 1)

        for i in 0..<stacks {
            for j in 0..<slices {
                let v00 = UInt32(i) * stride + UInt32(j)
                let v10 = v00 + stride
                let v01 = v00 + 1
                let v11 = v10 + 1

                indices.append(v00)
                indices.append(v10)
                indices.append(v01)

                indices.append(v01)
                indices.append(v10)
                indices.append(v11)
            }
        }

        guard let vb = device.makeBuffer(
            bytes: vertices,
            length: MemoryLayout<MeshVertex>.stride * vertices.count,
            options: .storageModeShared
        ),
        let ib = device.makeBuffer(
            bytes: indices,
            length: MemoryLayout<UInt32>.stride * indices.count,
            options: .storageModeShared
        ) else { return nil }

        vb.label = "Helios UV Sphere VB"
        ib.label = "Helios UV Sphere IB"
        return HeliosIndexedMesh(vertexBuffer: vb, indexBuffer: ib, indexCount: indices.count, indexType: .uint32)
    }

    /// Generates an irregular faceted 3D rocky icosahedron (~42 verts / 80 tris) for instanced asteroids.
    static func makeAsteroidMesh(device: MTLDevice) -> HeliosIndexedMesh? {
        let phi: Float = (1.0 + sqrt(5.0)) * 0.5
        var baseVerts: [SIMD3<Float>] = [
            SIMD3(-1,  phi, 0), SIMD3( 1,  phi, 0), SIMD3(-1, -phi, 0), SIMD3( 1, -phi, 0),
            SIMD3( 0, -1,  phi), SIMD3( 0,  1,  phi), SIMD3( 0, -1, -phi), SIMD3( 0,  1, -phi),
            SIMD3( phi, 0, -1), SIMD3( phi, 0,  1), SIMD3(-phi, 0, -1), SIMD3(-phi, 0,  1),
        ].map { simd_normalize($0) }

        var faces: [(Int, Int, Int)] = [
            (0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11),
            (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
            (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9),
            (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1),
        ]

        // 1 level midpoint subdivision -> 42 vertices, 80 faces
        var midpointCache: [UInt64: Int] = [:]
        func midpoint(_ a: Int, _ b: Int) -> Int {
            let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let existing = midpointCache[key] { return existing }
            let idx = baseVerts.count
            baseVerts.append(simd_normalize(baseVerts[a] + baseVerts[b]))
            midpointCache[key] = idx
            return idx
        }

        var subFaces: [(Int, Int, Int)] = []
        subFaces.reserveCapacity(80)
        for (a, b, c) in faces {
            let ab = midpoint(a, b)
            let bc = midpoint(b, c)
            let ca = midpoint(c, a)
            subFaces.append((a, ab, ca))
            subFaces.append((b, bc, ab))
            subFaces.append((c, ca, bc))
            subFaces.append((ab, bc, ca))
        }
        faces = subFaces

        // Deterministic multi-lobe rocky displacement
        let displaced: [SIMD3<Float>] = baseVerts.map { p in
            let ridge1 = sin(p.x * 3.1 + 0.4) * cos(p.y * 2.7 - 0.3) * 0.22
            let ridge2 = sin(p.z * 4.3 + p.x * 2.1) * 0.14
            let crag = cos(p.y * 5.2 - p.z * 3.4) * 0.09
            let r = clamp(1.0 + ridge1 + ridge2 + crag, 0.62, 1.38)
            return p * r
        }

        // Accumulate area-weighted normals for crisp yet coherent rocky shading
        var normals = [SIMD3<Float>](repeating: .zero, count: displaced.count)
        var indices: [UInt16] = []
        indices.reserveCapacity(faces.count * 3)
        for (a, b, c) in faces {
            let fn = simd_cross(displaced[b] - displaced[a], displaced[c] - displaced[a])
            normals[a] += fn
            normals[b] += fn
            normals[c] += fn
            indices.append(UInt16(a))
            indices.append(UInt16(b))
            indices.append(UInt16(c))
        }

        let vertices: [MeshVertex] = zip(displaced, normals).map { p, n in
            let unitN = simd_length_squared(n) > 1e-8 ? simd_normalize(n) : simd_normalize(p)
            return MeshVertex(px: p.x, py: p.y, pz: p.z, nx: unitN.x, ny: unitN.y, nz: unitN.z, u: 0, v: 0)
        }

        guard let vb = device.makeBuffer(
            bytes: vertices,
            length: MemoryLayout<MeshVertex>.stride * vertices.count,
            options: .storageModeShared
        ),
        let ib = device.makeBuffer(
            bytes: indices,
            length: MemoryLayout<UInt16>.stride * indices.count,
            options: .storageModeShared
        ) else { return nil }

        vb.label = "Helios Asteroid VB"
        ib.label = "Helios Asteroid IB"
        return HeliosIndexedMesh(vertexBuffer: vb, indexBuffer: ib, indexCount: indices.count, indexType: .uint16)
    }

    /// Flat equatorial annulus in XZ plane (`y = 0`) with U mapped radially `[0, 1]` from `innerRadius` to `outerRadius`.
    static func makeAnnulusMesh(
        device: MTLDevice,
        innerRadius: Float,
        outerRadius: Float,
        segments: Int = 180
    ) -> HeliosIndexedMesh? {
        var vertices: [MeshVertex] = []
        vertices.reserveCapacity((segments + 1) * 2)

        for i in 0...segments {
            let t = Float(i) / Float(segments)
            let angle = t * 2.0 * Float.pi
            let ca = cos(angle)
            let sa = -sin(angle)

            vertices.append(MeshVertex(
                px: ca * innerRadius, py: 0, pz: sa * innerRadius,
                nx: 0, ny: 1, nz: 0,
                u: 0.0, v: t
            ))
            vertices.append(MeshVertex(
                px: ca * outerRadius, py: 0, pz: sa * outerRadius,
                nx: 0, ny: 1, nz: 0,
                u: 1.0, v: t
            ))
        }

        var indices: [UInt16] = []
        indices.reserveCapacity(segments * 6)
        for i in 0..<segments {
            let i0 = UInt16(i * 2)
            let o0 = i0 + 1
            let i1 = i0 + 2
            let o1 = i0 + 3

            indices.append(i0)
            indices.append(o0)
            indices.append(o1)

            indices.append(i0)
            indices.append(o1)
            indices.append(i1)
        }

        guard let vb = device.makeBuffer(
            bytes: vertices,
            length: MemoryLayout<MeshVertex>.stride * vertices.count,
            options: .storageModeShared
        ),
        let ib = device.makeBuffer(
            bytes: indices,
            length: MemoryLayout<UInt16>.stride * indices.count,
            options: .storageModeShared
        ) else { return nil }

        return HeliosIndexedMesh(vertexBuffer: vb, indexBuffer: ib, indexCount: indices.count, indexType: .uint16)
    }

    static func makeStarInstances(device: MTLDevice, count: Int = 14_000) -> (buffer: MTLBuffer, count: Int)? {
        var rng = DeterministicRNG(seed: 0x48454C494F535F53)
        var stars: [StarInstance] = []
        stars.reserveCapacity(count)

        let galPole = simd_normalize(SIMD3<Float>(0.42, 0.86, 0.28))

        for _ in 0..<count {
            var dir: SIMD3<Float>
            // 38% of stars softly concentrated toward the galactic plane for natural deep-space density across all monitors
            if rng.nextFloat() < 0.38 {
                let lon = rng.nextRange(0, 2.0 * .pi)
                let lat = clamp(rng.nextGaussian() * 0.18, -1.2, 1.2)
                let base = SIMD3<Float>(cos(lon) * cos(lat), sin(lat), sin(lon) * cos(lat))
                let tangentU = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), galPole))
                let tangentV = simd_cross(galPole, tangentU)
                dir = simd_normalize(tangentU * base.x + galPole * base.y + tangentV * base.z)
            } else {
                let z = rng.nextRange(-1.0, 1.0)
                let phi = rng.nextRange(0, 2.0 * .pi)
                let r = sqrt(max(0.0, 1.0 - z * z))
                dir = SIMD3<Float>(r * cos(phi), z, r * sin(phi))
            }

            let magRand = rng.nextFloat()
            let magPower = powf(magRand, 6.2) // Vast majority razor-fine pinpoints, rare jewel-like bright stars
            let radiusPt = 0.42 + magPower * 1.68
            let radiance = 0.022 + powf(magRand, 4.6) * 0.18 + magPower * 1.65

            // Blackbody tint spectrum (O/B blue-white -> A white -> G yellow-white -> K amber -> M soft rose)
            let tempT = rng.nextFloat()
            let tint: SIMD3<Float>
            if tempT < 0.22 {
                tint = SIMD3<Float>(0.74, 0.86, 1.00)
            } else if tempT < 0.58 {
                tint = SIMD3<Float>(0.95, 0.97, 1.00)
            } else if tempT < 0.84 {
                tint = SIMD3<Float>(1.00, 0.93, 0.80)
            } else {
                tint = SIMD3<Float>(1.00, 0.78, 0.58)
            }

            stars.append(StarInstance(
                dirAndRadius: SIMD4<Float>(dir.x, dir.y, dir.z, radiusPt),
                colorAndPhase: SIMD4<Float>(tint.x * radiance, tint.y * radiance, tint.z * radiance, rng.nextRange(0, 62.83))
            ))
        }

        guard let buffer = device.makeBuffer(
            bytes: stars,
            length: MemoryLayout<StarInstance>.stride * stars.count,
            options: .storageModeShared
        ) else { return nil }
        buffer.label = "Helios 14k Starfield"
        return (buffer, stars.count)
    }

    static func makeBeltInstances(
        device: MTLDevice,
        beltRadius: Float,
        beltWidth: Float,
        kuiperRadius: Float,
        kuiperWidth: Float,
        mainCount: Int = 3_600,
        kuiperCount: Int = 2_200
    ) -> (buffer: MTLBuffer, count: Int)? {
        var rng = DeterministicRNG(seed: 0x41535445524F4944)
        let total = mainCount + kuiperCount
        var instances: [AsteroidInstance] = []
        instances.reserveCapacity(total)

        func makeAxis() -> SIMD3<Float> {
            let x = rng.nextGaussian()
            let y = rng.nextGaussian()
            let z = rng.nextGaussian()
            let v = SIMD3<Float>(x, y, z)
            return simd_length_squared(v) > 1e-6 ? simd_normalize(v) : SIMD3<Float>(0, 1, 0)
        }

        for i in 0..<total {
            let isKuiper = i >= mainCount
            let centerR = isKuiper ? kuiperRadius : beltRadius
            let halfW = isKuiper ? kuiperWidth : beltWidth
            let gaussR = clamp(rng.nextGaussian() * (halfW * 0.52), -halfW * 1.85, halfW * 1.85)
            let orbitR = max(0.32, centerR + gaussR)
            let baseAngle = rng.nextRange(0, 2.0 * .pi)
            let ySpread: Float = isKuiper ? 0.044 : 0.018
            let yOffset = clamp(rng.nextGaussian() * ySpread, -ySpread * 2.5, ySpread * 2.5)
            let orbitSpeed = (isKuiper ? 0.0014 : 0.0038) * (centerR / max(orbitR, 0.2))

            let sizePower = powf(rng.nextFloat(), 3.0)
            let baseSize: Float = isKuiper
                ? (0.0013 + sizePower * 0.0042)
                : (0.00095 + sizePower * 0.0031)
            let sx = baseSize * rng.nextRange(0.72, 1.35)
            let sy = baseSize * rng.nextRange(0.55, 1.18)
            let sz = baseSize * rng.nextRange(0.68, 1.32)

            let spinAxis = makeAxis()
            let spinSpeed = rng.nextRange(0.18, 0.85) * (rng.nextFloat() < 0.5 ? 1.0 : -1.0)
            let phase = rng.nextRange(0, 2.0 * .pi)

            let shade = rng.nextRange(0.14, 0.34)
            let albedo: SIMD3<Float> = isKuiper
                ? SIMD3<Float>(0.34, 0.44, 0.60) * (shade * 0.72)
                : SIMD3<Float>(0.58, 0.50, 0.42) * shade

            instances.append(AsteroidInstance(
                orbitAndY: SIMD4<Float>(orbitR, baseAngle, yOffset, orbitSpeed),
                scaleAndSpin: SIMD4<Float>(sx, sy, sz, spinSpeed),
                spinAxisAndPhase: SIMD4<Float>(spinAxis.x, spinAxis.y, spinAxis.z, phase),
                albedoAndKind: SIMD4<Float>(albedo.x, albedo.y, albedo.z, isKuiper ? 1.0 : 0.0)
            ))
        }

        guard let buffer = device.makeBuffer(
            bytes: instances,
            length: MemoryLayout<AsteroidInstance>.stride * instances.count,
            options: .storageModeShared
        ) else { return nil }
        buffer.label = "Helios 30k 3D Asteroids"
        return (buffer, instances.count)
    }

    private static func clamp(_ x: Float, _ low: Float, _ high: Float) -> Float {
        min(high, max(low, x))
    }
}
