import DemoKit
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
/// Geometry is merged by material into six instances (≈ 30 draws):
///   house.structure  steel frame, deck, roof, fascia, walls, door frames   (shadows, ray traced)
///   house.site       slab, terraces, pool basin, pad edge, cantilever      (shadows, ray traced)
///   house.interior   furniture, kitchen, fireplace, fittings               (shadows, ray traced)
///   house.glass      window panes and drinking glasses                     (forward glass; no shadow, not traced)
///   house.emitters   globes, luminous ceiling, lamp shades, lenses, embers (ray traced, no shadow)
///   house.flames     the two flame cards (moving, forward glass pass)      (drawn only)
enum HouseBuilder {
    static func build(scene: Scene, config: StahlConfig, rng: ContentRNG) -> HouseResult {
        _ = config
        var rng = rng
        let m = HouseMaterials(scene: scene)
        let props = HouseProps.Materials(scene: scene)

        var structure = MeshBatch()
        var glass = MeshBatch()
        HouseStructure.build(&structure, m)
        HouseGlazing.build(frames: &structure, glass: &glass, m)

        var site = MeshBatch()
        HouseSite.build(&site, m)

        var interior = HouseInterior.Batches()
        let spots = HouseInterior.build(&interior, m, props, rng: &rng)
        glass.add(interior.glass)

        var emissive = interior.emissive
        let handles = HouseLights.build(scene: scene, solid: &interior.solid, emissive: &emissive, spots: spots, m)

        let t = Site.houseToWorld
        structure.addInstance(to: scene, name: "house.structure", transform: t)
        site.addInstance(to: scene, name: "house.site", transform: t)
        interior.solid.addInstance(to: scene, name: "house.interior", transform: t)
        glass.addInstance(to: scene, name: "house.glass", transform: t, flags: [.isStatic, .visible])
        emissive.addInstance(to: scene, name: "house.emitters", transform: t, flags: [.isStatic, .visible, .rayTraced])
        let flames = interior.flames.addInstance(to: scene, name: "house.flames", transform: t, flags: [.visible])

        // Pool water: the top surface of the four water rectangles, drawn by WaterPass.
        let waterMesh = scene.add(HouseSite.waterMesh().mesh(name: "house.pool.water", material: m.water))
        var water = WaterSurface(geometry: .mesh(waterMesh, transform: t))
        water.waves.amplitude = 0.004
        water.waves.wavelength = 0.7
        water.waves.choppiness = 0.2
        water.waves.speed = 0.4
        water.waves.direction = SIMD2(-0.4, 1)   // the night breeze drifts SSW
        water.waves.spread = 0.7
        water.absorption = SIMD3(0.45, 0.06, 0.03)
        water.scattering = SIMD3(0.012, 0.022, 0.024)
        water.roughness = 0.015
        scene.add(water)

        let runtime = HouseRuntime(fireLight: handles.fireLight, baseLuminance: handles.fireLuminance,
                                   flameInstance: flames,
                                   flamePivot: Site.world(SIMD3(spots.fire.x, HouseLayout.hearthTop, spots.fire.z)))
        return HouseResult(runtime: runtime)
    }
}
