import DemoKit
import Foundation
import Nightfall
import simd

/// Materials of the descent stage (reference 4.6). Foils are rough-ish metals:
/// the base colour is the reflectance of the aluminium seen through the film,
/// roughness 0.15–0.4 from a texture, so the crinkled facets throw broken glints
/// of the sun and mirror the grey ground and the black sky. Per-panel colour
/// variation rides on vertex colours (multiplied with the base colour), so each
/// family stays one draw.
struct LanderMaterials {
    let amber: MaterialID       // copper/amber Kapton over aluminium: the main body
    let gold: MaterialID        // gold-yellow Kapton: struts, pads, bay frame
    let silver: MaterialID      // aluminised Mylar, nickel foil, bare foil (dark tints: the pad rims)
    let black: MaterialID       // black Kapton / painted Inconel blankets, secondary struts
    let aluminium: MaterialID   // ladder, porch, MESA frame, tubes
    let darkMetal: MaterialID   // fittings, bolts, mechanisms
    let bell: MaterialID        // descent engine nozzle extension
    let labels: MaterialID      // plaque, placard, flag decal (atlas)
    let cloth: MaterialID       // white beta cloth and tape, aged tan-grey
    let core: MaterialID        // the hidden body under the blankets
    let dusty: MaterialID       // facets of film coated with settled regolith
    let satin: MaterialID       // MESA pallet structure

    /// Vertex tints (multiplied with the base colours above).
    enum Tint {
        /// Amber panels after 57 years: from fresh copper to dark brown.
        static func amber(_ rng: inout ContentRNG) -> SIMD3<Float> {
            let age = rng.range(0, 0.7)
            let k = rng.range(0.86, 1.0)
            // Darken and shift towards brown (blue and green drop faster).
            return SIMD3(k * (1 - 0.18 * age), k * (1 - 0.28 * age), k * (1 - 0.35 * age))
        }
        static func gold(_ rng: inout ContentRNG) -> SIMD3<Float> {
            let age = rng.range(0, 1)
            let k = rng.range(0.82, 1.0)
            return SIMD3(k * (1 - 0.12 * age), k * (1 - 0.22 * age), k * (1 - 0.35 * age))
        }
        static func silver(_ rng: inout ContentRNG) -> SIMD3<Float> {
            let k = rng.range(0.8, 1.0)
            return SIMD3(k, k * 0.99, k * rng.range(0.95, 1.0))
        }
        static func black(_ rng: inout ContentRNG) -> SIMD3<Float> {
            SIMD3(repeating: rng.range(0.75, 1.0))
        }
        /// Scorched by the ascent engine: dark brown to near black.
        static let scorched = SIMD3<Float>(0.22, 0.13, 0.08)
    }

    init(scene: Scene) {
        let foilNormal = scene.add(LanderTextures.foilNormal())
        let foilORM = scene.add(LanderTextures.foilORM())
        let foilAlbedo = scene.add(LanderTextures.foilAlbedo())

        func foil(_ name: String, _ color: SIMD3<Float>, roughness: Float = 0.25) -> MaterialID {
            var m = Material(name: name, baseColor: color, metallic: 1, roughness: roughness)
            m.baseColorTexture = foilAlbedo
            m.normalTexture = foilNormal
            m.ormTexture = foilORM
            m.normalScale = 1
            return scene.add(m)
        }
        amber = foil("lander.foil.amber", SIMD3(0.62, 0.30, 0.10))
        gold = foil("lander.foil.gold", SIMD3(0.80, 0.58, 0.20))
        silver = foil("lander.foil.silver", SIMD3(0.86, 0.86, 0.88), roughness: 0.3)

        // Black film (black Kapton, Z306-type paint on Inconel): a semi-gloss dielectric. Diffuse
        // 1.5 % plus the 4 % Fresnel sheen is a total reflectance of ~5.5 % (solar absorptance
        // ~0.94, as such coatings have). A sun-facing panel under the 14° sun catches ~3× the
        // ground's irradiance, so a higher diffuse albedo alone would put it at a third of the
        // soil's brightness. A broad, rough lobe (0.9) spread the sheen over every view as well and
        // turned those panels a flat mid grey; a tighter lobe (0.45–0.65 from the texture) keeps
        // it in the buckles that face the half vector, so the blanket shows broad broken
        // highlights and mirrors the black sky elsewhere.
        var m = Material(name: "lander.blanket.black", baseColor: SIMD3(repeating: 0.015), roughness: 0.65)
        m.normalTexture = scene.add(LanderTextures.blackNormal())
        m.ormTexture = scene.add(LanderTextures.blackORM())
        black = scene.add(m)

        let aluNormal = scene.add(LanderTextures.brushedNormal())
        m = Material(name: "lander.aluminium", baseColor: SIMD3(0.83, 0.83, 0.84), metallic: 1, roughness: 0.34)
        m.normalTexture = aluNormal
        m.ormTexture = scene.add(LanderTextures.aluminiumORM())
        aluminium = scene.add(m)

        m = Material(name: "lander.darkmetal", baseColor: SIMD3(0.20, 0.20, 0.21), metallic: 1, roughness: 0.48)
        m.normalTexture = aluNormal
        darkMetal = scene.add(m)

        m = Material(name: "lander.bell", baseColor: SIMD3(0.05, 0.048, 0.05), metallic: 0.2, roughness: 0.55)
        m.baseColorTexture = scene.add(LanderTextures.bellAlbedo())
        bell = scene.add(m)

        let atlas = LanderTextures.labels()
        m = Material(name: "lander.labels", baseColor: SIMD3(1, 1, 1), metallic: 1, roughness: 1)
        m.baseColorTexture = scene.add(atlas.albedo)
        m.ormTexture = scene.add(atlas.orm)
        m.normalTexture = scene.add(atlas.normal)
        labels = scene.add(m)

        m = Material(name: "lander.cloth", baseColor: SIMD3(0.56, 0.53, 0.47), roughness: 0.88)
        m.normalTexture = scene.add(LanderTextures.clothNormal())
        cloth = scene.add(m)

        core = scene.add(Material(name: "lander.core", baseColor: SIMD3(repeating: 0.02), roughness: 0.9))

        // Facets coated with settled regolith: the terrain's soil over the film (the vertex tint of
        // the film underneath warms it a little).
        m = Material(name: "lander.dusty", baseColor: SIMD3(0.1, 0.09, 0.077), roughness: 0.95)
        m.shadingModel = .regolith
        dusty = scene.add(m)

        // MESA structure: anodised / painted aluminium, satin rather than a mirror.
        m = Material(name: "lander.alu.satin", baseColor: SIMD3(0.55, 0.55, 0.54), metallic: 0.25, roughness: 0.55)
        m.normalTexture = aluNormal
        satin = scene.add(m)
    }
}
