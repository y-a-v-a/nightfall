import CoreGraphics
import Foundation
import ImageIO
import Metal
import Nightfall
import simd
import UniformTypeIdentifiers

/// Procedural texture helpers. Everything is generated in code; nothing is downloaded.
/// Pixel functions receive texel-centre coordinates in [0, 1) and run in parallel by row.
package enum TextureGen {
    /// RGBA8 colour texture. `f` returns linear RGBA; stored as sRGB when `srgb`.
    package static func color(name: String, width: Int, height: Int? = nil, srgb: Bool = true, mipmaps: Bool = true,
                      _ f: (Float, Float) -> SIMD4<Float>) -> TextureAsset {
        let h = height ?? width
        var pixels = [UInt8](repeating: 0, count: width * h * 4)
        pixels.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let v = (Float(y) + 0.5) / Float(h)
                for x in 0..<width {
                    let u = (Float(x) + 0.5) / Float(width)
                    var c = simd_clamp(f(u, v), SIMD4(repeating: 0), SIMD4(repeating: 1))
                    if srgb { c = SIMD4(ColorMath.linearToSrgb(c.x), ColorMath.linearToSrgb(c.y), ColorMath.linearToSrgb(c.z), c.w) }
                    let i = (y * width + x) * 4
                    base[i] = UInt8(c.x * 255 + 0.5)
                    base[i + 1] = UInt8(c.y * 255 + 0.5)
                    base[i + 2] = UInt8(c.z * 255 + 0.5)
                    base[i + 3] = UInt8(c.w * 255 + 0.5)
                }
            }
        }
        return TextureAsset(name: name, width: width, height: h, format: srgb ? .rgba8Unorm_srgb : .rgba8Unorm,
                            pixels: pixels, generateMipmaps: mipmaps)
    }

    /// ORM texture: r = occlusion, g = roughness multiplier, b = metallic multiplier.
    package static func orm(name: String, width: Int, height: Int? = nil, _ f: (Float, Float) -> SIMD3<Float>) -> TextureAsset {
        color(name: name, width: width, height: height, srgb: false) { u, v in SIMD4(f(u, v), 1) }
    }

    /// Tangent-space normal map from a height function (height in metres,
    /// `texelSize` = metres per texel). The height function should tile for tiling textures.
    package static func normalMap(name: String, width: Int, height: Int? = nil, texelSize: Float, strength: Float = 1,
                          _ heightAt: (Float, Float) -> Float) -> TextureAsset {
        let h = height ?? width
        var heights = [Float](repeating: 0, count: width * h)
        heights.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let v = (Float(y) + 0.5) / Float(h)
                for x in 0..<width { base[y * width + x] = heightAt((Float(x) + 0.5) / Float(width), v) }
            }
        }
        var pixels = [UInt8](repeating: 255, count: width * h * 4)
        for y in 0..<h {
            for x in 0..<width {
                let xl = heights[y * width + (x + width - 1) % width], xr = heights[y * width + (x + 1) % width]
                // Texture v grows downwards in the image; uv v (metres) grows with image rows in MeshBuilder's
                // conventions, so +v is +row here.
                let yd = heights[((y + h - 1) % h) * width + x], yu = heights[((y + 1) % h) * width + x]
                let dx = (xr - xl) / (2 * texelSize) * strength
                let dy = (yu - yd) / (2 * texelSize) * strength
                let n = simd_normalize(SIMD3<Float>(-dx, -dy, 1))
                let i = (y * width + x) * 4
                pixels[i] = UInt8((n.x * 0.5 + 0.5) * 255 + 0.5)
                pixels[i + 1] = UInt8((n.y * 0.5 + 0.5) * 255 + 0.5)
                pixels[i + 2] = UInt8((n.z * 0.5 + 0.5) * 255 + 0.5)
            }
        }
        return TextureAsset(name: name, width: width, height: h, format: .rgba8Unorm, pixels: pixels)
    }

    /// Half-float RGBA texture from linear floats (HDR emission, the city map). `rgb` has width × height entries.
    package static func hdr(name: String, width: Int, height: Int, rgb: [SIMD3<Float>], mipmaps: Bool = false) -> TextureAsset {
        var halves = [Float16](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            halves[i * 4] = Float16(rgb[i].x)
            halves[i * 4 + 1] = Float16(rgb[i].y)
            halves[i * 4 + 2] = Float16(rgb[i].z)
            halves[i * 4 + 3] = 1
        }
        let bytes = halves.withUnsafeBytes { Array($0) }
        return TextureAsset(name: name, width: width, height: height, format: .rgba16Float, pixels: bytes, generateMipmaps: mipmaps)
    }

    // MARK: Debug output

    /// Writes an 8-bit texture (or a tone-mapped HDR one) to a PNG, for checking generated maps by eye.
    package static func writePNG(_ asset: TextureAsset, to path: String, hdrScale: Float = 1) {
        guard case .pixels(let src) = asset.source else { return }
        var rgba = [UInt8](repeating: 255, count: asset.width * asset.height * 4)
        switch asset.format {
        case .rgba16Float:
            src.withUnsafeBytes { raw in
                let h = raw.bindMemory(to: Float16.self)
                for i in 0..<(asset.width * asset.height) {
                    for c in 0..<3 {
                        let v = Float(h[i * 4 + c]) * hdrScale
                        let mapped = v / (1 + v)
                        rgba[i * 4 + c] = UInt8(ColorMath.linearToSrgb(mapped) * 255)
                    }
                }
            }
        default:
            rgba = src
        }
        writeRGBA(rgba, width: asset.width, height: asset.height, to: path)
    }

    package static func writeRGBA(_ rgba: [UInt8], width: Int, height: Int, to path: String) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}
