import XCTest
import Metal
import simd
@testable import Nightfall

// MARK: - Harness

/// Replaces an image in the post chain with a known one: copies a CPU-made
/// rgba16Float image (output size) into `postColor` every frame. Inserted into
/// the default pass list in front of a chosen pass.
final class KnownImagePass: RenderPass {
    let name = "KnownImage"
    var isEnabled = true
    /// Scene-linear colour (nits) of each output pixel, row-major.
    var image: (_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> SIMD3<Float>
    private var source: MTLTexture?

    init(_ image: @escaping (_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> SIMD3<Float>) { self.image = image }

    func resize(context: RenderContext, resources: FrameResources) throws {}

    /// Rebuilds the source on the next frame (after `image` changed).
    func invalidate() { source = nil }

    func execute(frame: FrameContext) throws {
        let size = frame.outputSize
        if source == nil || source!.width != size.x || source!.height != size.y {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: size.x, height: size.y, mipmapped: false)
            d.usage = [.shaderRead]
            d.storageMode = .shared
            let t = try XCTUnwrap(frame.device.makeTexture(descriptor: d))
            var halfs = [Float16](repeating: 1, count: size.x * size.y * 4)
            for y in 0..<size.y {
                for x in 0..<size.x {
                    let c = image(x, y, size.x, size.y)
                    let i = (y * size.x + x) * 4
                    halfs[i] = Float16(c.x); halfs[i + 1] = Float16(c.y); halfs[i + 2] = Float16(c.z)
                }
            }
            halfs.withUnsafeBytes { raw in
                t.replace(region: MTLRegionMake2D(0, 0, size.x, size.y), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: size.x * 8)
            }
            source = t
        }
        let blit = try frame.makeBlitEncoder("knownImage")
        blit.copy(from: source!, to: frame.resources.texture(.postColor))
        blit.endEncoding()
    }
}

enum PostHarness {
    /// A renderer whose post chain sees `pass`'s image as postColor, from the pass `before` on.
    static func renderer<T: RenderPass>(context: RenderContext, settings: RenderSettings, inject pass: RenderPass,
                                        before: T.Type) throws -> Renderer {
        var passes = try Renderer.makeDefaultPasses(context: context)
        let index = try XCTUnwrap(passes.firstIndex { $0 is T })
        passes.insert(pass, at: index)
        let renderer = try Renderer(context: context, settings: settings, passes: passes)
        renderer.fixedTimeStep = 1.0 / 60.0
        return renderer
    }

    /// Settings with every display-side effect that is not under test turned off.
    static func plainSettings() -> RenderSettings {
        var s = RenderSettings.high
        s.dynamicResolution.enabled = false
        s.post.bloom = false
        s.post.lens = false
        s.post.vignette = 0
        s.post.grain = 0
        s.post.dither = false
        s.post.gradeIntensity = 0
        s.upscaling.sharpness = 0
        return s
    }

    /// A dim grey floor: the scene's own picture does not matter where `KnownImagePass` replaces it.
    static func emptyScene() -> Scene {
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(20, 20)).mesh(name: "ground", material: grey)))
        scene.environment.fog.density = 0
        return scene
    }

    /// One context for the whole test run (shader compilation is the slow part).
    static let sharedContext: RenderContext? = try? RenderContext()
    static func context() throws -> RenderContext { try XCTUnwrap(sharedContext) }

    static func camera() -> Camera {
        var c = Camera.lookingAt(eye: SIMD3(0, 1, 0), target: SIMD3(0, 1, -10))
        c.iso = 400
        return c
    }

    /// Reads an rgba16Float texture as floats (rgba, row-major).
    static func readFloats(_ texture: MTLTexture, context: RenderContext) throws -> [Float] {
        let w = texture.width, h = texture.height, rowBytes = w * 8
        let buffer = try context.makeBuffer(length: rowBytes * h, label: "readback")
        let cb = try context.makeCommandBuffer(label: "readback")
        let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let values = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: Float16.self), count: w * h * 4)
        return values.map { Float($0) }
    }

    static func srgbToLinear(_ v: Float) -> Float { ColorMath.srgbToLinear(v) }
}

// MARK: - Output: middle grey in SDR and EDR

final class OutputMiddleGreyTests: XCTestCase {
    /// Display-linear colour (1 = SDR white) of a uniform scene colour that exposes to `exposed`.
    private func displayLinear(exposed: SIMD3<Float>, configure: (inout RenderSettings) -> Void) throws -> SIMD3<Float> {
        let context = try PostHarness.context()
        var settings = PostHarness.plainSettings()
        configure(&settings)
        let camera = PostHarness.camera()
        let nits = exposed / camera.exposure
        let renderer = try PostHarness.renderer(context: context, settings: settings, inject: KnownImagePass { _, _, _, _ in nits },
                                                before: OutputPass.self)
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 36, format: .rgba16Float)
        for _ in 0..<2 { try renderer.render(scene: PostHarness.emptyScene(), camera: camera, to: target) }
        renderer.waitUntilIdle()
        let v = try PostHarness.readFloats(target, context: context)
        let i = (18 * 64 + 32) * 4
        let c = SIMD3(v[i], v[i + 1], v[i + 2])
        // SDR float targets get sRGB-encoded values; EDR gets linear.
        return settings.post.edr ? c : SIMD3(PostHarness.srgbToLinear(c.x), PostHarness.srgbToLinear(c.y), PostHarness.srgbToLinear(c.z))
    }

    /// Middle grey lands at the same absolute display level in SDR and in EDR (headroom 4), for
    /// every tone mapper, with and without the night-film grade. ACES in EDR used to come out
    /// at four times the SDR level (two stops over), and the EDR grade treated mid-tones as shadow.
    func testMiddleGreyIsTheSameInSDRAndEDR() throws {
        for mapper in [RenderSettings.Post.ToneMapper.agx, .aces, .clamp] {
            for grade: Float in [0, 1] {
                for exposed: Float in [0.18, 0.05] {
                    let e = SIMD3<Float>(repeating: exposed)
                    let sdr = try displayLinear(exposed: e) { $0.post.toneMapper = mapper; $0.post.gradeIntensity = grade }
                    let edr = try displayLinear(exposed: e) {
                        $0.post.toneMapper = mapper; $0.post.gradeIntensity = grade
                        $0.post.edr = true; $0.post.edrHeadroom = 4
                    }
                    let what = "\(mapper) grade \(grade) exposed \(exposed): SDR \(sdr) EDR \(edr)"
                    XCTAssertGreaterThan(sdr.y, 0.01, what)
                    // AgX's EDR curve differs from SDR away from middle grey (it is solved for the headroom).
                    let tolerance: Float = mapper == .agx && exposed != 0.18 ? 0.12 : 0.03
                    for k in 0..<3 { XCTAssertEqual(edr[k] / sdr[k], 1, accuracy: tolerance, what) }
                }
            }
        }
    }
}
