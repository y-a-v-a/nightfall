import XCTest
import Metal
import simd
import Nightfall

/// Photometric checks of the atmosphere group: the urban sky glow must come
/// from the city emission map and land in the range measured over real
/// cities; the fog and cloud passes must run with and without their inputs.
final class AtmosphereTests: XCTestCase {
    /// A night scene over a 30 × 30 km city of 0.4 nits average upward
    /// luminance (a dense city), 3 km south of a camera 180 m above it.
    static func makeCityScene(withMap: Bool = true) -> Scene {
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.05, 0.05, 0.05), roughness: 0.9))
        let ground = scene.add(MeshBuilder.plane(size: SIMD2(40, 40)).mesh(name: "ground", material: grey))
        scene.addInstance(of: ground, transform: simd_float4x4(translation: SIMD3(0, 236, 0)))
        let n = 256
        var halves = [Float16](repeating: 0, count: n * n * 4)
        let bmin = SIMD2<Float>(-30_000, -40_000), bmax = SIMD2<Float>(30_000, 20_000)
        for j in 0..<n {
            for i in 0..<n {
                let x = bmin.x + (Float(i) + 0.5) / Float(n) * (bmax.x - bmin.x)
                let z = bmin.y + (Float(j) + 0.5) / Float(n) * (bmax.y - bmin.y)
                let inCity = abs(x) < 15_000 && z < -3_000 && z > -33_000
                let v: Float = inCity ? 0.4 : 0
                let k = (j * n + i) * 4
                halves[k] = Float16(v * 1.3); halves[k + 1] = Float16(v * 0.95); halves[k + 2] = Float16(v * 0.6); halves[k + 3] = 1
            }
        }
        let map = scene.add(TextureAsset(name: "city", width: n, height: n, format: .rgba16Float,
                                         pixels: halves.withUnsafeBytes { Array($0) }))
        var env = scene.environment
        env.moon.illuminance = 0.05
        env.moon.direction = simd_normalize(SIMD3(0.3, 0.6, 0.7))   // behind the camera
        env.clouds.coverage = 0.3
        env.fog.density = 0.00006
        env.fog.heightFalloff = 0.0012
        env.fog.baseHeight = 60
        env.fog.marineLayerDensity = 0.00009
        env.fog.marineLayerTop = 150
        if withMap {
            env.cityEmissionMap = map
            env.cityEmissionBoundsMin = bmin
            env.cityEmissionBoundsMax = bmax
            env.cityEmissionHeight = 60
        }
        scene.environment = env
        return scene
    }

    /// Reads an rgba16Float texture back as floats.
    static func readHalf(_ texture: MTLTexture, context: RenderContext) throws -> [SIMD4<Float>] {
        let w = texture.width, h = texture.height
        let buffer = try context.makeBuffer(length: w * h * 8, label: "readback")
        let cb = try context.makeCommandBuffer(label: "readback")
        let blit = cb.makeBlitCommandEncoder()!
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: w * 8, destinationBytesPerImage: w * h * 8)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let p = buffer.contents().bindMemory(to: Float16.self, capacity: w * h * 4)
        return (0..<(w * h)).map { SIMD4(Float(p[$0 * 4]), Float(p[$0 * 4 + 1]), Float(p[$0 * 4 + 2]), Float(p[$0 * 4 + 3])) }
    }

    /// Sky-view LUT luminance (nits) towards an azimuth (radians from -Z towards +X) and elevation.
    static func lutLuminance(_ lut: [SIMD4<Float>], width: Int, height: Int, azimuth: Float, elevation: Float) -> Float {
        let u = (azimuth / (2 * .pi)).truncatingRemainder(dividingBy: 1)
        let v = 0.5 - 0.5 * (elevation < 0 ? -1 : 1) * sqrt(abs(elevation) / (.pi / 2))
        let x = min(width - 1, max(0, Int(u * Float(width))))
        let y = min(height - 1, max(0, Int(v * Float(height))))
        let c = lut[y * width + x]
        return simd_dot(SIMD3(c.x, c.y, c.z), SIMD3(0.2126, 0.7152, 0.0722))
    }

    func renderLUT(scene: Scene) throws -> (lut: [SIMD4<Float>], width: Int, height: Int) {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .high)
        renderer.fixedTimeStep = 1.0 / 60.0
        let camera = Camera.lookingAt(eye: SIMD3(0, 240, 0), target: SIMD3(0, 238, -100))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let tex = renderer.resources.texture(.skyViewLUT)
        return (try Self.readHalf(tex, context: context), tex.width, tex.height)
    }

    func testUrbanSkyGlowIsInMeasuredRange() throws {
        let (lut, w, h) = try renderLUT(scene: Self.makeCityScene())
        let zenith = Self.lutLuminance(lut, width: w, height: h, azimuth: 0, elevation: .pi / 2 - 0.01)
        let towardCity = Self.lutLuminance(lut, width: w, height: h, azimuth: 0, elevation: 0.03)
        let awayFromCity = Self.lutLuminance(lut, width: w, height: h, azimuth: .pi, elevation: 0.03)
        let city30 = Self.lutLuminance(lut, width: w, height: h, azimuth: 0, elevation: 0.52)
        print(String(format: "Sky glow (nits): zenith %.4f, 30 deg over city %.4f, horizon over city %.4f, horizon away %.4f",
                     zenith, city30, towardCity, awayFromCity))
        XCTAssertGreaterThan(zenith, 0.0015, "zenith too dark")
        XCTAssertLessThan(zenith, 0.01, "zenith too bright")
        XCTAssertGreaterThan(towardCity, 0.01, "horizon over the city too dark")
        XCTAssertLessThan(towardCity, 0.15, "horizon over the city too bright")
        XCTAssertGreaterThan(towardCity, awayFromCity * 2.5, "glow must be brightest over the city")
    }

    func testSkyGlowComesFromTheEmissionMap() throws {
        let with = try renderLUT(scene: Self.makeCityScene(withMap: true))
        let without = try renderLUT(scene: Self.makeCityScene(withMap: false))
        let a = Self.lutLuminance(with.lut, width: with.width, height: with.height, azimuth: 0, elevation: 0.03)
        let b = Self.lutLuminance(without.lut, width: without.width, height: without.height, azimuth: 0, elevation: 0.03)
        XCTAssertNotEqual(a, b, accuracy: 1e-4, "the emission map must change the sky")
    }

    func testAtmospherePassesRunWithZeroCoverageAndNoFog() throws {
        let scene = Self.makeCityScene()
        scene.environment.clouds.coverage = 0
        scene.environment.fog.density = 0
        scene.environment.fog.marineLayerDensity = 0
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .medium)
        let target = try ImageExport.makeTarget(context: context, width: 96, height: 64)
        let camera = Camera.lookingAt(eye: SIMD3(0, 240, 0), target: SIMD3(0, 238, -100))
        for view in [DebugView.final, .fog] {
            renderer.debugView = view
            for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
        }
        renderer.waitUntilIdle()
        let fog = try Self.readHalf(renderer.resources.texture(.fogVolume), context: context)
        XCTAssertFalse(fog.isEmpty)
    }
}
