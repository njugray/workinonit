import AppKit
import Foundation
import Metal
import MetalKit
import os
import QuartzCore
import simd
import WorkinOnItCore

struct FrameUniforms {
    var viewProj: simd_float4x4
    var invViewProj: simd_float4x4
    var cameraPosTime: SIMD4<Float>
    var cameraRightFov: SIMD4<Float>
    var cameraUpAspect: SIMD4<Float>
    var cameraForwardSun: SIMD4<Float>
    var viewportInfo: SIMD4<Float>
    var projScale: SIMD4<Float>
    var atmosphereParams: SIMD4<Float>
    var toneParams: SIMD4<Float>
}

struct PlanetUniforms {
    var modelMatrix: simd_float4x4
    var normalMatrix: simd_float4x4
    var centerAndRadius: SIMD4<Float>
    var tintAndID: SIMD4<Float>
    var atmosphereAndStrength: SIMD4<Float>
    var surfaceParams: SIMD4<Float>
    var saturnCenterAndRadius: SIMD4<Float>
    var saturnRingNormal: SIMD4<Float>
    var saturnRingRadii: SIMD4<Float>
}

struct BloomUniforms {
    var texelAndParams: SIMD4<Float>
}

struct HeadlineUniforms {
    var rectNDC: SIMD4<Float>
    var sunUvAndGlyphV: SIMD4<Float>
    var params: SIMD4<Float>
}

/// Strictly nonisolated triple-buffering frame slot counter.
/// Keeping `addCompletedHandler` registration outside any `@MainActor` context ensures
/// Swift 6 never injects a MainActor queue assertion into Metal's completion queue.
private final class HeliosFrameSlotGate: Sendable {
    private let inflightLock = OSAllocatedUnfairLock(initialState: 0)
    private let limit: Int

    init(limit: Int) {
        self.limit = limit
    }

    func tryAcquire() -> Bool {
        inflightLock.withLock { count in
            guard count < limit else { return false }
            count += 1
            return true
        }
    }

    func release() {
        inflightLock.withLock { count in
            count = max(0, count - 1)
        }
    }

    func attachRelease(to commandBuffer: MTLCommandBuffer) {
        commandBuffer.addCompletedHandler { [self] _ in
            self.release()
        }
    }
}

/// Per-display offscreen HDR render targets & triple-buffered dynamic instance buffers.
/// Accessed exclusively from the owning display's serial background render queue.
final class HeliosViewRenderTargets {
    /// 32-bit packed HDR float (4 B/px vs 8 B/px for rgba16Float) halves offscreen VRAM & bandwidth.
    static let hdrPixelFormat: MTLPixelFormat = .rg11b10Float
    /// 4-level bloom pyramid starting at 1/4 resolution (1/4, 1/8, 1/16, 1/32) cuts bloom fillrate & VRAM by 75%.
    static let bloomMipCount = 4
    static let maxInflightFrames = 3
    static let maxSegments = 6144
    static let maxVessels = 32

    private(set) var width: Int = 0
    private(set) var height: Int = 0
    private(set) var sampleCount: Int = 1

    var msaaColor: MTLTexture?
    var msaaDepth: MTLTexture?
    var sceneHDR: MTLTexture?
    var bloomMips: [MTLTexture] = []

    private let slotGate = HeliosFrameSlotGate(limit: HeliosViewRenderTargets.maxInflightFrames)
    private var ringIndex = 0
    let segmentBuffers: [MTLBuffer]
    let vesselBuffers: [MTLBuffer]

    init?(device: MTLDevice) {
        var segs: [MTLBuffer] = []
        var ves: [MTLBuffer] = []
        for i in 0..<Self.maxInflightFrames {
            guard let sb = device.makeBuffer(
                length: MemoryLayout<SegmentInstance>.stride * Self.maxSegments,
                options: .storageModeShared
            ),
            let vb = device.makeBuffer(
                length: MemoryLayout<VesselInstance>.stride * Self.maxVessels,
                options: .storageModeShared
            ) else { return nil }
            sb.label = "Helios Segments #\(i)"
            vb.label = "Helios Vessels #\(i)"
            segs.append(sb)
            ves.append(vb)
        }
        self.segmentBuffers = segs
        self.vesselBuffers = ves
    }

    func tryAcquireFrameSlot() -> Bool {
        slotGate.tryAcquire()
    }

    func releaseFrameSlot() {
        slotGate.release()
    }

    func attachFrameCompletion(to commandBuffer: MTLCommandBuffer) {
        slotGate.attachRelease(to: commandBuffer)
    }

    func nextFrameBuffers() -> (segmentBuffer: MTLBuffer, vesselBuffer: MTLBuffer) {
        let idx = ringIndex
        ringIndex = (ringIndex + 1) % Self.maxInflightFrames
        return (segmentBuffers[idx], vesselBuffers[idx])
    }

    /// Adaptive internal HDR resolution for UHD/Retina displays (>2560px) while Pass 5 composite
    /// and Hero headline typography remain at 100% native drawable resolution.
    static func resolvedRenderDimensions(
        drawableWidth: Int,
        drawableHeight: Int,
        isHero: Bool,
        isMultiDisplay: Bool
    ) -> (width: Int, height: Int) {
        let maxDim = max(drawableWidth, drawableHeight)
        let scale: Double
        if maxDim > 2560 {
            scale = isHero ? 0.85 : (isMultiDisplay ? 0.75 : 0.85)
        } else {
            scale = 1.0
        }
        var w = max(16, Int((Double(drawableWidth) * scale).rounded()))
        var h = max(16, Int((Double(drawableHeight) * scale).rounded()))
        let hardCap = 4096
        if w > hardCap || h > hardCap {
            let capScale = Double(hardCap) / Double(max(w, h))
            w = max(16, Int((Double(w) * capScale).rounded()))
            h = max(16, Int((Double(h) * capScale).rounded()))
        }
        w = max(16, w & ~1)
        h = max(16, h & ~1)
        return (w, h)
    }

    func ensureSize(device: MTLDevice, width: Int, height: Int, sampleCount: Int) -> Bool {
        let w = max(16, width)
        let h = max(16, height)
        if w == self.width, h == self.height, sampleCount == self.sampleCount, sceneHDR != nil {
            return true
        }

        let isAppleSilicon = device.supportsFamily(.apple1)
        let depthStorage: MTLStorageMode = isAppleSilicon ? .memoryless : .private

        // Scene resolved HDR target (1x, .rg11b10Float)
        let hdrDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.hdrPixelFormat,
            width: w,
            height: h,
            mipmapped: false
        )
        hdrDesc.usage = [.renderTarget, .shaderRead]
        hdrDesc.storageMode = .private
        guard let hdrTex = device.makeTexture(descriptor: hdrDesc) else { return false }
        hdrTex.label = "Helios Scene HDR"

        var msaaTex: MTLTexture?
        if sampleCount > 1 {
            let msaaDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: Self.hdrPixelFormat,
                width: w,
                height: h,
                mipmapped: false
            )
            msaaDesc.textureType = .type2DMultisample
            msaaDesc.sampleCount = sampleCount
            msaaDesc.usage = .renderTarget
            msaaDesc.storageMode = depthStorage
            msaaTex = device.makeTexture(descriptor: msaaDesc)
            msaaTex?.label = "Helios MSAA Color"
            if msaaTex == nil { return false }
        }

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: w,
            height: h,
            mipmapped: false
        )
        depthDesc.textureType = sampleCount > 1 ? .type2DMultisample : .type2D
        depthDesc.sampleCount = sampleCount
        depthDesc.usage = .renderTarget
        depthDesc.storageMode = depthStorage
        guard let depthTex = device.makeTexture(descriptor: depthDesc) else { return false }
        depthTex.label = "Helios MSAA Depth"

        // Bloom pyramid starting at 1/4 resolution: (w/4, w/8, w/16, w/32)
        var mips: [MTLTexture] = []
        mips.reserveCapacity(Self.bloomMipCount)
        var mw = max(1, w / 4)
        var mh = max(1, h / 4)
        for level in 0..<Self.bloomMipCount {
            if level > 0 {
                mw = max(1, mw / 2)
                mh = max(1, mh / 2)
            }
            let bDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: Self.hdrPixelFormat,
                width: mw,
                height: mh,
                mipmapped: false
            )
            bDesc.usage = [.renderTarget, .shaderRead]
            bDesc.storageMode = .private
            guard let mTex = device.makeTexture(descriptor: bDesc) else { return false }
            mTex.label = "Helios Bloom Mip \(level)"
            mips.append(mTex)
        }

        self.width = w
        self.height = h
        self.sampleCount = sampleCount
        self.msaaColor = msaaTex
        self.msaaDepth = depthTex
        self.sceneHDR = hdrTex
        self.bloomMips = mips
        return true
    }

    func releaseTargets() {
        msaaColor = nil
        msaaDepth = nil
        sceneHDR = nil
        bloomMips.removeAll()
        width = 0
        height = 0
    }
}

/// Projected 2D Hero-screen label descriptor for one active Agent vessel (pure value-type Sendable).
struct HeroAgentLabel: Sendable {
    let tool: AgentToolKind
    let label: String
    let point: CGPoint
    let srgbRed: CGFloat
    let srgbGreen: CGFloat
    let srgbBlue: CGFloat
    let state: AgentSessionState
    let distanceMeters: UInt64
    let isHighlighted: Bool
    let isDimmed: Bool

    var srgbColor: NSColor {
        NSColor(srgbRed: srgbRed, green: srgbGreen, blue: srgbBlue, alpha: 1.0)
    }
}

/// Complete 2D projection frame returned to the Hero overlay view (vessels + Sun screen anchor).
struct HeroOverlayFrame: Sendable {
    let labels: [HeroAgentLabel]
    let sunScreenPoint: CGPoint?
}

/// Thread-safe, non-MainActor Metal rendering context shared across all per-display render queues.
/// Immutable GPU pipelines, meshes, and textures are read concurrently with zero MainActor stalls;
/// dynamic simulation & per-frame ephemeris caching are coordinated via a lightweight unfair lock.
final class HeliosGPUContext: @unchecked Sendable {
    private struct SharedSimState {
        var cameraState: HeliosCameraState
        var snapshot: AgentStatusSnapshot = .empty()
        var snapshotSequence: UInt64 = 0
        var highlightedTool: AgentToolKind?
        var showHeadline: Bool = true
        var headlineAtlas: HeliosHeadlineAtlas?

        var smoothedIntensity: Float = 0.24
        var smoothedZoom: Float
        var smoothedYawDeg: Float
        var smoothedPitchDeg: Float
        var lastSimUpdateUptime: TimeInterval = 0

        // Per-frame ephemeris & vessel cache shared across all displays firing within the same tick
        var cachedSimUptime: TimeInterval = -1
        var cachedIsMulti: Bool = false
        var cachedSnapshotSequence: UInt64 = 0
        var cachedHighlightedTool: AgentToolKind?
        var cachedPlanets: [PlanetRenderState] = []
        var cachedVessels: [AgentVesselPose] = []
    }

    private struct ResolvedFrameSim {
        let animTime: Double
        let smoothedIntensity: Float
        let smoothedZoom: Float
        let smoothedYawDeg: Float
        let smoothedPitchDeg: Float
        let autoRotate: Bool
        let showHeadline: Bool
        let headlineAtlas: HeliosHeadlineAtlas?
        let planets: [PlanetRenderState]
        let vessels: [AgentVesselPose]
    }

    private struct ScenePipelineSet {
        var skyboxPSO: MTLRenderPipelineState?
        var starPSO: MTLRenderPipelineState?
        var dustBeltPSO: MTLRenderPipelineState?
        var asteroidPSO: MTLRenderPipelineState?
        var sunPSO: MTLRenderPipelineState?
        var coronaPSO: MTLRenderPipelineState?
        var planetPSO: MTLRenderPipelineState?
        var cloudPSO: MTLRenderPipelineState?
        var atmospherePSO: MTLRenderPipelineState?
        var saturnRingPSO: MTLRenderPipelineState?
        var segmentPSO: MTLRenderPipelineState?
        var vesselPSO: MTLRenderPipelineState?
    }

    let device: MTLDevice
    let heroSampleCount: Int
    let sideSampleCount: Int
    private(set) var isOperational: Bool = false

    private let simLock: OSAllocatedUnfairLock<SharedSimState>
    private let launchMonotonicTime: TimeInterval = ProcessInfo.processInfo.systemUptime

    // Dual MSAA Scene Pipeline Sets (.rg11b10Float HDR): 4x on Hero, 2x on multi-display Side screens
    private var heroScenePipelines = ScenePipelineSet()
    private var sideScenePipelines = ScenePipelineSet()

    // Bloom Pipelines (.rg11b10Float HDR)
    private var bloomPrefilterPSO: MTLRenderPipelineState?
    private var bloomDownsamplePSO: MTLRenderPipelineState?
    private var bloomUpsamplePSO: MTLRenderPipelineState?

    // Final Composite & Headline Pipelines for both EDR (.rgba16Float) and SDR (.bgra8Unorm_srgb) displays
    private var compositeEDRPSO: MTLRenderPipelineState?
    private var compositeSDRPSO: MTLRenderPipelineState?
    private var headlineEDRPSO: MTLRenderPipelineState?
    private var headlineSDRPSO: MTLRenderPipelineState?

    // Depth & Samplers
    private var depthOpaqueState: MTLDepthStencilState?
    private var depthReadOnlyState: MTLDepthStencilState?
    private var depthDisabledState: MTLDepthStencilState?
    private var wrapAnisoSampler: MTLSamplerState?
    private var clampLinearSampler: MTLSamplerState?

    // Static Shared GPU Meshes & Instances
    private var sphereMesh: HeliosIndexedMesh?
    private var asteroidMesh: HeliosIndexedMesh?
    private var saturnRingMesh: HeliosIndexedMesh?
    private var singleBeltMesh: HeliosIndexedMesh?
    private var singleKuiperMesh: HeliosIndexedMesh?
    private var multiBeltMesh: HeliosIndexedMesh?
    private var multiKuiperMesh: HeliosIndexedMesh?

    private var starBuffer: MTLBuffer?
    private var starCount: Int = 0
    private var singleBeltBuffer: MTLBuffer?
    private var singleBeltCount: Int = 0
    private var multiBeltBuffer: MTLBuffer?
    private var multiBeltCount: Int = 0

    // Pre-baked static planetary orbit ring segments (copied per frame instead of recomputing 3,000 trig calls)
    private var singleOrbitSegments: [SegmentInstance] = []
    private var multiOrbitSegments: [SegmentInstance] = []

    // Loaded 2K NASA/SSS Textures
    private var planetAlbedoTextures: [MTLTexture?] = []
    private var sunTexture: MTLTexture?
    private var milkyWayCubeTexture: MTLTexture?
    private var earthNormalTexture: MTLTexture?
    private var earthSpecularTexture: MTLTexture?
    private var earthCloudsTexture: MTLTexture?
    private var saturnRingTexture: MTLTexture?
    private var fallbackWhiteTexture: MTLTexture?
    private var fallbackNormalTexture: MTLTexture?

    init?(
        device: MTLDevice,
        setupQueue: MTLCommandQueue,
        initialCamera: HeliosCameraState,
        initialHeadlineAtlas: HeliosHeadlineAtlas?
    ) {
        self.device = device
        self.heroSampleCount = device.supportsTextureSampleCount(4) ? 4 : 1
        self.sideSampleCount = device.supportsTextureSampleCount(2) ? 2 : 1

        let initEff = initialCamera.effective(at: Date().timeIntervalSince1970)
        self.simLock = OSAllocatedUnfairLock(initialState: SharedSimState(
            cameraState: initialCamera,
            headlineAtlas: initialHeadlineAtlas,
            smoothedZoom: initEff.zoom,
            smoothedYawDeg: initEff.yawDeg,
            smoothedPitchDeg: initEff.pitchDeg
        ))

        guard let library = Self.loadShaderLibrary(device: device) else {
            self.isOperational = false
            return nil
        }

        buildStates(library: library, setupQueue: setupQueue)
        buildSharedGeometry()
        loadTextures()
        singleOrbitSegments = Self.buildStaticOrbitSegments(isMultiDisplay: false)
        multiOrbitSegments = Self.buildStaticOrbitSegments(isMultiDisplay: true)
        self.isOperational = (
            heroScenePipelines.planetPSO != nil
            && sideScenePipelines.planetPSO != nil
            && compositeEDRPSO != nil
            && compositeSDRPSO != nil
            && sphereMesh != nil
        )
    }

    // MARK: - Lock-Protected State Updates (Called from @MainActor HeliosMetalEngine)

    func updateStatus(_ snapshot: AgentStatusSnapshot) {
        simLock.withLock { state in
            state.snapshot = snapshot
            state.snapshotSequence &+= 1
        }
    }

    func setHighlightedAgent(_ tool: AgentToolKind?) {
        simLock.withLock { state in
            state.highlightedTool = tool
        }
    }

    func updateCamera(_ camera: HeliosCameraState) {
        simLock.withLock { state in
            state.cameraState = camera
        }
    }

    func updateHeadline(show: Bool, atlas: HeliosHeadlineAtlas?) {
        simLock.withLock { state in
            state.showHeadline = show
            state.headlineAtlas = atlas
        }
    }

    // MARK: - Per-Display Background Rendering Entry Point (Non-MainActor)

    func renderFrame(
        to metalLayer: CAMetalLayer,
        commandQueue: MTLCommandQueue,
        targets: HeliosViewRenderTargets,
        screen: DisplayGeometry,
        topology: DisplayTopology,
        boundsSize: CGSize,
        drawablePixelSize: CGSize,
        edrHeadroom: Float
    ) -> HeroOverlayFrame? {
        guard isOperational else { return nil }

        let pxW = Int(drawablePixelSize.width)
        let pxH = Int(drawablePixelSize.height)
        guard pxW >= 16, pxH >= 16, boundsSize.width > 1, boundsSize.height > 1 else { return nil }

        let isMulti = topology.count > 1
        let useSideQuality = isMulti && !screen.isHeroDisplay
        let activeSampleCount = useSideQuality ? sideSampleCount : heroSampleCount
        let scenePSO = useSideQuality ? sideScenePipelines : heroScenePipelines

        let renderDims = HeliosViewRenderTargets.resolvedRenderDimensions(
            drawableWidth: pxW,
            drawableHeight: pxH,
            isHero: screen.isHeroDisplay,
            isMultiDisplay: isMulti
        )

        guard targets.ensureSize(
            device: device,
            width: renderDims.width,
            height: renderDims.height,
            sampleCount: activeSampleCount
        ),
              let sceneHDR = targets.sceneHDR,
              let depthTex = targets.msaaDepth,
              targets.bloomMips.count == HeliosViewRenderTargets.bloomMipCount
        else { return nil }

        let targetW = sceneHDR.width
        let targetH = sceneHDR.height

        // Acquire triple-buffered dynamic buffer slot without blocking
        guard targets.tryAcquireFrameSlot() else {
            PerfDiagnosticsBridge.recordSkippedFrame(
                displayID: screen.id,
                isHero: screen.isHeroDisplay,
                pixelWidth: targetW,
                pixelHeight: targetH
            )
            return nil
        }

        // Acquiring nextDrawable() runs strictly on THIS display's dedicated background thread,
        // so one monitor's VSync pacing never stalls @MainActor or any other display.
        guard let drawable = metalLayer.nextDrawable(),
              let commandBuffer = commandQueue.makeCommandBuffer()
        else {
            targets.releaseFrameSlot()
            return nil
        }
        commandBuffer.label = "Helios Frame (\(screen.id))"
        targets.attachFrameCompletion(to: commandBuffer)

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let nowWall = Date().timeIntervalSince1970
        let layout = isMulti ? SolarSystemLayout.multiDisplay : SolarSystemLayout.singleDisplay

        let sim = resolveSimulation(nowUptime: nowUptime, nowWall: nowWall, isMulti: isMulti, layout: layout)
        let animTime = sim.animTime
        let planets = sim.planets
        let vessels = sim.vessels

        // Camera Eye, View Matrix, and Off-Center Multi-Display Projection Matrix
        let camYawRad = sim.smoothedYawDeg * .pi / 180.0
        let camPitchRad = sim.smoothedPitchDeg * .pi / 180.0
        let camDist = max(0.8, layout.baseCameraDistance / max(sim.smoothedZoom, 0.25))
        let cosP = cos(camPitchRad)
        let sinP = sin(camPitchRad)
        let eye = SIMD3<Float>(
            sin(camYawRad) * cosP * camDist,
            sinP * camDist,
            cos(camYawRad) * cosP * camDist
        )
        let viewMat = HeliosCameraState.lookAt(eye: eye, target: .zero)
        let fovY: Float = 40.0 * .pi / 180.0
        let nearZ: Float = 0.08
        let farZ: Float = 45.0

        // Adapt preview aspect cleanly if rendered inside a non-fullscreen preview window
        let isPreviewOverride = abs(Double(boundsSize.width) - screen.width) > 2.0
            || abs(Double(boundsSize.height) - screen.height) > 2.0
        let previewAspect: Float? = (isPreviewOverride && boundsSize.height > 1)
            ? Float(boundsSize.width / boundsSize.height)
            : nil

        let projMat = HeliosCameraState.offCenterPerspective(
            screen: screen,
            topology: topology,
            fovYRadians: fovY,
            near: nearZ,
            far: farZ,
            viewportAspect: previewAspect
        )
        let viewProj = projMat * viewMat
        let invViewProj = simd_inverse(viewProj)

        let forward = simd_normalize(-eye)
        let right = simd_normalize(simd_cross(forward, SIMD3<Float>(0, 1, 0)))
        let up = simd_cross(right, forward)

        let drawableIsEDR = drawable.texture.pixelFormat == .rgba16Float
        let effectiveEDR: Float = drawableIsEDR ? min(max(edrHeadroom, 1.0), 1.42) : 1.0

        let pointsToPixels = Float(max(1.0, Double(targetW) / max(Double(boundsSize.width), 1.0)))
        var frameUniforms = FrameUniforms(
            viewProj: viewProj,
            invViewProj: invViewProj,
            cameraPosTime: SIMD4<Float>(eye.x, eye.y, eye.z, Float(animTime)),
            cameraRightFov: SIMD4<Float>(right.x, right.y, right.z, tan(fovY * 0.5)),
            cameraUpAspect: SIMD4<Float>(up.x, up.y, up.z, 1.0),
            cameraForwardSun: SIMD4<Float>(forward.x, forward.y, forward.z, layout.sunRadius),
            viewportInfo: SIMD4<Float>(Float(targetW), Float(targetH), pointsToPixels, 0),
            projScale: SIMD4<Float>(projMat.columns.0.x, projMat.columns.1.y, nearZ, farZ),
            atmosphereParams: SIMD4<Float>(layout.beltRadius, layout.beltWidth, layout.kuiperRadius, layout.kuiperWidth),
            toneParams: SIMD4<Float>(
                sim.smoothedIntensity,
                effectiveEDR,
                0.27,
                0.74
            )
        )

        // Populate dynamic line segments (static orbits memcpy + wakes + Agent loops/trails) & vessel sprites
        let frameBuffers = targets.nextFrameBuffers()
        let segCount = populateSegmentBuffer(
            frameBuffers.segmentBuffer,
            isMulti: isMulti,
            planets: planets,
            vessels: vessels,
            animTime: animTime
        )
        let vesselCount = populateVesselBuffer(
            frameBuffers.vesselBuffer,
            vessels: vessels,
            animTime: animTime
        )

        // PASS 1: MSAA HDR Scene Pass (.rg11b10Float; 4x on Hero, 2x on multi-display Side)
        let scenePass = MTLRenderPassDescriptor()
        if activeSampleCount > 1, let msaaTex = targets.msaaColor {
            scenePass.colorAttachments[0].texture = msaaTex
            scenePass.colorAttachments[0].resolveTexture = sceneHDR
            scenePass.colorAttachments[0].loadAction = .clear
            scenePass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            scenePass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            scenePass.colorAttachments[0].texture = sceneHDR
            scenePass.colorAttachments[0].loadAction = .clear
            scenePass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            scenePass.colorAttachments[0].storeAction = .store
        }
        scenePass.depthAttachment.texture = depthTex
        scenePass.depthAttachment.loadAction = .clear
        scenePass.depthAttachment.clearDepth = 1.0
        scenePass.depthAttachment.storeAction = .dontCare

        if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: scenePass) {
            enc.label = "Helios HDR Scene"
            enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(targetW), height: Double(targetH), znear: 0, zfar: 1))
            enc.setFrontFacing(.counterClockwise)
            enc.setVertexBytes(&frameUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setFragmentBytes(&frameUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            if let ws = wrapAnisoSampler { enc.setFragmentSamplerState(ws, index: 0) }
            if let cs = clampLinearSampler { enc.setFragmentSamplerState(cs, index: 1) }

            // 1.1 Pre-Baked Procedural HDR Milky Way CubeMap (1 sample/px)
            if let skyPSO = scenePSO.skyboxPSO, let skyCube = milkyWayCubeTexture {
                enc.setRenderPipelineState(skyPSO)
                enc.setDepthStencilState(depthDisabledState)
                enc.setCullMode(.none)
                enc.setFragmentTexture(skyCube, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }

            // 1.2 Celestial Starfield
            if let starPSO = scenePSO.starPSO, let sBuf = starBuffer, starCount > 0 {
                enc.setRenderPipelineState(starPSO)
                enc.setDepthStencilState(depthReadOnlyState)
                enc.setCullMode(.none)
                enc.setVertexBuffer(sBuf, offset: 0, index: 3)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: starCount)
            }

            // 1.3 Instanced 3D Asteroids + Kuiper Bodies (Opaque Solids)
            let beltBuf = isMulti ? multiBeltBuffer : singleBeltBuffer
            let beltCount = isMulti ? multiBeltCount : singleBeltCount
            if let astPSO = scenePSO.asteroidPSO, let astMesh = asteroidMesh, let bBuf = beltBuf, beltCount > 0 {
                enc.setRenderPipelineState(astPSO)
                enc.setDepthStencilState(depthOpaqueState)
                enc.setCullMode(.back)
                enc.setVertexBuffer(astMesh.vertexBuffer, offset: 0, index: 0)
                enc.setVertexBuffer(bBuf, offset: 0, index: 3)
                enc.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: astMesh.indexCount,
                    indexType: astMesh.indexType,
                    indexBuffer: astMesh.indexBuffer,
                    indexBufferOffset: 0,
                    instanceCount: beltCount
                )
            }

            // Shared sphere mesh for Sun & all Planets/Moon/Clouds/Atmospheres
            if let sMesh = sphereMesh {
                enc.setVertexBuffer(sMesh.vertexBuffer, offset: 0, index: 0)

                // 1.4 Sun Photosphere
                if let sPSO = scenePSO.sunPSO {
                    enc.setRenderPipelineState(sPSO)
                    enc.setDepthStencilState(depthOpaqueState)
                    enc.setCullMode(.back)
                    let sunRot = simd_float4x4(rotationY: Float(animTime) * 0.018)
                    let sunScale = simd_float4x4(scale: layout.sunRadius)
                    var sunUni = PlanetUniforms(
                        modelMatrix: sunScale * sunRot,
                        normalMatrix: sunRot,
                        centerAndRadius: SIMD4<Float>(0, 0, 0, layout.sunRadius),
                        tintAndID: SIMD4<Float>(1, 0.9, 0.7, -1),
                        atmosphereAndStrength: .zero,
                        surfaceParams: .zero,
                        saturnCenterAndRadius: .zero,
                        saturnRingNormal: SIMD4<Float>(0, 1, 0, 0),
                        saturnRingRadii: SIMD4<Float>(1.22, 2.38, 0, 0)
                    )
                    enc.setVertexBytes(&sunUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                    enc.setFragmentBytes(&sunUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                    enc.setFragmentTexture(sunTexture ?? fallbackWhiteTexture, index: 0)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: sMesh.indexCount, indexType: sMesh.indexType, indexBuffer: sMesh.indexBuffer, indexBufferOffset: 0)
                }

                // 1.5 All 8 Planets + Moon (Opaque PBR)
                let saturnState = planets[PlanetBodyID.saturn.rawValue]
                let saturnTiltMat = makeTiltMatrix(axialTiltRad: saturnState.axialTiltRad, rollAxisTiltRad: 0.32)
                let rawRingN = saturnTiltMat * SIMD4<Float>(0, 1, 0, 0)
                let saturnRingWorldNormal = simd_normalize(SIMD3<Float>(rawRingN.x, rawRingN.y, rawRingN.z))

                if let pPSO = scenePSO.planetPSO {
                    enc.setRenderPipelineState(pPSO)
                    enc.setDepthStencilState(depthOpaqueState)
                    enc.setCullMode(.back)
                    enc.setFragmentTexture(earthNormalTexture ?? fallbackNormalTexture, index: 1)
                    enc.setFragmentTexture(earthSpecularTexture ?? fallbackWhiteTexture, index: 2)
                    enc.setFragmentTexture(earthCloudsTexture ?? fallbackWhiteTexture, index: 3)
                    enc.setFragmentTexture(saturnRingTexture ?? fallbackWhiteTexture, index: 4)

                    for bodyState in planets {
                        let rot = makePlanetRotationMatrix(bodyState)
                        let model = simd_float4x4(translation: bodyState.position) * rot * simd_float4x4(scale: bodyState.visualRadius)
                        let isEarth = bodyState.id == .earth
                        let isSaturn = bodyState.id == .saturn
                        let cloudDriftU = isEarth ? Float(animTime) * 0.0042 : 0.0

                        var pUni = PlanetUniforms(
                            modelMatrix: model,
                            normalMatrix: rot,
                            centerAndRadius: SIMD4<Float>(bodyState.position.x, bodyState.position.y, bodyState.position.z, bodyState.visualRadius),
                            tintAndID: SIMD4<Float>(bodyState.spec.fallbackRGB.x, bodyState.spec.fallbackRGB.y, bodyState.spec.fallbackRGB.z, Float(bodyState.id.rawValue)),
                            atmosphereAndStrength: SIMD4<Float>(bodyState.spec.atmosphereRGB.x, bodyState.spec.atmosphereRGB.y, bodyState.spec.atmosphereRGB.z, bodyState.spec.atmosphereStrength),
                            surfaceParams: SIMD4<Float>(cloudDriftU, bodyState.spec.terminatorSoftness, isEarth ? 1.0 : 0.0, isSaturn ? 1.0 : 0.0),
                            saturnCenterAndRadius: SIMD4<Float>(saturnState.position.x, saturnState.position.y, saturnState.position.z, saturnState.visualRadius),
                            saturnRingNormal: SIMD4<Float>(saturnRingWorldNormal.x, saturnRingWorldNormal.y, saturnRingWorldNormal.z, 0),
                            saturnRingRadii: SIMD4<Float>(1.22, 2.38, 0, 0)
                        )
                        enc.setVertexBytes(&pUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                        enc.setFragmentBytes(&pUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                        let tex = planetAlbedoTextures[bodyState.id.rawValue] ?? fallbackWhiteTexture
                        enc.setFragmentTexture(tex, index: 0)
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: sMesh.indexCount, indexType: sMesh.indexType, indexBuffer: sMesh.indexBuffer, indexBufferOffset: 0)
                    }
                }

                // 1.6 Continuous Translucent Ecliptic Dust Belts (depth-tested behind opaque foreground bodies)
                if let dustPSO = scenePSO.dustBeltPSO {
                    enc.setRenderPipelineState(dustPSO)
                    enc.setDepthStencilState(depthReadOnlyState)
                    enc.setCullMode(.none)
                    let beltMesh = isMulti ? multiBeltMesh : singleBeltMesh
                    let kuiperMesh = isMulti ? multiKuiperMesh : singleKuiperMesh

                    if let bm = beltMesh {
                        var bUni = makeBeltUniforms(tint: SIMD3<Float>(0.76, 0.68, 0.56), radius: layout.beltRadius, width: layout.beltWidth, alpha: 0.0028)
                        enc.setVertexBuffer(bm.vertexBuffer, offset: 0, index: 0)
                        enc.setVertexBytes(&bUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                        enc.setFragmentBytes(&bUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: bm.indexCount, indexType: bm.indexType, indexBuffer: bm.indexBuffer, indexBufferOffset: 0)
                    }
                    if let km = kuiperMesh {
                        var kUni = makeBeltUniforms(tint: SIMD3<Float>(0.52, 0.66, 0.88), radius: layout.kuiperRadius, width: layout.kuiperWidth, alpha: 0.0018)
                        enc.setVertexBuffer(km.vertexBuffer, offset: 0, index: 0)
                        enc.setVertexBytes(&kUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                        enc.setFragmentBytes(&kUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: km.indexCount, indexType: km.indexType, indexBuffer: km.indexBuffer, indexBufferOffset: 0)
                    }
                    enc.setVertexBuffer(sMesh.vertexBuffer, offset: 0, index: 0)
                }

                // 1.7 Earth Floating 3D Cloud Shell (1.016R)
                if let cPSO = scenePSO.cloudPSO {
                    let earth = planets[PlanetBodyID.earth.rawValue]
                    let rot = makePlanetRotationMatrix(earth)
                    let model = simd_float4x4(translation: earth.position) * rot * simd_float4x4(scale: earth.visualRadius * 1.016)
                    var cUni = PlanetUniforms(
                        modelMatrix: model,
                        normalMatrix: rot,
                        centerAndRadius: SIMD4<Float>(earth.position.x, earth.position.y, earth.position.z, earth.visualRadius),
                        tintAndID: SIMD4<Float>(1, 1, 1, Float(PlanetBodyID.earth.rawValue)),
                        atmosphereAndStrength: .zero,
                        surfaceParams: SIMD4<Float>(Float(animTime) * 0.0042, 0.16, 1, 0),
                        saturnCenterAndRadius: .zero,
                        saturnRingNormal: SIMD4<Float>(0, 1, 0, 0),
                        saturnRingRadii: SIMD4<Float>(1.22, 2.38, 0, 0)
                    )
                    enc.setRenderPipelineState(cPSO)
                    enc.setDepthStencilState(depthReadOnlyState)
                    enc.setCullMode(.back)
                    enc.setVertexBytes(&cUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                    enc.setFragmentBytes(&cUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                    enc.setFragmentTexture(earthCloudsTexture ?? fallbackWhiteTexture, index: 0)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: sMesh.indexCount, indexType: sMesh.indexType, indexBuffer: sMesh.indexBuffer, indexBufferOffset: 0)
                }

                // 1.8 Physical Rayleigh/Mie Atmospheric Crescents (1.115R Shell)
                if let aPSO = scenePSO.atmospherePSO {
                    enc.setRenderPipelineState(aPSO)
                    enc.setDepthStencilState(depthReadOnlyState)
                    enc.setCullMode(.back)
                    for bodyState in planets where bodyState.spec.atmosphereStrength > 0.01 {
                        let model = simd_float4x4(translation: bodyState.position) * simd_float4x4(scale: bodyState.visualRadius * 1.115)
                        var aUni = PlanetUniforms(
                            modelMatrix: model,
                            normalMatrix: matrix_identity_float4x4,
                            centerAndRadius: SIMD4<Float>(bodyState.position.x, bodyState.position.y, bodyState.position.z, bodyState.visualRadius),
                            tintAndID: SIMD4<Float>(0, 0, 0, Float(bodyState.id.rawValue)),
                            atmosphereAndStrength: SIMD4<Float>(bodyState.spec.atmosphereRGB.x, bodyState.spec.atmosphereRGB.y, bodyState.spec.atmosphereRGB.z, bodyState.spec.atmosphereStrength),
                            surfaceParams: .zero,
                            saturnCenterAndRadius: .zero,
                            saturnRingNormal: SIMD4<Float>(0, 1, 0, 0),
                            saturnRingRadii: SIMD4<Float>(1.22, 2.38, 0, 0)
                        )
                        enc.setVertexBytes(&aUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                        enc.setFragmentBytes(&aUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: sMesh.indexCount, indexType: sMesh.indexType, indexBuffer: sMesh.indexBuffer, indexBufferOffset: 0)
                    }
                }

                // 1.9 3D Saturn Rings (Real Cassini Alpha + Planet Umbra Shadow)
                if let rPSO = scenePSO.saturnRingPSO, let rMesh = saturnRingMesh {
                    let model = simd_float4x4(translation: saturnState.position) * saturnTiltMat * simd_float4x4(scale: saturnState.visualRadius)
                    var rUni = PlanetUniforms(
                        modelMatrix: model,
                        normalMatrix: saturnTiltMat,
                        centerAndRadius: SIMD4<Float>(saturnState.position.x, saturnState.position.y, saturnState.position.z, saturnState.visualRadius),
                        tintAndID: SIMD4<Float>(1, 1, 1, Float(PlanetBodyID.saturn.rawValue)),
                        atmosphereAndStrength: .zero,
                        surfaceParams: .zero,
                        saturnCenterAndRadius: SIMD4<Float>(saturnState.position.x, saturnState.position.y, saturnState.position.z, saturnState.visualRadius),
                        saturnRingNormal: SIMD4<Float>(saturnRingWorldNormal.x, saturnRingWorldNormal.y, saturnRingWorldNormal.z, 0),
                        saturnRingRadii: SIMD4<Float>(1.22, 2.38, 0, 0)
                    )
                    enc.setRenderPipelineState(rPSO)
                    enc.setDepthStencilState(depthReadOnlyState)
                    enc.setCullMode(.none)
                    enc.setVertexBuffer(rMesh.vertexBuffer, offset: 0, index: 0)
                    enc.setVertexBytes(&rUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                    enc.setFragmentBytes(&rUni, length: MemoryLayout<PlanetUniforms>.stride, index: 2)
                    enc.setFragmentTexture(saturnRingTexture ?? fallbackWhiteTexture, index: 0)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: rMesh.indexCount, indexType: rMesh.indexType, indexBuffer: rMesh.indexBuffer, indexBufferOffset: 0)
                }
            }

            // 1.10 Solar Corona Billboard
            if let corPSO = scenePSO.coronaPSO {
                enc.setRenderPipelineState(corPSO)
                enc.setDepthStencilState(depthReadOnlyState)
                enc.setCullMode(.none)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            }

            // 1.11 3D Depth-Tested Orbits, Wakes, & Agent Loops/Trails
            if let segPSO = scenePSO.segmentPSO, segCount > 0 {
                enc.setRenderPipelineState(segPSO)
                enc.setDepthStencilState(depthReadOnlyState)
                enc.setCullMode(.none)
                enc.setVertexBuffer(frameBuffers.segmentBuffer, offset: 0, index: 3)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: segCount)
            }

            // 1.12 Active Agent Spacecraft Sprites
            if let vPSO = scenePSO.vesselPSO, vesselCount > 0 {
                enc.setRenderPipelineState(vPSO)
                enc.setDepthStencilState(depthReadOnlyState)
                enc.setCullMode(.none)
                enc.setVertexBuffer(frameBuffers.vesselBuffer, offset: 0, index: 3)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: vesselCount)
            }

            enc.endEncoding()
        }

        // PASS 2: Bloom Prefilter (Scene HDR -> Bloom Mip 0)
        if let pfPSO = bloomPrefilterPSO {
            encodeFullscreenPostPass(
                commandBuffer: commandBuffer,
                label: "Helios Bloom Prefilter",
                pipeline: pfPSO,
                target: targets.bloomMips[0],
                source: sceneHDR,
                loadAction: .dontCare,
                srcSize: SIMD2<Int>(targetW, targetH),
                threshold: 0.90,
                knee: 0.45
            )
        }

        // PASS 3: Bloom Downsample Chain (Mip 0 -> 1 -> 2 -> 3 -> 4)
        if let downPSO = bloomDownsamplePSO {
            for i in 0..<(targets.bloomMips.count - 1) {
                let src = targets.bloomMips[i]
                let dst = targets.bloomMips[i + 1]
                encodeFullscreenPostPass(
                    commandBuffer: commandBuffer,
                    label: "Helios Bloom Down \(i)->\(i + 1)",
                    pipeline: downPSO,
                    target: dst,
                    source: src,
                    loadAction: .dontCare,
                    srcSize: SIMD2<Int>(src.width, src.height),
                    threshold: 0,
                    knee: 0
                )
            }
        }

        // PASS 4: Bloom Additive Upsample Chain (Mip 4 -> 3 -> 2 -> 1 -> 0)
        if let upPSO = bloomUpsamplePSO {
            for i in stride(from: targets.bloomMips.count - 2, through: 0, by: -1) {
                let src = targets.bloomMips[i + 1]
                let dst = targets.bloomMips[i]
                encodeFullscreenPostPass(
                    commandBuffer: commandBuffer,
                    label: "Helios Bloom Up \(i + 1)->\(i)",
                    pipeline: upPSO,
                    target: dst,
                    source: src,
                    loadAction: .load,
                    srcSize: SIMD2<Int>(src.width, src.height),
                    threshold: 0,
                    knee: 0
                )
            }
        }

        // PASS 5: Final ACES + On-Demand EDR/SDR Composite directly to CAMetalLayer Drawable
        let compositePass = MTLRenderPassDescriptor()
        compositePass.colorAttachments[0].texture = drawable.texture
        compositePass.colorAttachments[0].loadAction = .dontCare
        compositePass.colorAttachments[0].storeAction = .store

        let compPSO = drawableIsEDR ? compositeEDRPSO : compositeSDRPSO
        let headPSO = drawableIsEDR ? headlineEDRPSO : headlineSDRPSO

        if let compPSO,
           let enc = commandBuffer.makeRenderCommandEncoder(descriptor: compositePass) {
            enc.label = "Helios Final Composite"
            let drawableW = drawable.texture.width
            let drawableH = drawable.texture.height
            enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(drawableW), height: Double(drawableH), znear: 0, zfar: 1))
            enc.setRenderPipelineState(compPSO)
            enc.setCullMode(.none)
            enc.setFragmentBytes(&frameUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setFragmentTexture(sceneHDR, index: 0)
            enc.setFragmentTexture(targets.bloomMips[0], index: 1)
            if let cs = clampLinearSampler { enc.setFragmentSamplerState(cs, index: 1) }
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            if screen.isHeroDisplay,
               sim.showHeadline,
               let hPSO = headPSO,
               let atlas = sim.headlineAtlas,
               boundsSize.width > 16,
               boundsSize.height > 16 {
                let viewW = Float(boundsSize.width)
                let viewH = Float(boundsSize.height)
                let leftPt: Float = 34.0
                let topPt: Float = 24.0
                var quadH = min(max(viewH * 0.098, 48.0), 88.0)
                var quadW = quadH * atlas.aspect
                let maxW = viewW * 0.62
                if quadW > maxW {
                    let shrink = maxW / max(quadW, 1.0)
                    quadW = maxW
                    quadH *= shrink
                }

                let x0 = (leftPt / viewW) * 2.0 - 1.0
                let x1 = ((leftPt + quadW) / viewW) * 2.0 - 1.0
                let yTop = 1.0 - (topPt / viewH) * 2.0
                let yBot = 1.0 - ((topPt + quadH) / viewH) * 2.0

                let sunClip = viewProj * SIMD4<Float>(0, 0, 0, 1)
                let sunU: Float
                let sunV: Float
                if abs(sunClip.w) > 1e-4 {
                    let sNdcX = sunClip.x / sunClip.w
                    let sNdcY = sunClip.y / sunClip.w
                    sunU = sNdcX * 0.5 + 0.5
                    sunV = 0.5 - sNdcY * 0.5
                } else {
                    sunU = 0.5
                    sunV = 0.5
                }

                var hUni = HeadlineUniforms(
                    rectNDC: SIMD4<Float>(x0, yBot, x1, yTop),
                    sunUvAndGlyphV: SIMD4<Float>(sunU, sunV, atlas.glyphMinV, atlas.glyphMaxV),
                    params: SIMD4<Float>(viewW / max(viewH, 1.0), 0.38, effectiveEDR, 0)
                )
                enc.setRenderPipelineState(hPSO)
                enc.setVertexBytes(&hUni, length: MemoryLayout<HeadlineUniforms>.stride, index: 1)
                enc.setFragmentBytes(&hUni, length: MemoryLayout<HeadlineUniforms>.stride, index: 1)
                enc.setFragmentTexture(atlas.texture, index: 0)
                if let cs = clampLinearSampler { enc.setFragmentSamplerState(cs, index: 1) }
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            }

            enc.endEncoding()
        }

        PerfDiagnosticsBridge.attachFrameProbe(
            to: commandBuffer,
            device: device,
            displayID: screen.id,
            isHero: screen.isHeroDisplay,
            pixelWidth: targetW,
            pixelHeight: targetH,
            submitUptime: nowUptime,
            autoRotate: sim.autoRotate,
            zoom: sim.smoothedZoom,
            vesselCount: vessels.count
        )
        commandBuffer.present(drawable)
        commandBuffer.commit()

        guard screen.isHeroDisplay else {
            return HeroOverlayFrame(labels: [], sunScreenPoint: nil)
        }
        return projectHeroOverlay(vessels: vessels, viewProj: viewProj, viewSize: boundsSize)
    }

    // MARK: - Shared Simulation & Ephemeris Cache

    private func resolveSimulation(
        nowUptime: TimeInterval,
        nowWall: TimeInterval,
        isMulti: Bool,
        layout: SolarSystemLayout
    ) -> ResolvedFrameSim {
        let animTime = max(0.0, nowUptime - launchMonotonicTime)
        return simLock.withLock { state in
            if nowUptime - state.lastSimUpdateUptime > 0.0005 || state.lastSimUpdateUptime == 0 {
                let dt = state.lastSimUpdateUptime == 0
                    ? (1.0 / 60.0)
                    : min(0.1, max(0.0005, nowUptime - state.lastSimUpdateUptime))
                state.lastSimUpdateUptime = nowUptime

                let targetIntensity: Float = switch state.snapshot.summary.overallState {
                case .idle, .noSource: 0.24
                default: Float(max(0.45, min(1.0, state.snapshot.summary.intensity)))
                }
                let intDamp = Float(1.0 - exp(-3.0 * dt))
                state.smoothedIntensity += (targetIntensity - state.smoothedIntensity) * intDamp

                let eff = state.cameraState.effective(at: nowWall)
                let camDamp = Float(1.0 - exp(-12.0 * dt))
                state.smoothedZoom += (eff.zoom - state.smoothedZoom) * camDamp

                var yawDiff = eff.yawDeg - state.smoothedYawDeg
                if yawDiff > 180 { yawDiff -= 360 }
                if yawDiff < -180 { yawDiff += 360 }
                let pitchDiff = eff.pitchDeg - state.smoothedPitchDeg

                if state.cameraState.autoRotate && abs(yawDiff) < 1.2 && abs(pitchDiff) < 1.2 {
                    // Once settled into continuous auto-orbit, follow analytical curve directly with zero lag jitter
                    state.smoothedYawDeg = eff.yawDeg
                    state.smoothedPitchDeg = eff.pitchDeg
                } else {
                    state.smoothedYawDeg = Float(HeliosCameraState.wrapDeg180(Double(state.smoothedYawDeg + yawDiff * camDamp)))
                    state.smoothedPitchDeg += pitchDiff * camDamp
                }
            }

            // Share planet ephemeris & Agent vessel kinematics across all displays within a 6ms window
            let cacheValid = !state.cachedPlanets.isEmpty
                && state.cachedIsMulti == isMulti
                && state.cachedSnapshotSequence == state.snapshotSequence
                && state.cachedHighlightedTool == state.highlightedTool
                && (nowUptime - state.cachedSimUptime) < 0.006

            let planets: [PlanetRenderState]
            let vessels: [AgentVesselPose]
            if cacheValid {
                planets = state.cachedPlanets
                vessels = state.cachedVessels
            } else {
                let nowDate = Date(timeIntervalSince1970: nowWall)
                planets = SolarSystemEphemeris.planetStates(at: nowDate, animTime: animTime, isMultiDisplay: isMulti)
                vessels = AgentVesselMath.activeVessels(
                    snapshot: state.snapshot,
                    planets: planets,
                    layout: layout,
                    wallSec: animTime,
                    highlightedTool: state.highlightedTool
                )
                state.cachedSimUptime = nowUptime
                state.cachedIsMulti = isMulti
                state.cachedSnapshotSequence = state.snapshotSequence
                state.cachedHighlightedTool = state.highlightedTool
                state.cachedPlanets = planets
                state.cachedVessels = vessels
            }

            return ResolvedFrameSim(
                animTime: animTime,
                smoothedIntensity: state.smoothedIntensity,
                smoothedZoom: state.smoothedZoom,
                smoothedYawDeg: state.smoothedYawDeg,
                smoothedPitchDeg: state.smoothedPitchDeg,
                autoRotate: state.cameraState.autoRotate,
                showHeadline: state.showHeadline,
                headlineAtlas: state.headlineAtlas,
                planets: planets,
                vessels: vessels
            )
        }
    }

    // MARK: - Private Builders & Geometry Helpers

    private static func loadShaderLibrary(device: MTLDevice) -> MTLLibrary? {
        if let compiledURL = Bundle.main.url(forResource: "HeliosShaders", withExtension: "metallib"),
           let lib = try? device.makeLibrary(URL: compiledURL) {
            return lib
        }
        if let sourceURL = Bundle.main.url(forResource: "HeliosShaders", withExtension: "metal"),
           let src = try? String(contentsOf: sourceURL, encoding: .utf8),
           let lib = try? device.makeLibrary(source: src, options: nil) {
            return lib
        }
        let devURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("HeliosShaders.metal")
        if let src = try? String(contentsOf: devURL, encoding: .utf8),
           let lib = try? device.makeLibrary(source: src, options: nil) {
            return lib
        }
        return nil
    }

    private func buildStates(library: MTLLibrary, setupQueue: MTLCommandQueue) {
        let vDesc = MeshVertex.makeVertexDescriptor()
        let hdrFormat = HeliosViewRenderTargets.hdrPixelFormat

        func makeScenePipelineSet(sampleCount: Int) -> ScenePipelineSet {
            func makeScenePSO(
                _ vName: String,
                _ fName: String,
                hasVertexDesc: Bool = true,
                blend: BlendMode = .opaque
            ) -> MTLRenderPipelineState? {
                guard let vf = library.makeFunction(name: vName),
                      let ff = library.makeFunction(name: fName)
                else { return nil }
                let desc = MTLRenderPipelineDescriptor()
                desc.label = "\(vName)->\(fName) (\(sampleCount)x)"
                desc.vertexFunction = vf
                desc.fragmentFunction = ff
                if hasVertexDesc { desc.vertexDescriptor = vDesc }
                desc.rasterSampleCount = sampleCount
                desc.colorAttachments[0].pixelFormat = hdrFormat
                desc.depthAttachmentPixelFormat = .depth32Float
                applyBlend(blend, to: desc.colorAttachments[0])
                return try? device.makeRenderPipelineState(descriptor: desc)
            }

            return ScenePipelineSet(
                skyboxPSO: makeScenePSO("fullscreenVertex", "skyboxFragment", hasVertexDesc: false, blend: .opaque),
                starPSO: makeScenePSO("starVertex", "starFragment", hasVertexDesc: false, blend: .additive),
                dustBeltPSO: makeScenePSO("dustBeltVertex", "dustBeltFragment", hasVertexDesc: true, blend: .additive),
                asteroidPSO: makeScenePSO("asteroidVertex", "asteroidFragment", hasVertexDesc: true, blend: .opaque),
                sunPSO: makeScenePSO("celestialVertex", "sunFragment", hasVertexDesc: true, blend: .opaque),
                coronaPSO: makeScenePSO("coronaVertex", "coronaFragment", hasVertexDesc: false, blend: .additive),
                planetPSO: makeScenePSO("celestialVertex", "planetFragment", hasVertexDesc: true, blend: .opaque),
                cloudPSO: makeScenePSO("celestialVertex", "cloudFragment", hasVertexDesc: true, blend: .alpha),
                atmospherePSO: makeScenePSO("celestialVertex", "atmosphereFragment", hasVertexDesc: true, blend: .additive),
                saturnRingPSO: makeScenePSO("celestialVertex", "saturnRingFragment", hasVertexDesc: true, blend: .alpha),
                segmentPSO: makeScenePSO("segmentVertex", "segmentFragment", hasVertexDesc: false, blend: .premultiplied),
                vesselPSO: makeScenePSO("vesselVertex", "vesselFragment", hasVertexDesc: false, blend: .premultiplied)
            )
        }

        func makePostPSO(
            _ vName: String,
            _ fName: String,
            pixelFormat: MTLPixelFormat,
            blend: BlendMode = .opaque
        ) -> MTLRenderPipelineState? {
            guard let vf = library.makeFunction(name: vName),
                  let ff = library.makeFunction(name: fName)
            else { return nil }
            let desc = MTLRenderPipelineDescriptor()
            desc.label = "\(vName)->\(fName) (\(pixelFormat.rawValue))"
            desc.vertexFunction = vf
            desc.fragmentFunction = ff
            desc.colorAttachments[0].pixelFormat = pixelFormat
            applyBlend(blend, to: desc.colorAttachments[0])
            return try? device.makeRenderPipelineState(descriptor: desc)
        }

        heroScenePipelines = makeScenePipelineSet(sampleCount: heroSampleCount)
        sideScenePipelines = (sideSampleCount == heroSampleCount)
            ? heroScenePipelines
            : makeScenePipelineSet(sampleCount: sideSampleCount)

        bloomPrefilterPSO = makePostPSO("fullscreenVertex", "bloomPrefilterFragment", pixelFormat: hdrFormat, blend: .opaque)
        bloomDownsamplePSO = makePostPSO("fullscreenVertex", "bloomDownsampleFragment", pixelFormat: hdrFormat, blend: .opaque)
        bloomUpsamplePSO = makePostPSO("fullscreenVertex", "bloomUpsampleFragment", pixelFormat: hdrFormat, blend: .additive)

        compositeEDRPSO = makePostPSO("fullscreenVertex", "compositeFragment", pixelFormat: .rgba16Float, blend: .opaque)
        compositeSDRPSO = makePostPSO("fullscreenVertex", "compositeFragment", pixelFormat: .bgra8Unorm_srgb, blend: .opaque)
        headlineEDRPSO = makePostPSO("headlineVertex", "headlineFragment", pixelFormat: .rgba16Float, blend: .premultiplied)
        headlineSDRPSO = makePostPSO("headlineVertex", "headlineFragment", pixelFormat: .bgra8Unorm_srgb, blend: .premultiplied)

        let opaqueD = MTLDepthStencilDescriptor()
        opaqueD.depthCompareFunction = .less
        opaqueD.isDepthWriteEnabled = true
        depthOpaqueState = device.makeDepthStencilState(descriptor: opaqueD)

        let readD = MTLDepthStencilDescriptor()
        readD.depthCompareFunction = .lessEqual
        readD.isDepthWriteEnabled = false
        depthReadOnlyState = device.makeDepthStencilState(descriptor: readD)

        let noneD = MTLDepthStencilDescriptor()
        noneD.depthCompareFunction = .always
        noneD.isDepthWriteEnabled = false
        depthDisabledState = device.makeDepthStencilState(descriptor: noneD)

        let wrapD = MTLSamplerDescriptor()
        wrapD.minFilter = .linear
        wrapD.magFilter = .linear
        wrapD.mipFilter = .linear
        wrapD.maxAnisotropy = 16
        wrapD.sAddressMode = .repeat
        wrapD.tAddressMode = .clampToEdge
        wrapAnisoSampler = device.makeSamplerState(descriptor: wrapD)

        let clampD = MTLSamplerDescriptor()
        clampD.minFilter = .linear
        clampD.magFilter = .linear
        clampD.mipFilter = .linear
        clampD.maxAnisotropy = 8
        clampD.sAddressMode = .clampToEdge
        clampD.tAddressMode = .clampToEdge
        clampLinearSampler = device.makeSamplerState(descriptor: clampD)

        bakeProceduralMilkyWayCube(library: library, setupQueue: setupQueue)
    }

    private func bakeProceduralMilkyWayCube(library: MTLLibrary, setupQueue: MTLCommandQueue) {
        guard let fn = library.makeFunction(name: "bakeMilkyWayCube"),
              let computePSO = try? device.makeComputePipelineState(function: fn)
        else { return }

        let cubeSize = 512
        let desc = MTLTextureDescriptor.textureCubeDescriptor(
            pixelFormat: .rgba16Float,
            size: cubeSize,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite, .pixelFormatView]
        desc.storageMode = .private
        guard let cube = device.makeTexture(descriptor: desc),
              let arrayView = cube.makeTextureView(
                  pixelFormat: .rgba16Float,
                  textureType: .type2DArray,
                  levels: 0..<1,
                  slices: 0..<6
              ),
              let cb = setupQueue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder()
        else { return }

        cube.label = "Helios Procedural Milky Way CubeMap"
        cb.label = "Helios Bake Milky Way CubeMap"
        enc.setComputePipelineState(computePSO)
        enc.setTexture(arrayView, index: 0)
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        let groups = MTLSize(width: cubeSize / 16, height: cubeSize / 16, depth: 6)
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: tg)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        milkyWayCubeTexture = cube
    }

    private enum BlendMode {
        case opaque
        case alpha
        case premultiplied
        case additive
    }

    private func applyBlend(_ mode: BlendMode, to att: MTLRenderPipelineColorAttachmentDescriptor) {
        switch mode {
        case .opaque:
            att.isBlendingEnabled = false
        case .alpha:
            att.isBlendingEnabled = true
            att.rgbBlendOperation = .add
            att.alphaBlendOperation = .add
            att.sourceRGBBlendFactor = .sourceAlpha
            att.destinationRGBBlendFactor = .oneMinusSourceAlpha
            att.sourceAlphaBlendFactor = .one
            att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .premultiplied:
            att.isBlendingEnabled = true
            att.rgbBlendOperation = .add
            att.alphaBlendOperation = .add
            att.sourceRGBBlendFactor = .one
            att.destinationRGBBlendFactor = .oneMinusSourceAlpha
            att.sourceAlphaBlendFactor = .one
            att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .additive:
            att.isBlendingEnabled = true
            att.rgbBlendOperation = .add
            att.alphaBlendOperation = .add
            att.sourceRGBBlendFactor = .one
            att.destinationRGBBlendFactor = .one
            att.sourceAlphaBlendFactor = .one
            att.destinationAlphaBlendFactor = .one
        }
    }

    private func buildSharedGeometry() {
        sphereMesh = HeliosMeshGenerator.makeUVSphere(device: device, stacks: 64, slices: 128)
        asteroidMesh = HeliosMeshGenerator.makeAsteroidMesh(device: device)
        saturnRingMesh = HeliosMeshGenerator.makeAnnulusMesh(device: device, innerRadius: 1.22, outerRadius: 2.38, segments: 180)

        let single = SolarSystemLayout.singleDisplay
        singleBeltMesh = HeliosMeshGenerator.makeAnnulusMesh(
            device: device,
            innerRadius: max(0.30, single.beltRadius - single.beltWidth * 2.4),
            outerRadius: single.beltRadius + single.beltWidth * 2.4,
            segments: 160
        )
        singleKuiperMesh = HeliosMeshGenerator.makeAnnulusMesh(
            device: device,
            innerRadius: single.kuiperRadius - single.kuiperWidth * 2.3,
            outerRadius: single.kuiperRadius + single.kuiperWidth * 2.3,
            segments: 160
        )

        let multi = SolarSystemLayout.multiDisplay
        multiBeltMesh = HeliosMeshGenerator.makeAnnulusMesh(
            device: device,
            innerRadius: max(0.30, multi.beltRadius - multi.beltWidth * 2.4),
            outerRadius: multi.beltRadius + multi.beltWidth * 2.4,
            segments: 160
        )
        multiKuiperMesh = HeliosMeshGenerator.makeAnnulusMesh(
            device: device,
            innerRadius: multi.kuiperRadius - multi.kuiperWidth * 2.3,
            outerRadius: multi.kuiperRadius + multi.kuiperWidth * 2.3,
            segments: 160
        )

        if let s = HeliosMeshGenerator.makeStarInstances(device: device, count: 9_000) {
            starBuffer = s.buffer
            starCount = s.count
        }
        if let sb = HeliosMeshGenerator.makeBeltInstances(
            device: device,
            beltRadius: single.beltRadius,
            beltWidth: single.beltWidth,
            kuiperRadius: single.kuiperRadius,
            kuiperWidth: single.kuiperWidth
        ) {
            singleBeltBuffer = sb.buffer
            singleBeltCount = sb.count
        }
        if let mb = HeliosMeshGenerator.makeBeltInstances(
            device: device,
            beltRadius: multi.beltRadius,
            beltWidth: multi.beltWidth,
            kuiperRadius: multi.kuiperRadius,
            kuiperWidth: multi.kuiperWidth
        ) {
            multiBeltBuffer = mb.buffer
            multiBeltCount = mb.count
        }
    }

    private static func buildStaticOrbitSegments(isMultiDisplay: Bool) -> [SegmentInstance] {
        let orbitColor = SIMD3<Float>(0.62, 0.68, 0.78)
        let refPlanets = SolarSystemEphemeris.planetStates(at: Date(timeIntervalSince1970: 0), animTime: 0, isMultiDisplay: isMultiDisplay)
        var result: [SegmentInstance] = []
        result.reserveCapacity(1600)
        for bodyState in refPlanets where bodyState.id != .moon {
            let r = bodyState.orbitRadius
            let segs = bodyState.id.rawValue >= 4 ? 256 : 128
            for s in 0..<segs {
                let a0 = (Double(s) / Double(segs)) * Double.pi * 2.0
                let a1 = (Double(s + 1) / Double(segs)) * Double.pi * 2.0
                let p0 = SolarSystemEphemeris.eclipticPosition(orbitRadius: r, longitudeRad: a0)
                let p1 = SolarSystemEphemeris.eclipticPosition(orbitRadius: r, longitudeRad: a1)
                result.append(SegmentInstance(
                    startAndWidth: SIMD4<Float>(p0.x, p0.y, p0.z, 0.80),
                    endAndMode: SIMD4<Float>(p1.x, p1.y, p1.z, 0.0),
                    colorAndAlpha: SIMD4<Float>(orbitColor.x, orbitColor.y, orbitColor.z, 0.032)
                ))
            }
        }
        return result
    }

    private func loadTextures() {
        fallbackWhiteTexture = makeSolidTexture(rgba: [255, 255, 255, 255])
        fallbackNormalTexture = makeSolidTexture(rgba: [128, 128, 255, 255])

        let textureDir = Self.resolveTexturesDirectory()
        let loader = MTKTextureLoader(device: device)

        func loadTex(_ filename: String, srgb: Bool) -> MTLTexture? {
            guard let dir = textureDir else { return nil }
            let url = dir.appendingPathComponent(filename)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let options: [MTKTextureLoader.Option: Any] = [
                .origin: MTKTextureLoader.Origin.topLeft,
                .generateMipmaps: true,
                .SRGB: srgb,
                .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
                .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue),
            ]
            return try? loader.newTexture(URL: url, options: options)
        }

        sunTexture = loadTex("sun.jpg", srgb: true)
        earthNormalTexture = loadTex("earth_normal.jpg", srgb: false)
        earthSpecularTexture = loadTex("earth_specular.jpg", srgb: false)
        earthCloudsTexture = loadTex("earth_clouds.jpg", srgb: true)
        saturnRingTexture = loadTex("saturn_ring_alpha.png", srgb: true)

        let filenames: [PlanetBodyID: String] = [
            .mercury: "mercury.jpg",
            .venus: "venus_atmosphere.jpg",
            .earth: "earth_day.jpg",
            .mars: "mars.jpg",
            .jupiter: "jupiter.jpg",
            .saturn: "saturn.jpg",
            .uranus: "uranus.jpg",
            .neptune: "neptune.jpg",
            .moon: "moon.jpg",
        ]
        planetAlbedoTextures = PlanetBodyID.allCases.map { body in
            filenames[body].flatMap { loadTex($0, srgb: true) }
        }
    }

    private static func resolveTexturesDirectory() -> URL? {
        if let bundleURL = Bundle.main.resourceURL?.appendingPathComponent("HeliosTextures", isDirectory: true),
           FileManager.default.fileExists(atPath: bundleURL.path) {
            return bundleURL
        }
        let devURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Metal
            .deletingLastPathComponent() // WorkinOnItApp
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Resources/HeliosTextures", isDirectory: true)
        if FileManager.default.fileExists(atPath: devURL.path) {
            return devURL
        }
        return nil
    }

    private func makeSolidTexture(rgba: [UInt8]) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        rgba.withUnsafeBytes { ptr in
            tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: ptr.baseAddress!, bytesPerRow: 4)
        }
        return tex
    }

    private func makeBeltUniforms(tint: SIMD3<Float>, radius: Float, width: Float, alpha: Float) -> PlanetUniforms {
        PlanetUniforms(
            modelMatrix: matrix_identity_float4x4,
            normalMatrix: matrix_identity_float4x4,
            centerAndRadius: SIMD4<Float>(radius, width, alpha, 0),
            tintAndID: SIMD4<Float>(tint.x, tint.y, tint.z, -2),
            atmosphereAndStrength: .zero,
            surfaceParams: .zero,
            saturnCenterAndRadius: .zero,
            saturnRingNormal: SIMD4<Float>(0, 1, 0, 0),
            saturnRingRadii: SIMD4<Float>(1.22, 2.38, 0, 0)
        )
    }

    private func makeTiltMatrix(axialTiltRad: Float, rollAxisTiltRad: Float) -> simd_float4x4 {
        simd_float4x4(rotationY: rollAxisTiltRad) * simd_float4x4(rotationZ: axialTiltRad)
    }

    private func makePlanetRotationMatrix(_ state: PlanetRenderState) -> simd_float4x4 {
        let rollOrientation: Float = state.id == .saturn ? 0.32 : Float(state.id.rawValue) * 0.41
        let tilt = makeTiltMatrix(axialTiltRad: state.axialTiltRad, rollAxisTiltRad: rollOrientation)
        let spin = simd_float4x4(rotationY: state.spinAngleRad)
        return tilt * spin
    }

    private func encodeFullscreenPostPass(
        commandBuffer: MTLCommandBuffer,
        label: String,
        pipeline: MTLRenderPipelineState,
        target: MTLTexture,
        source: MTLTexture,
        loadAction: MTLLoadAction,
        srcSize: SIMD2<Int>,
        threshold: Float,
        knee: Float
    ) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = loadAction
        pass.colorAttachments[0].storeAction = .store

        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.label = label
        enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(target.width), height: Double(target.height), znear: 0, zfar: 1))
        enc.setRenderPipelineState(pipeline)
        enc.setCullMode(.none)

        var u = BloomUniforms(texelAndParams: SIMD4<Float>(
            1.0 / Float(max(srcSize.x, 1)),
            1.0 / Float(max(srcSize.y, 1)),
            threshold,
            knee
        ))
        enc.setFragmentBytes(&u, length: MemoryLayout<BloomUniforms>.stride, index: 1)
        enc.setFragmentTexture(source, index: 0)
        if let cs = clampLinearSampler { enc.setFragmentSamplerState(cs, index: 1) }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    private func populateSegmentBuffer(
        _ buffer: MTLBuffer,
        isMulti: Bool,
        planets: [PlanetRenderState],
        vessels: [AgentVesselPose],
        animTime: Double
    ) -> Int {
        let ptr = buffer.contents().bindMemory(to: SegmentInstance.self, capacity: HeliosViewRenderTargets.maxSegments)
        let maxCount = HeliosViewRenderTargets.maxSegments
        var count = 0

        // Fast memcpy of pre-baked static planetary orbit rings
        let staticOrbits = isMulti ? multiOrbitSegments : singleOrbitSegments
        let copyCount = min(staticOrbits.count, maxCount)
        if copyCount > 0 {
            staticOrbits.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    ptr.update(from: base, count: copyCount)
                }
            }
            count = copyCount
        }

        @inline(__always)
        func append(_ p0: SIMD3<Float>, _ p1: SIMD3<Float>, _ width: Float, _ rgb: SIMD3<Float>, _ alpha: Float, _ boost: Float = 0.0) {
            guard count < maxCount else { return }
            ptr[count] = SegmentInstance(
                startAndWidth: SIMD4<Float>(p0.x, p0.y, p0.z, width),
                endAndMode: SIMD4<Float>(p1.x, p1.y, p1.z, boost),
                colorAndAlpha: SIMD4<Float>(rgb.x, rgb.y, rgb.z, alpha)
            )
            count += 1
        }

        let wakeColor = SIMD3<Float>(0.84, 0.80, 0.72)

        // Graceful fading orbital wake trailing behind each planet
        for bodyState in planets where bodyState.id != .moon {
            let r = bodyState.orbitRadius
            let wakeSteps = 14
            let wakeSpan = 0.34
            for s in 0..<wakeSteps {
                let f0 = Double(s) / Double(wakeSteps)
                let f1 = Double(s + 1) / Double(wakeSteps)
                let a0 = bodyState.longitudeRad - wakeSpan * (1.0 - f0)
                let a1 = bodyState.longitudeRad - wakeSpan * (1.0 - f1)
                let p0 = SolarSystemEphemeris.eclipticPosition(orbitRadius: r, longitudeRad: a0)
                let p1 = SolarSystemEphemeris.eclipticPosition(orbitRadius: r, longitudeRad: a1)
                let fade = Float(pow(f1, 2.2)) * 0.11
                append(p0, p1, 0.95, wakeColor, fade, 0.10)
            }
        }

        // Agent voyage trajectories & continuous luminous trails
        for vessel in vessels {
            let isDimState = vessel.state == .waiting || vessel.state == .error
            let isStandby = vessel.state == .idle
            if vessel.isHighlighted {
                if vessel.loopSamples.count >= 2 {
                    let n = max(1, vessel.loopSamples.count - 1)
                    let lift = SIMD3<Float>(1.0, 0.96, 0.86)
                    for k in 0..<n {
                        let progress = Float(k + 1) / Float(n)
                        let p0 = vessel.loopSamples[k]
                        let p1 = vessel.loopSamples[k + 1]
                        let col = vessel.rgb * (1.0 - 0.18 * progress) + lift * (0.18 * progress)
                        // Outer soft optical glow pass
                        append(p0, p1, 3.4 + 1.4 * progress, vessel.rgb, 0.09 + 0.16 * progress, 0.45)
                        // Crisp luminous core pass
                        append(p0, p1, 1.35 + 1.05 * progress, col, 0.34 + 0.60 * powf(progress, 0.72), 0.45 + 0.55 * progress)
                    }
                }
                if vessel.trail.count >= 2 {
                    let n = vessel.trail.count - 1
                    for k in 0..<n {
                        let frac = Float(1.0 - Double(k) / Double(n))
                        let fade = powf(frac, 1.65)
                        append(
                            vessel.trail[k],
                            vessel.trail[k + 1],
                            0.85 + 1.85 * fade,
                            vessel.rgb,
                            fade * 0.92,
                            0.90
                        )
                    }
                }
            } else if isStandby {
                // Detected live process without active turn: continuous subtle translucent trajectory.
                if vessel.loopSamples.count >= 2 {
                    let n = max(1, vessel.loopSamples.count - 1)
                    let width: Float = vessel.isDimmed ? 0.90 : 1.05
                    let baseAlpha: Float = vessel.isDimmed ? 0.03 : 0.10
                    for k in 0..<n {
                        let progress = Float(k + 1) / Float(n)
                        append(
                            vessel.loopSamples[k],
                            vessel.loopSamples[k + 1],
                            width,
                            vessel.rgb,
                            baseAlpha * (0.45 + 0.55 * progress),
                            0.04
                        )
                    }
                }
                if vessel.trail.count >= 2 {
                    let n = vessel.trail.count - 1
                    for k in 0..<n {
                        let frac = Float(1.0 - Double(k) / Double(n))
                        let fade = powf(frac, 1.9)
                        let alpha = fade * (vessel.isDimmed ? 0.05 : 0.16)
                        append(
                            vessel.trail[k],
                            vessel.trail[k + 1],
                            0.75 + 0.65 * fade,
                            vessel.rgb,
                            alpha,
                            0.08
                        )
                    }
                }
            } else {
                // Active / waiting / completed agent trajectory: continuous smooth anti-aliased arc (no dashed shimmer)
                if vessel.loopSamples.count >= 2 {
                    let n = max(1, vessel.loopSamples.count - 1)
                    let loopWidth: Float = vessel.isDimmed ? 0.95 : 1.15
                    let loopAlpha: Float = vessel.isDimmed ? 0.045 : (isDimState ? 0.14 : 0.22)
                    for k in 0..<n {
                        let progress = Float(k + 1) / Float(n)
                        append(
                            vessel.loopSamples[k],
                            vessel.loopSamples[k + 1],
                            loopWidth,
                            vessel.rgb,
                            loopAlpha * (0.35 + 0.65 * progress),
                            isDimState ? 0.04 : 0.10
                        )
                    }
                }
                if vessel.trail.count >= 2 {
                    let n = vessel.trail.count - 1
                    for k in 0..<n {
                        let frac = Float(1.0 - Double(k) / Double(n))
                        let fade = powf(frac, 1.85)
                        let baseAlpha: Float = isDimState ? 0.30 : (vessel.state == .completed ? 0.32 : 0.70)
                        let finalAlpha = fade * baseAlpha * (vessel.isDimmed ? 0.25 : 1.0)
                        let boost: Float = vessel.isDimmed ? 0.04 : (isDimState ? 0.12 : 0.50)
                        append(
                            vessel.trail[k],
                            vessel.trail[k + 1],
                            0.85 + 1.25 * fade,
                            vessel.rgb,
                            finalAlpha,
                            boost
                        )
                    }
                }
            }
        }

        _ = animTime
        return count
    }

    private func populateVesselBuffer(
        _ buffer: MTLBuffer,
        vessels: [AgentVesselPose],
        animTime: Double
    ) -> Int {
        let ptr = buffer.contents().bindMemory(to: VesselInstance.self, capacity: HeliosViewRenderTargets.maxVessels)
        let count = min(vessels.count, HeliosViewRenderTargets.maxVessels)
        // Slow, serene breathing rhythm (no harsh blinking)
        let breath = Float(0.5 + 0.5 * sin(animTime * 1.1))

        for i in 0..<count {
            let v = vessels[i]
            let isWorking = v.state == .working
            let pulse: Float
            let sizePx: Float
            if v.isHighlighted {
                sizePx = 14.5
                pulse = 0.90 + 0.14 * breath
            } else if v.isDimmed {
                sizePx = 8.0
                pulse = 0.18
            } else if v.state == .idle {
                sizePx = 7.6
                pulse = 0.22 + 0.04 * breath
            } else {
                sizePx = isWorking ? 11.0 : 9.5
                pulse = isWorking ? (0.80 + 0.18 * breath) : (v.state == .waiting || v.state == .error ? 0.48 : 0.28)
            }
            ptr[i] = VesselInstance(
                posAndSize: SIMD4<Float>(v.position.x, v.position.y, v.position.z, sizePx),
                colorAndPulse: SIMD4<Float>(v.rgb.x, v.rgb.y, v.rgb.z, pulse)
            )
        }
        return count
    }

    private func projectHeroOverlay(
        vessels: [AgentVesselPose],
        viewProj: simd_float4x4,
        viewSize: CGSize
    ) -> HeroOverlayFrame {
        guard viewSize.width > 1, viewSize.height > 1 else {
            return HeroOverlayFrame(labels: [], sunScreenPoint: nil)
        }

        var sunScreenPoint: CGPoint?
        let sunClip = viewProj * SIMD4<Float>(0, 0, 0, 1)
        if sunClip.w > 0.1 {
            let sunNdcX = sunClip.x / sunClip.w
            let sunNdcY = sunClip.y / sunClip.w
            if abs(sunNdcX) <= 1.5, abs(sunNdcY) <= 1.5 {
                let sunX = CGFloat(sunNdcX * 0.5 + 0.5) * viewSize.width
                let sunY = CGFloat(sunNdcY * 0.5 + 0.5) * viewSize.height
                sunScreenPoint = CGPoint(x: sunX, y: sunY)
            }
        }

        var labels: [HeroAgentLabel] = []
        labels.reserveCapacity(vessels.count)

        for v in vessels {
            let clip = viewProj * SIMD4<Float>(v.position.x, v.position.y, v.position.z, 1.0)
            guard clip.w > 0.1 else { continue }
            let ndcX = clip.x / clip.w
            let ndcY = clip.y / clip.w
            guard abs(ndcX) <= 1.05, abs(ndcY) <= 1.05 else { continue }

            let sx = CGFloat(ndcX * 0.5 + 0.5) * viewSize.width
            // AppKit view coordinates (origin at bottom-left, +Y upward)
            let sy = CGFloat(ndcY * 0.5 + 0.5) * viewSize.height

            let r = CGFloat(powf(max(0, v.rgb.x), 1.0 / 2.2))
            let g = CGFloat(powf(max(0, v.rgb.y), 1.0 / 2.2))
            let b = CGFloat(powf(max(0, v.rgb.z), 1.0 / 2.2))
            let text: String
            if v.isHighlighted {
                text = v.distanceMeters > 0
                    ? "\(v.label) · \(VoyageDistanceFormatter.format(meters: v.distanceMeters))"
                    : "\(v.label) · 待命"
            } else {
                text = v.label
            }
            labels.append(HeroAgentLabel(
                tool: v.tool,
                label: text,
                point: CGPoint(x: sx, y: sy),
                srgbRed: r,
                srgbGreen: g,
                srgbBlue: b,
                state: v.state,
                distanceMeters: v.distanceMeters,
                isHighlighted: v.isHighlighted,
                isDimmed: v.isDimmed
            ))
        }
        return HeroOverlayFrame(labels: labels, sunScreenPoint: sunScreenPoint)
    }
}

/// MainActor coordinator for camera state, preferences, Agent snapshots, and headline atlas updates.
/// All Metal rendering executes off-MainActor via `gpuContext` on per-display render queues.
@MainActor
final class HeliosMetalEngine {
    let device: MTLDevice
    let setupCommandQueue: MTLCommandQueue
    let gpuContext: HeliosGPUContext
    var isOperational: Bool { gpuContext.isOperational }

    private var currentHeadlineText: String = ThemePreferences.defaultHeadline
    private var showHeadline: Bool = true
    private var headlineAtlas: HeliosHeadlineAtlas?

    private(set) var cameraState: HeliosCameraState = HeliosCameraState.load()
    private var cameraObservers: [ObjectIdentifier: (HeliosCameraState) -> Void] = [:]
    private var cameraSaveDebounceTask: Task<Void, Never>?

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let setupQueue = device.makeCommandQueue()
        else { return nil }

        let initialCamera = HeliosCameraState.load()
        let initialAtlas = HeliosHeadlineTexture.build(
            device: device,
            commandQueue: setupQueue,
            text: ThemePreferences.defaultHeadline
        )
        guard let context = HeliosGPUContext(
            device: device,
            setupQueue: setupQueue,
            initialCamera: initialCamera,
            initialHeadlineAtlas: initialAtlas
        ) else { return nil }

        self.device = device
        self.setupCommandQueue = setupQueue
        self.cameraState = initialCamera
        self.headlineAtlas = initialAtlas
        self.gpuContext = context
    }

    // MARK: - Status & Camera State Sync

    func updateStatus(_ snapshot: AgentStatusSnapshot) {
        gpuContext.updateStatus(snapshot)
    }

    func setHighlightedAgent(_ tool: AgentToolKind?) {
        gpuContext.setHighlightedAgent(tool)
    }

    func updatePreferences(_ preferences: ThemePreferences) {
        showHeadline = preferences.showHeadline
        let nextHeadline = preferences.headlineText
        if showHeadline && (nextHeadline != currentHeadlineText || headlineAtlas == nil) {
            currentHeadlineText = nextHeadline
            headlineAtlas = HeliosHeadlineTexture.build(
                device: device,
                commandQueue: setupCommandQueue,
                text: nextHeadline
            )
        }
        gpuContext.updateHeadline(show: showHeadline, atlas: headlineAtlas)
    }

    func addCameraObserver(_ owner: AnyObject, handler: @escaping (HeliosCameraState) -> Void) {
        cameraObservers[ObjectIdentifier(owner)] = handler
    }

    func removeCameraObserver(_ owner: AnyObject) {
        cameraObservers.removeValue(forKey: ObjectIdentifier(owner))
    }

    func updateCamera(_ mutate: (inout HeliosCameraState) -> Void, persist: Bool = true) {
        mutate(&cameraState)
        gpuContext.updateCamera(cameraState)
        cameraSaveDebounceTask?.cancel()
        if persist {
            cameraState.save()
        } else {
            cameraSaveDebounceTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self else { return }
                self.cameraState.save()
            }
        }
        for handler in cameraObservers.values {
            handler(cameraState)
        }
    }

    func resetCamera() {
        updateCamera { state in
            state = .default
        }
    }

    func currentEffectiveCamera(now wallTime: TimeInterval = Date().timeIntervalSince1970) -> (zoom: Float, yawDeg: Float, pitchDeg: Float) {
        cameraState.effective(at: wallTime)
    }
}

private extension simd_float4x4 {
    init(translation t: SIMD3<Float>) {
        self = simd_float4x4(
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(t.x, t.y, t.z, 1)
        )
    }

    init(scale s: Float) {
        self = simd_float4x4(
            SIMD4<Float>(s, 0, 0, 0),
            SIMD4<Float>(0, s, 0, 0),
            SIMD4<Float>(0, 0, s, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )
    }

    init(rotationY angle: Float) {
        let c = cos(angle), s = sin(angle)
        self = simd_float4x4(
            SIMD4<Float>(c, 0, -s, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(s, 0, c, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )
    }

    init(rotationZ angle: Float) {
        let c = cos(angle), s = sin(angle)
        self = simd_float4x4(
            SIMD4<Float>(c, s, 0, 0),
            SIMD4<Float>(-s, c, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )
    }
}
