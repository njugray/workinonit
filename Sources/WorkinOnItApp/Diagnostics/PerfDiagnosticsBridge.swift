import AppKit
import Foundation
import Metal
import WorkinOnItCore

/// Zero-coupling facade between the main app and the pre-release performance diagnostics collector.
/// When compiled for public releases (without `-DENABLE_PERF_DIAGNOSTICS`), every entry point
/// compiles away to an empty no-op and no diagnostic code or UI is bundled into the binary.
enum PerfDiagnosticsBridge {
    #if ENABLE_PERF_DIAGNOSTICS
    static let isCompiledIn = true
    #else
    static let isCompiledIn = false
    #endif

    @MainActor
    @inline(__always)
    static func attachMenuItems(to menu: NSMenu) {
        #if ENABLE_PERF_DIAGNOSTICS
        PerfDiagnosticsController.shared.attachMenuItems(to: menu)
        #else
        _ = menu
        #endif
    }

    @MainActor
    @inline(__always)
    static func handleScreensaverStarted(topology: DisplayTopology) {
        #if ENABLE_PERF_DIAGNOSTICS
        PerfDiagnosticsController.shared.handleScreensaverStarted(topology: topology)
        #else
        _ = topology
        #endif
    }

    @MainActor
    @inline(__always)
    static func handleScreensaverTopologyChanged(_ topology: DisplayTopology) {
        #if ENABLE_PERF_DIAGNOSTICS
        PerfDiagnosticsController.shared.handleScreensaverTopologyChanged(topology)
        #else
        _ = topology
        #endif
    }

    @MainActor
    @inline(__always)
    static func handleScreensaverStopped() {
        #if ENABLE_PERF_DIAGNOSTICS
        PerfDiagnosticsController.shared.handleScreensaverStopped()
        #endif
    }

    @MainActor
    @inline(__always)
    static func recordSkippedFrame(
        displayID: String,
        isHero: Bool,
        pixelWidth: Int,
        pixelHeight: Int
    ) {
        #if ENABLE_PERF_DIAGNOSTICS
        PerfDiagnosticsController.shared.recordSkippedFrame(
            displayID: displayID,
            isHero: isHero,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
        #else
        _ = (displayID, isHero, pixelWidth, pixelHeight)
        #endif
    }

    @MainActor
    @inline(__always)
    static func attachFrameProbe(
        to commandBuffer: MTLCommandBuffer,
        device: MTLDevice,
        displayID: String,
        isHero: Bool,
        pixelWidth: Int,
        pixelHeight: Int,
        submitUptime: TimeInterval,
        autoRotate: Bool,
        zoom: Float,
        vesselCount: Int
    ) {
        #if ENABLE_PERF_DIAGNOSTICS
        PerfDiagnosticsController.shared.attachFrameProbe(
            to: commandBuffer,
            device: device,
            displayID: displayID,
            isHero: isHero,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            submitUptime: submitUptime,
            autoRotate: autoRotate,
            zoom: zoom,
            vesselCount: vesselCount
        )
        #else
        _ = (commandBuffer, device, displayID, isHero, pixelWidth, pixelHeight, submitUptime, autoRotate, zoom, vesselCount)
        #endif
    }
}
