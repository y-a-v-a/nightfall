import Foundation
import Nightfall
import simd

/// What the house generator returns.
struct HouseResult {
    /// Animated parts (fire flicker), or nil.
    var runtime: ContentRuntime?
}

/// The Stahl House: frame, roof, glass, pool, terraces, interior, lights.
/// Modelled in the reference frame (origin = NW corner of the living wing's
/// column grid, floor at Y = 0) and placed with `Site.houseToWorld`.
///
/// STUB: a floor slab and two roof slabs to mark the footprint.
enum HouseBuilder {
    static func build(scene: Scene, config: StahlConfig, rng: ContentRNG) -> HouseResult {
        let concrete = scene.add(Material(name: "house.stub.concrete", baseColor: SIMD3(0.55, 0.53, 0.50), roughness: 0.8))
        let steel = scene.add(Material(name: "house.stub.steel", baseColor: SIMD3(0.70, 0.62, 0.47), roughness: 0.5))
        var batch = MeshBatch()
        batch.add(Shapes.box(SIMD3(-18.29, -0.3, 0), SIMD3(6.10, 0, 6.10)), concrete)
        batch.add(Shapes.box(SIMD3(0, -0.3, 6.10), SIMD3(6.10, 0, 21.34)), concrete)
        batch.add(Shapes.box(SIMD3(-18.29, 2.74, 0), SIMD3(6.71, 2.95, 8.45)), steel)
        batch.add(Shapes.box(SIMD3(-2.44, 2.74, 0), SIMD3(6.71, 2.95, 23.47)), steel)
        batch.addInstance(to: scene, name: "house.stub", transform: Site.houseToWorld)
        return HouseResult(runtime: nil)
    }
}
