import XCTest
import Metal
import simd
import Nightfall

/// Rays and alpha-tested (cutout) materials: the trace helpers must see
/// through the holes, as the G-buffer and the shadow maps do.
final class RayCutoutTests: XCTestCase {
    /// A ground plane at y = 0 and, 1 m above it, a 2 x 2 m leaf whose texture
    /// is transparent on its left half (x < 0) and opaque on the right.
    /// Beside it, at x = 3, a mesh with two submeshes: an opaque roof at
    /// y = 1.5 and an alpha-tested, fully transparent quad at y = 1.
    static func makeScene(alphaMode: AlphaMode = .mask) -> Scene {
        let scene = Scene()
        // 8 x 8 texels: alpha 0 in the left four columns, 255 in the right four.
        var pixels: [UInt8] = []
        for _ in 0..<8 { for x in 0..<8 { pixels += [40, 160, 40, x < 4 ? 0 : 255] } }
        let leafTexture = scene.add(TextureAsset(name: "leaf", width: 8, height: 8, pixels: pixels, generateMipmaps: false))
        var holes: [UInt8] = []
        for _ in 0..<64 { holes += [40, 160, 40, 0] }
        let holeTexture = scene.add(TextureAsset(name: "hole", width: 8, height: 8, pixels: holes, generateMipmaps: false))

        let ground = scene.add(Material(name: "ground", baseColor: SIMD3(0.5, 0.5, 0.5)))
        var leaf = Material(name: "leaf", baseColor: SIMD3(1, 1, 1))
        leaf.baseColorTexture = leafTexture
        leaf.alphaMode = alphaMode
        leaf.doubleSided = true
        var hole = leaf
        hole.name = "hole"
        hole.baseColorTexture = holeTexture
        let roof = scene.add(Material(name: "roof"))
        let leafID = scene.add(leaf), holeID = scene.add(hole)

        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(20, 20)).mesh(name: "ground", material: ground)))
        // MeshBuilder.plane: uv = metres from the corner; uvScale 0.5 makes the
        // texture cover the 2 m leaf once (u < 0.5 is the left half, x < 0).
        let leafGeometry = MeshBuilder.plane(size: SIMD2(2, 2), uvScale: 0.5)
        scene.addInstance(of: scene.add(leafGeometry.mesh(name: "leaf", material: leafID)),
                          transform: simd_float4x4(translation: SIMD3(0, 1, 0)))
        // Two submeshes in one mesh: the roof (opaque) and a hole quad (cutout).
        let roofQuad = MeshBuilder.plane(size: SIMD2(1, 1), center: SIMD3(0, 0.5, 0))
        let holeQuad = MeshBuilder.plane(size: SIMD2(1, 1))
        let mesh = Mesh(name: "mixed", vertices: roofQuad.vertices + holeQuad.vertices,
                        indices: roofQuad.indices + holeQuad.indices.map { $0 + UInt32(roofQuad.vertices.count) },
                        submeshes: [Submesh(indexStart: 0, indexCount: roofQuad.indices.count, material: roof),
                                    Submesh(indexStart: roofQuad.indices.count, indexCount: holeQuad.indices.count, material: holeID)])
        scene.addInstance(of: scene.add(mesh), transform: simd_float4x4(translation: SIMD3(3, 1, 0)))
        // The same two quads, both opaque in the mesh, at x = -3. The instance
        // overrides the lower quad with the transparent cutout material, so the
        // mesh's acceleration structure marks that quad opaque but the ray must
        // still alpha-test it.
        let plain = Mesh(name: "plainMixed", vertices: mesh.vertices, indices: mesh.indices,
                         submeshes: [Submesh(indexStart: 0, indexCount: roofQuad.indices.count, material: roof),
                                     Submesh(indexStart: roofQuad.indices.count, indexCount: holeQuad.indices.count, material: roof)])
        scene.addInstance(of: scene.add(plain), transform: simd_float4x4(translation: SIMD3(-3, 1, 0)),
                          materials: [roof, holeID])
        return scene
    }

    private func trace(_ scene: Scene) throws -> [SIMD4<Float>] {
        let context = try RenderContext()
        try XCTSkipUnless(context.capabilities.supportsRayTracing, "needs ray tracing")
        let down = SIMD3<Float>(0, -1, 0)
        return try DiffuseGIPass.traceForTesting(context: context, scene: scene, rays: [
            (SIMD3(-0.5, 2, 0), down, 10),     // 0: through the transparent half of the leaf
            (SIMD3(0.5, 2, 0), down, 10),      // 1: onto the opaque half
            (SIMD3(-0.5, 2, 0), down, 1.5),    // 2: shadow ray that ends between leaf and ground
            (SIMD3(0.5, 2, 0), down, 1.5),     // 3: same, opaque half
            (SIMD3(3.2, 2, 0.2), down, 10),    // 4: onto the opaque roof of the mixed mesh
            (SIMD3(3.2, 1.2, 0.2), down, 10),  // 5: under the roof, through the hole quad
            (SIMD3(6, 2, 0), down, 10),        // 6: open ground (the plain opaque path)
            (SIMD3(-2.8, 2, 0.2), down, 10),   // 7: onto the opaque roof of the overridden mesh
            (SIMD3(-2.8, 1.2, 0.2), down, 10), // 8: under it, through the quad overridden to a cutout
            (SIMD3(-2.8, 1.2, 0.2), down, 1.1),// 9: shadow ray from there, ending just above the ground
        ])
    }

    func testRaysSeeThroughAlphaTestedHoles() throws {
        let r = try trace(Self.makeScene())
        func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 1e-3 }
        // Through the hole: every helper reaches the ground (2 m away) or sees nothing.
        XCTAssertTrue(near(r[0].x, 2), "nf_trace_closest through the hole: \(r[0])")
        XCTAssertTrue(near(r[0].z, 2), "rt_trace_opaque through the hole: \(r[0])")
        XCTAssertEqual(r[2].y, 0, "nf_trace_occluded through the hole: \(r[2])")
        XCTAssertEqual(r[2].w, 0, "rt_occluded through the hole: \(r[2])")
        // The opaque half of the same leaf is solid.
        XCTAssertTrue(near(r[1].x, 1), "nf_trace_closest on the leaf: \(r[1])")
        XCTAssertTrue(near(r[1].z, 1), "rt_trace_opaque on the leaf: \(r[1])")
        XCTAssertEqual(r[3].y, 1, "nf_trace_occluded by the leaf: \(r[3])")
        XCTAssertEqual(r[3].w, 1, "rt_occluded by the leaf: \(r[3])")
        // A cutout instance's opaque submesh is still hit (it is traced by the cutout query).
        XCTAssertTrue(near(r[4].x, 0.5) && near(r[4].z, 0.5), "roof of the mixed mesh: \(r[4])")
        XCTAssertTrue(near(r[5].x, 1.2) && near(r[5].z, 1.2), "hole quad of the mixed mesh: \(r[5])")
        // Plain opaque geometry is unchanged.
        XCTAssertTrue(near(r[6].x, 2) && near(r[6].z, 2) , "open ground: \(r[6])")
        // A material override that turns one of two opaque submeshes into a cutout:
        // the roof is still hit, the overridden quad is alpha-tested (fully transparent).
        XCTAssertTrue(near(r[7].x, 0.5) && near(r[7].z, 0.5), "roof of the overridden mesh: \(r[7])")
        XCTAssertTrue(near(r[8].x, 1.2), "nf_trace_closest through the overridden quad: \(r[8])")
        XCTAssertTrue(near(r[8].z, 1.2), "rt_trace_opaque through the overridden quad: \(r[8])")
        XCTAssertEqual(r[9].y, 0, "nf_trace_occluded through the overridden quad: \(r[9])")
        XCTAssertEqual(r[9].w, 0, "rt_occluded through the overridden quad: \(r[9])")
    }

    /// The same scene with the leaf opaque: it blocks everywhere (the
    /// second query is skipped, the fast path alone answers).
    func testOpaqueLeafBlocksEverywhere() throws {
        let r = try trace(Self.makeScene(alphaMode: .opaque))
        XCTAssertEqual(r[0].x, 1, accuracy: 1e-3)
        XCTAssertEqual(r[0].z, 1, accuracy: 1e-3)
        XCTAssertEqual(r[2].y, 1)
        XCTAssertEqual(r[2].w, 1)
    }
}
