import XCTest
import Metal
import simd
import Nightfall

/// The world-space irradiance cache (IrradianceCache.swift / .metal).
final class IrradianceCacheTests: XCTestCase {
    /// A closed room with coloured walls and one ceiling light: lots of bounce
    /// light, so probe rays read many other probes while they are updated.
    static func makeRoom() -> Scene {
        let scene = Scene()
        let white = scene.add(Material(name: "white", baseColor: SIMD3(0.75, 0.75, 0.75), roughness: 0.8))
        let red = scene.add(Material(name: "red", baseColor: SIMD3(0.75, 0.1, 0.08), roughness: 0.8))
        let green = scene.add(Material(name: "green", baseColor: SIMD3(0.1, 0.6, 0.12), roughness: 0.8))
        func slab(_ size: SIMD3<Float>, _ centre: SIMD3<Float>, _ m: MaterialID, _ name: String) {
            let mesh = scene.add(MeshBuilder.box(size: size).mesh(name: name, material: m))
            scene.addInstance(of: mesh, transform: simd_float4x4(translation: centre))
        }
        slab(SIMD3(6, 0.2, 6), SIMD3(0, -0.1, 0), white, "floor")
        slab(SIMD3(6, 0.2, 6), SIMD3(0, 3.1, 0), white, "ceiling")
        slab(SIMD3(0.2, 3, 6), SIMD3(-3.1, 1.5, 0), red, "left")
        slab(SIMD3(0.2, 3, 6), SIMD3(3.1, 1.5, 0), green, "right")
        slab(SIMD3(6, 3, 0.2), SIMD3(0, 1.5, -3.1), white, "back")
        slab(SIMD3(6, 3, 0.2), SIMD3(0, 1.5, 3.1), white, "front")
        slab(SIMD3(1, 1.2, 1), SIMD3(-0.8, 0.6, -0.5), white, "block")
        scene.add(AreaLight(shape: .rect(width: 1, height: 1),
                            transform: AreaLight.transform(at: SIMD3(0, 2.95, 0), facing: SIMD3(0, -1, 0)),
                            luminance: 3000, range: 12, shadowMode: .cached))
        return scene
    }

    /// Renders `frames` frames of the room with a fresh renderer and returns the
    /// cache buffers (probes and distance maps) and the final picture.
    private func render(frames: Int) throws -> (probes: Data, visibility: Data, image: Data) {
        let context = try RenderContext()
        try XCTSkipUnless(context.capabilities.supportsRayTracing, "needs ray tracing")
        var settings = RenderSettings.recommended(for: context.capabilities, quality: .film)
        settings.dynamicResolution.enabled = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = Self.makeRoom()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 2.6), target: SIMD3(0, 1.2, 0))
        let target = try ImageExport.makeTarget(context: context, width: 96, height: 64)
        for _ in 0..<frames { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let probes = renderer.resources.buffer("rt.cacheProbes")
        let visibility = renderer.resources.buffer("rt.cacheVisibility")
        let image = Data(try ImageExport.read(target, context: context).pixels)
        return (Data(bytes: probes.contents(), count: probes.length),
                Data(bytes: visibility.contents(), count: visibility.length), image)
    }

    /// Probe rays light their hits from the cache itself. If an update read
    /// probes that the same dispatch was writing, two runs would differ (which
    /// value a ray saw depended on GPU scheduling, and a 64-byte probe could
    /// be read half written). Updates are staged and committed afterwards, so
    /// two runs must give the same bytes. The first frames update every probe
    /// (the worst case); the later ones a rotating subset.
    func testCacheUpdateIsDeterministic() throws {
        let a = try render(frames: 10)
        let b = try render(frames: 10)
        XCTAssertTrue(a.probes.contains { $0 != 0 }, "the cache was never written")
        XCTAssertEqual(a.probes, b.probes, "probe SH differs between two identical runs")
        XCTAssertEqual(a.visibility, b.visibility, "probe distance maps differ between two identical runs")
        XCTAssertEqual(a.image, b.image, "the picture differs between two identical runs")
    }
}
