import DemoKit
import Foundation
import Nightfall
import simd

/// The ground: regolith from under the lander to the horizon, craters, rocks,
/// bootprints and tracks. SCAFFOLD: one coarse height-field mesh.
enum TerrainBuilder {
    static func build(scene: Scene, config: TranquilityConfig, terrain: LunarTerrain, rng: ContentRNG) {
        let regolith = scene.add(Material(name: "regolith", baseColor: SIMD3(0.095, 0.085, 0.072), roughness: 0.95))
        let n = 256
        let size: Float = 600
        var g = MeshGeometry()
        for j in 0...n {
            for i in 0...n {
                let x = (Float(i) / Float(n) - 0.5) * size, z = (Float(j) / Float(n) - 0.5) * size
                g.vertices.append(Vertex(position: terrain.point(x: x, z: z), normal: terrain.normal(x: x, z: z),
                                         uv0: SIMD2(x, z)))
            }
        }
        for j in 0..<n {
            for i in 0..<n {
                let a = UInt32(j * (n + 1) + i), b = a + 1, c = a + UInt32(n + 1), d = c + 1
                g.indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }
        scene.addInstance(of: scene.add(g.mesh(name: "ground", material: regolith)), name: "ground")
    }
}
