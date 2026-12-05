import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// Reads back 8-bit colour textures and writes PNGs (headless renders, screenshots, tests).
public enum ImageExport {
    /// An 8-bit RGBA image in memory, rows top to bottom.
    public struct Image {
        public var width: Int
        public var height: Int
        /// RGBA, 4 bytes per pixel, sRGB-encoded when read from an sRGB texture.
        public var pixels: [UInt8]

        public init(width: Int, height: Int, pixels: [UInt8]) {
            self.width = width
            self.height = height
            self.pixels = pixels
        }

        public func pixel(x: Int, y: Int) -> SIMD4<UInt8> {
            let i = (y * width + x) * 4
            return SIMD4(pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
        }
    }

    /// Makes a texture suitable as an off-screen render target that can be read back.
    public static func makeTarget(context: RenderContext, width: Int, height: Int,
                                  format: MTLPixelFormat = .rgba8Unorm_srgb) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return try context.makeTexture(d, label: "Offscreen target")
    }

    /// Copies an 8-bit RGBA/BGRA texture to the CPU (waits for the GPU).
    public static func read(_ texture: MTLTexture, context: RenderContext) throws -> Image {
        let isBGRA: Bool
        switch texture.pixelFormat {
        case .bgra8Unorm, .bgra8Unorm_srgb: isBGRA = true
        case .rgba8Unorm, .rgba8Unorm_srgb: isBGRA = false
        default: throw NightfallError.unsupported("readback of \(texture.pixelFormat)")
        }
        let w = texture.width, h = texture.height
        let rowBytes = w * 4
        let buffer = try context.makeBuffer(length: rowBytes * h, label: "Readback")
        let cb = try context.makeCommandBuffer(label: "Readback")
        guard let blit = cb.makeBlitCommandEncoder() else { throw NightfallError.resourceCreationFailed("blit encoder") }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw NightfallError.io("readback failed: \(error)") }
        var pixels = [UInt8](repeating: 0, count: rowBytes * h)
        pixels.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(start: buffer.contents(), count: rowBytes * h)) }
        if isBGRA {
            for i in stride(from: 0, to: pixels.count, by: 4) { pixels.swapAt(i, i + 2) }
        }
        return Image(width: w, height: h, pixels: pixels)
    }

    /// Writes an 8-bit sRGB PNG.
    public static func writePNG(_ image: Image, to url: URL) throws {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(image.pixels) as CFData),
              let cg = CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: image.width * 4, space: space,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NightfallError.io("cannot create PNG at \(url.path)")
        }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { throw NightfallError.io("cannot write PNG at \(url.path)") }
    }

    public static func writePNG(_ texture: MTLTexture, to url: URL, context: RenderContext) throws {
        try writePNG(read(texture, context: context), to: url)
    }
}
