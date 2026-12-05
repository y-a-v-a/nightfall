import Foundation
import Metal
import Nightfall
import simd
@testable import StahlHouse
import XCTest

/// Renders the real `stahl` scene headlessly at low resolution through every pass
/// and checks that the passes are wired together: no NaNs, a lit picture, every
/// pass output non-neutral, and the passes that draw into scene colour visibly
/// changing it. These catch wiring mistakes that compile and run but silently
/// do nothing (an unbound buffer, a pass in the wrong order, a surface kind a
/// pass skips).
final class StahlSmokeTests: XCTestCase {
    private static let size = SIMD2(320, 180)

    private struct Fixture {
        let context: RenderContext
        let renderer: Renderer
        let scene: Scene
        let target: MTLTexture
        let cameras: [String: Camera]
    }

    private func makeFixture() throws -> Fixture {
        let context = try RenderContext()
        // The same sub-pixel jitter every frame: otherwise sub-pixel emitters (the 121,000-nit
        // downlight lenses) are hit or missed from frame to frame, which swamps the on/off
        // comparisons below.
        var settings = RenderSettings.high
        settings.upscaling.jitterSequenceLength = 1
        // One render scale whatever the GPU load: the on/off comparisons must not depend on it.
        settings.dynamicResolution.enabled = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 30.0
        let provider = StahlScene(config: StahlConfig())
        let scene = try provider.makeScene()
        // The clear night has no clouds; give the cloud layer something to draw.
        scene.environment.clouds.coverage = 0.5
        let target = try ImageExport.makeTarget(context: context, width: Self.size.x, height: Self.size.y)
        return Fixture(context: context, renderer: renderer, scene: scene, target: target, cameras: provider.cameras)
    }

    private func render(_ f: Fixture, camera: String, frames: Int) throws {
        let cam = try XCTUnwrap(f.cameras[camera])
        for _ in 0..<frames { try f.renderer.render(scene: f.scene, camera: cam, to: f.target) }
        f.renderer.waitUntilIdle()
    }

    func testStahlFrameIsWiredTogether() throws {
        let f = try makeFixture()
        try render(f, camera: "shulman", frames: 8)

        // A lit picture without NaNs or infinities in HDR colour.
        for key in [TextureKey.sceneColor, .resolved] {
            let t = try TextureProbe.read(f.renderer.resources.texture(key), context: f.context)
            XCTAssertEqual(t.nonFinite, 0, "\(key.rawValue) has \(t.nonFinite) NaN/Inf values")
        }
        let image = try ImageExport.read(f.target, context: f.context)
        var sum = 0
        for i in stride(from: 0, to: image.pixels.count, by: 4) {
            sum += Int(image.pixels[i]) + Int(image.pixels[i + 1]) + Int(image.pixels[i + 2])
        }
        let mean = Double(sum) / Double(image.width * image.height * 3)
        XCTAssertGreaterThan(mean, 10, "the final image is (nearly) black")

        // Every pass output varies over the frame: a disabled or unwired pass
        // leaves its neutral constant (writeNeutral) or its clear value.
        let outputs: [(TextureKey, String)] = [
            (.directDiffuse, "DeferredLighting"), (.shadowMask, "Shadow"), (.giDiffuse, "DiffuseGI"),
            (.reflections, "Reflection"), (.skyViewLUT, "Sky"), (.cloudLayer, "Cloud"),
            (.fogFarScatter, "VolumetricFog (far)"), (.fogFarTransmittance, "VolumetricFog (far)"),
            (.distantLightsPanorama, "DistantLightsPanorama"), (.bloomPyramid, "Bloom"),
        ]
        for (key, pass) in outputs {
            let t = try TextureProbe.read(f.renderer.resources.texture(key), context: f.context)
            XCTAssertEqual(t.nonFinite, 0, "\(key.rawValue) (\(pass)) has NaN/Inf values")
            XCTAssertGreaterThan(t.distinctValues, 1, "\(key.rawValue) is constant: \(pass) produced neutral output")
        }

        // Passes that draw into scene colour: turning each off must change the
        // picture by clearly more than frame-to-frame noise.
        // The lights are drawn after the temporal resolve, into `resolved` (atmosphere round 2).
        try assertPassChangesSceneColor(DistantLightsPass.self, f, camera: "shulman", texture: .resolved)
        try assertPassChangesSceneColor(TransparentPass.self, f, camera: "shulman")
        try assertPassChangesSceneColor(VolumetricFogPass.self, f, camera: "skyline")
        try assertPassChangesSceneColor(WaterPass.self, f, camera: "pool")
    }

    /// Mean relative difference of scene colour between pass on and pass off,
    /// compared with the difference between two pass-on renders (the noise floor).
    private func assertPassChangesSceneColor<T: RenderPass>(_ type: T.Type, _ f: Fixture, camera: String,
                                                          texture key: TextureKey = .sceneColor,
                                                          file: StaticString = #filePath, line: UInt = #line) throws {
        let pass = try XCTUnwrap(f.renderer.pass(type), file: file, line: line)
        // Luminance capped at 100 nits (so a few emitter pixels cannot dominate) and averaged
        // over 8x8 blocks (so per-pixel GI and shadow noise averages out).
        func capture() throws -> [Float] {
            try render(f, camera: camera, frames: 4)
            let texture = f.renderer.resources.texture(key)
            let lum = try TextureProbe.read(texture, context: f.context).luminance
            let w = texture.width, h = texture.height, bw = w / 8, bh = h / 8
            var blocks = [Float](repeating: 0, count: bw * bh)
            for y in 0..<(bh * 8) {
                for x in 0..<(bw * 8) where lum[y * w + x].isFinite {
                    blocks[(y / 8) * bw + x / 8] += min(lum[y * w + x], 100) / 64
                }
            }
            return blocks
        }
        try render(f, camera: camera, frames: 4)
        let a = try capture()
        let b = try capture()
        pass.isEnabled = false
        defer { pass.isEnabled = true }
        let off = try capture()
        func difference(_ x: [Float], _ y: [Float]) -> Double {
            var d = 0.0, s = 0.0
            for i in x.indices where x[i].isFinite && y[i].isFinite {
                d += Double(abs(x[i] - y[i]))
                s += Double(x[i] + y[i]) * 0.5
            }
            return s > 0 ? d / s : 0
        }
        let noise = difference(a, b), effect = difference(a, off)
        XCTAssertGreaterThan(effect, max(noise * 3, 0.01),
                             "\(pass.name) does not visibly change scene colour on \(camera) (effect \(effect), noise \(noise))",
                             file: file, line: line)
    }
}

/// Reads a 2D texture (any colour format the renderer uses) back as floats.
enum TextureProbe {
    struct Result {
        var values: [SIMD4<Float>]
        var nonFinite: Int { values.reduce(0) { $0 + (($1.x.isFinite && $1.y.isFinite && $1.z.isFinite && $1.w.isFinite) ? 0 : 1) } }
        /// Distinct values among (at most) 65,536 texels spread over the whole texture.
        var distinctValues: Int {
            let step = max(1, values.count >> 16)
            return Set(stride(from: 0, to: values.count, by: step).map { "\(values[$0])" }).count
        }
        var luminance: [Float] { values.map { 0.2126 * $0.x + 0.7152 * $0.y + 0.0722 * $0.z } }
    }

    static func read(_ texture: MTLTexture, context: RenderContext) throws -> Result {
        let w = texture.width, h = texture.height
        let bytesPerPixel: Int
        switch texture.pixelFormat {
        case .rgba32Float: bytesPerPixel = 16
        case .rgba16Float, .rg32Float: bytesPerPixel = 8
        case .rg11b10Float, .rgba8Unorm, .rgba8Unorm_srgb, .rg16Float, .r32Float: bytesPerPixel = 4
        case .r16Float: bytesPerPixel = 2
        default: throw XCTSkip("TextureProbe: unsupported format \(texture.pixelFormat.rawValue)")
        }
        let rowBytes = w * bytesPerPixel
        let buffer = try XCTUnwrap(context.device.makeBuffer(length: rowBytes * h, options: .storageModeShared))
        let cb = try context.makeCommandBuffer(label: "TextureProbe")
        let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let raw = buffer.contents()
        var values = [SIMD4<Float>](repeating: .zero, count: w * h)
        for i in 0..<(w * h) {
            let p = raw + i * bytesPerPixel
            switch texture.pixelFormat {
            case .rgba32Float:
                let f = p.assumingMemoryBound(to: Float.self)
                values[i] = SIMD4(f[0], f[1], f[2], f[3])
            case .rg32Float:
                let f = p.assumingMemoryBound(to: Float.self)
                values[i] = SIMD4(f[0], f[1], 0, 1)
            case .r32Float:
                values[i] = SIMD4(p.assumingMemoryBound(to: Float.self)[0], 0, 0, 1)
            case .rgba16Float:
                let f = p.assumingMemoryBound(to: Float16.self)
                values[i] = SIMD4(Float(f[0]), Float(f[1]), Float(f[2]), Float(f[3]))
            case .rg16Float:
                let f = p.assumingMemoryBound(to: Float16.self)
                values[i] = SIMD4(Float(f[0]), Float(f[1]), 0, 1)
            case .r16Float:
                values[i] = SIMD4(Float(p.assumingMemoryBound(to: Float16.self)[0]), 0, 0, 1)
            case .rg11b10Float:
                let v = p.assumingMemoryBound(to: UInt32.self)[0]
                values[i] = SIMD4(small(v & 0x7FF, mantissaBits: 6), small((v >> 11) & 0x7FF, mantissaBits: 6),
                                  small(v >> 22, mantissaBits: 5), 1)
            default:
                let b = p.assumingMemoryBound(to: UInt8.self)
                values[i] = SIMD4(Float(b[0]), Float(b[1]), Float(b[2]), Float(b[3])) / 255
            }
        }
        return Result(values: values)
    }

    /// Unsigned small float (5-bit exponent, bias 15) as in rg11b10Float.
    private static func small(_ bits: UInt32, mantissaBits: UInt32) -> Float {
        let m = Float(bits & ((1 << mantissaBits) - 1)) / Float(1 << mantissaBits)
        let e = Int(bits >> mantissaBits)
        if e == 31 { return m == 0 ? .infinity : .nan }
        if e == 0 { return m * pow(2, -14) }
        return (1 + m) * pow(2, Float(e - 15))
    }
}
