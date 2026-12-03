import XCTest
import Metal
import simd
import Nightfall

final class FrameResourcesTests: XCTestCase {
    /// A pass that registers resources and records what it saw.
    final class ProbePass: RenderPass {
        let name = "Probe"
        var isEnabled = true
        var historyTextures: [ObjectIdentifier] = []
        var resizeCount = 0

        func resize(context: RenderContext, resources: FrameResources) throws {
            resizeCount += 1
            try resources.register("probe.half", TextureSpec(.rgba16Float, .render(0.5)))
            try resources.register("probe.fixed", TextureSpec(.r32Float, .fixed(width: 64, height: 32), mips: .full))
            try resources.registerHistory("probe.current", history: "probe.previous", TextureSpec(.rgba16Float, .output()))
            try resources.registerPingPong("probe.pingpong", TextureSpec(.rg16Float))
            try resources.register("probe.perframe", BufferSpec(length: 256, perFrame: true))
        }

        func execute(frame: FrameContext) throws {
            historyTextures.append(ObjectIdentifier(frame.texture("probe.current")))
        }
    }

    func makeScene() -> Scene {
        let scene = Scene()
        let m = scene.add(Material(name: "m"))
        let mesh = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: m))
        scene.addInstance(of: mesh, transform: simd_float4x4(translation: SIMD3(0, 0, -3)))
        return scene
    }

    func testRegistrationResizeAndHistory() throws {
        let context = try RenderContext()
        let probe = ProbePass()
        var passes = try Renderer.makeDefaultPasses(context: context)
        passes.insert(probe, at: 1)
        let renderer = try Renderer(context: context, settings: .high, passes: passes)
        let scene = makeScene()
        let camera = Camera()
        let target = try ImageExport.makeTarget(context: context, width: 200, height: 100)
        for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()

        let r = renderer.resources
        XCTAssertEqual(r.outputSize, SIMD2(200, 100))
        XCTAssertEqual(r.renderSize, Renderer.renderSize(output: SIMD2(200, 100), settings: .high))
        let half = r.texture("probe.half")
        XCTAssertEqual(half.width, (r.renderSize.x + 1) / 2)
        XCTAssertEqual(r.texture("probe.fixed").mipmapLevelCount, 7)
        XCTAssertEqual(probe.resizeCount, 1)
        // History alternates between two textures and `previous` is last frame's `current`.
        XCTAssertEqual(Set(probe.historyTextures).count, 2)
        XCTAssertNotEqual(probe.historyTextures[0], probe.historyTextures[1])
        XCTAssertEqual(probe.historyTextures[0], probe.historyTextures[2])
        XCTAssertTrue(r.isHistoryValid("probe.current"))
        // Ping-pong swaps on demand.
        let pair = r.pair("probe.pingpong")
        let a = ObjectIdentifier(pair.current)
        pair.swap()
        XCTAssertEqual(ObjectIdentifier(pair.previous), a)
        // Per-frame buffers: one copy per frame in flight.
        XCTAssertEqual(r.buffer("probe.perframe").length, 256)
        // Contract textures exist with the contract formats.
        XCTAssertEqual(r.texture(.depth).pixelFormat, .depth32Float)
        XCTAssertEqual(r.texture(.gbufferAlbedo).pixelFormat, .rgba8Unorm_srgb)
        XCTAssertEqual(r.texture(.gbufferNormal).pixelFormat, .rg16Snorm)
        XCTAssertEqual(r.texture(.velocity).pixelFormat, .rg16Float)
        XCTAssertEqual(r.texture(.sceneColorHistory).width, 200)
        XCTAssertEqual(r.texture(.fogVolume).textureType, .type3D)

        // Resize: render-relative textures are recreated, fixed ones kept.
        let fixedBefore = ObjectIdentifier(r.texture("probe.fixed"))
        let target2 = try ImageExport.makeTarget(context: context, width: 320, height: 180)
        try renderer.render(scene: scene, camera: camera, to: target2)
        renderer.waitUntilIdle()
        XCTAssertEqual(probe.resizeCount, 2)
        XCTAssertEqual(r.texture("probe.half").width, (r.renderSize.x + 1) / 2)
        XCTAssertEqual(ObjectIdentifier(r.texture("probe.fixed")), fixedBefore)

        // Settings change triggers resize too.
        renderer.settings.volumetrics.froxelGrid = SIMD3(80, 44, 32)
        try renderer.render(scene: scene, camera: camera, to: target2)
        renderer.waitUntilIdle()
        XCTAssertEqual(probe.resizeCount, 3)
        XCTAssertEqual(r.texture(.fogVolume).depth, 32)
    }
}
