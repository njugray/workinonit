import AppKit
import CoreText
import Foundation
import Metal
import WorkinOnItCore

/// Mipmapped CoreText vector glyph atlas for native Metal optical headline rendering.
struct HeliosHeadlineAtlas: @unchecked Sendable {
    let texture: MTLTexture
    let glyphMinV: Float
    let glyphMaxV: Float
    let aspect: Float
}

/// Rasterizes arbitrary Chinese/English custom headline text via CoreText into a mipmapped
/// Retina RGBA8 atlas so `HeliosShaders.metal` can render crisp Eclipse Gold gradients
/// and soft mip-sampled ambient separation without AppKit layer overlays.
@MainActor
enum HeliosHeadlineTexture {
    static let texWidth = 2048
    static let texHeight = 320

    static func build(
        device: MTLDevice,
        commandQueue: MTLCommandQueue,
        text: String
    ) -> HeliosHeadlineAtlas? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? ThemePreferences.defaultHeadline : trimmed

        var fontPx: CGFloat = 152
        var finalLine: CTLine?
        var finalAscent: CGFloat = 0
        var finalDescent: CGFloat = 0

        let maxLineWidth = CGFloat(texWidth - 96)
        while fontPx >= 56 {
            let kern = fontPx * 0.055
            let font = NSFont.systemFont(ofSize: fontPx, weight: .thin)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1),
                .kern: NSNumber(value: Double(kern)),
            ]
            let attrStr = NSAttributedString(string: resolved, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            finalLine = line
            finalAscent = ascent
            finalDescent = descent
            if CGFloat(width) <= maxLineWidth || fontPx <= 56 {
                break
            }
            fontPx -= 6
        }

        guard let line = finalLine else { return nil }

        let bytesPerRow = texWidth * 4
        guard let ctx = CGContext(
            data: nil,
            width: texWidth,
            height: texHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let baseAddress = ctx.data else {
            return nil
        }

        ctx.clear(CGRect(x: 0, y: 0, width: texWidth, height: texHeight))
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldSmoothFonts(false)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.textMatrix = .identity

        let lineHeight = finalAscent + finalDescent
        let baselineY = (CGFloat(texHeight) - lineHeight) * 0.5 + finalDescent
        ctx.textPosition = CGPoint(x: 40, y: baselineY)
        CTLineDraw(line, ctx)

        let h = CGFloat(texHeight)
        let glyphMinV = max(0.02, Float((h - (baselineY + finalAscent)) / h))
        let glyphMaxV = min(0.98, Float((h - (baselineY - finalDescent)) / h))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: texWidth,
            height: texHeight,
            mipmapped: true
        )
        desc.usage = [.shaderRead]
        desc.storageMode = device.hasUnifiedMemory ? .shared : .managed

        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        texture.label = "Helios Headline Atlas"
        texture.replace(
            region: MTLRegionMake2D(0, 0, texWidth, texHeight),
            mipmapLevel: 0,
            withBytes: baseAddress,
            bytesPerRow: bytesPerRow
        )

        if let cmdBuf = commandQueue.makeCommandBuffer(),
           let blit = cmdBuf.makeBlitCommandEncoder() {
            blit.label = "Helios Headline Mipmaps"
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            cmdBuf.commit()
            cmdBuf.waitUntilCompleted()
        }

        return HeliosHeadlineAtlas(
            texture: texture,
            glyphMinV: glyphMinV,
            glyphMaxV: glyphMaxV,
            aspect: Float(texWidth) / Float(texHeight)
        )
    }
}
