import DemoKit
import Foundation
import Nightfall
import simd

/// Materials of the descent stage (reference 4.6). Foils are satin metals: the
/// base colour is the reflectance of the aluminium seen through the film, roughness
/// ~0.3 from a texture, so the long wrinkles of the normal map draw elongated
/// highlights of the sun and soft reflections of the grey ground and the black sky. Per-sheet
/// colour variation rides on vertex colours (multiplied with the base colour), so each
/// family stays one draw.
struct LanderMaterials {
    let amber: MaterialID       // copper/amber Kapton over aluminium: the main body
    let gold: MaterialID        // gold-yellow Kapton: struts, pads, bay frame
    let silver: MaterialID      // aluminised Mylar, nickel foil, bare foil (dark tints: the pad rims)
    let black: MaterialID       // black Kapton / painted Inconel blankets, secondary struts
    let quilt: MaterialID       // the quilted black blankets: stitched diamonds, tie-down buttons
    let blackWrap: MaterialID   // black film wrapped round struts and rods: crinkled, semi-gloss
    let goldWrap: MaterialID    // gold-yellow Kapton wrapped tight round the struts: long wrinkles, glossy
    let silverWrap: MaterialID  // aluminised film wrapped round the ladder strut and the truss
    let aluminium: MaterialID   // ladder, porch, MESA frame, tubes
    let rail: MaterialID        // the porch's handrails: anodised, dusty
    let darkMetal: MaterialID   // fittings, bolts, mechanisms
    let bell: MaterialID        // descent engine nozzle extension
    let labels: MaterialID      // plaque, placard, flag decal (atlas)
    let cloth: MaterialID       // white beta cloth and tape, aged tan-grey
    let core: MaterialID        // the hidden body under the blankets
    let dusty: MaterialID       // facets of film coated with settled regolith
    let satin: MaterialID       // MESA pallet structure
    let mylar: MaterialID       // MESA covers: aluminised Mylar blanket, satin
    let beta: MaterialID        // MESA thermal blankets: quilted white beta cloth
    let rim: MaterialID         // footpad rims and probes: thin aluminium, dull, dusty
    let padFilm: MaterialID     // footpad tops: crumpled gold film, dusted with soil towards the rim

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
        let foilMaps = LanderTextures.foilMaps()
        let foilNormal = scene.add(foilMaps.normal)
        let foilORM = scene.add(foilMaps.orm)
        let foilAlbedo = scene.add(foilMaps.albedo)

        // The roughness is in the ORM texture (0.17-0.25 where the crumple is resolved, wider in
        // its distant mips: `LanderTextures.foilMaps`), so the material's is a scale.
        func foil(_ name: String, _ color: SIMD3<Float>, roughness: Float = 1) -> MaterialID {
            // Kapton is a tinted film over the aluminium: a mirror seen through amber, with a little
            // diffuse body (a tenth) from the film's haze, so a panel in shade keeps an amber floor
            // under its reflections of the ground and the black sky. (A fifth of diffuse read as
            // paper; a tenth over facets 10-30 cm across made black-and-orange camouflage in shade,
            // which the crumple's few-centimetre facets break into the fine broken tone of foil.)
            var m = Material(name: name, baseColor: color, metallic: 0.9, roughness: roughness)
            m.baseColorTexture = foilAlbedo
            m.normalTexture = foilNormal
            m.ormTexture = foilORM
            // The full relief: the crumple's facets of a few centimetres (`LanderTextures.foilCrumple`)
            // and a glossy ~0.28 (`LanderTextures.foilGloss`) give the crisp glints and the fine
            // broken tone of thin metallised film. (Long soft wrinkles at 0.8 under a satin 0.32
            // shaded like paper or cloth; the shade blotches of the earlier facets came from tilts
            // 10-30 cm across, which the crumple breaks up.)
            m.normalScale = 1
            return scene.add(m)
        }
        amber = foil("lander.foil.amber", SIMD3(0.62, 0.30, 0.10))
        gold = foil("lander.foil.gold", SIMD3(0.80, 0.58, 0.20))
        silver = foil("lander.foil.silver", SIMD3(0.86, 0.86, 0.88))

        // The same films wrapped tight round the struts (`LanderTextures.wrapFilmMaps`): long
        // glossy wrinkles along the tube, no dark crumple creases (cork, on a strut).
        let wrapMaps = LanderTextures.wrapFilmMaps()
        let wrapNormal = scene.add(wrapMaps.normal), wrapORM = scene.add(wrapMaps.orm)
        func wrapFilm(_ name: String, _ color: SIMD3<Float>) -> MaterialID {
            var m = Material(name: name, baseColor: color, metallic: 0.92, roughness: 1)
            m.normalTexture = wrapNormal
            m.ormTexture = wrapORM
            return scene.add(m)
        }
        goldWrap = wrapFilm("lander.wrap.gold", SIMD3(0.80, 0.58, 0.20))
        silverWrap = wrapFilm("lander.wrap.silver", SIMD3(0.86, 0.86, 0.88))

        // Black film (black Kapton, Z306-type paint on Inconel): solar absorptance ~0.94. A
        // sun-facing panel under the 14° sun catches ~3-4× the ground's irradiance, so the film
        // must reflect only a few per cent in all to look black beside the soil, as it does in
        // AS11-40-5922 and 5927. The renderer's dielectric F0 is fixed at 4 %, and the 0.5-0.72
        // lobe this had put a peak of 2× the soil's brightness on every buckle facing the half
        // vector: with the sun behind the camera the panels read as crumpled silver. Metallic
        // 0.8 over a 2.8 % base colour gives F0 = 0.2 × 4 % + 0.8 × 2.8 % ≈ 3 % with a 0.6 %
        // diffuse part, and a broad lobe (see below) spreads that sheen into soft
        // dim highlights: the panels stay black, the buckles show as gentle sheens.
        //
        // The folds are in the tone and the pillows in the geometry. At night the north-east work
        // light rakes the stage's east panels; with a full relief every buckle tilted towards it lit
        // up against the ones tilted away (the light sits near their horizon, where a small tilt
        // changes everything), and the panels showed soft grey blotches. By day, with the sun low
        // behind the camera, the same tilts hardly change the shading. So the normal map's
        // wrinkles stay at 0.25, mostly tilting up and down (along the lamp's horizon), and the
        // blanket's real relief is its quilting (`Blanket.Pillows`: cushions 3-5 cm high between
        // distinct standoff dimples, taped strips overlapping in steps), gentle where it comes
        // down at a seam. It reads by day through a light-independent shade in the dimples and
        // along the seams (`Blanket.Style.pillowShade`), the grey fabric tape over every seam, a
        // soft tone of folds (`LanderTextures.blackAlbedo`) and a fabric sheen on the cushions'
        // crowns: the lobe is 0.78 (0.62-0.78 from the texture), where 0.95 left them matte grey
        // sheets. Night hero panel, linear std/mean within a strip: ~0.45 -> ~0.5 with the
        // stronger quilting. The base is a touch warm: the film's sheen mirrors the bluish sky
        // light, and a neutral base read slate blue beside the soil.
        var m = Material(name: "lander.blanket.black",
                         baseColor: SIMD3(0.029, 0.022, 0.016) / LanderTextures.blackAlbedoMean, metallic: 0.85, roughness: 0.78)
        m.baseColorTexture = scene.add(LanderTextures.blackAlbedo())
        m.normalTexture = scene.add(LanderTextures.blackNormal())
        m.normalScale = 0.25
        m.ormTexture = scene.add(LanderTextures.blackORM())
        black = scene.add(m)

        // Black film wrapped tight round the secondary struts and rods: the same film as the
        // blankets but thin and pulled taut, so it takes the wrapped films' long wrinkles
        // (`LanderTextures.wrapFilmMaps`) under a semi-gloss (~0.3): each wrinkle a dull streak
        // of the sky light or the ground along the strut, where the blankets' matte lobe made the
        // struts flat black shapes in shade. (With the panels' crumple and its dark creases they
        // read in the plaque close-up as fur or velvet.)
        m = Material(name: "lander.wrap.black", baseColor: SIMD3(0.034, 0.028, 0.022), metallic: 0.8, roughness: 2)
        m.normalTexture = wrapNormal
        m.ormTexture = wrapORM
        m.normalScale = 0.8
        blackWrap = scene.add(m)

        // The quilted panels: the same film, stitched. The texture carries the whole look (film,
        // thread, buttons: `LanderTextures.quiltMaps`), laid on the quilt's lattice so the
        // stitching meets the standoffs; a satin sheen (0.8: at 0.62 the night lamp lit every
        // cushion's flank, std/mean 0.8-1.3 within a strip) on the film.
        let quiltMaps = LanderTextures.quiltMaps()
        m = Material(name: "lander.blanket.quilt", baseColor: SIMD3(1, 1, 1), metallic: 1, roughness: 1)
        m.baseColorTexture = scene.add(quiltMaps.albedo)
        m.normalTexture = scene.add(quiltMaps.normal)
        m.ormTexture = scene.add(quiltMaps.orm)
        m.normalScale = 1
        quilt = scene.add(m)

        let aluNormal = scene.add(LanderTextures.brushedNormal())
        m = Material(name: "lander.aluminium", baseColor: SIMD3(0.83, 0.83, 0.84), metallic: 1, roughness: 0.34)
        m.normalTexture = aluNormal
        m.ormTexture = scene.add(LanderTextures.aluminiumORM())
        aluminium = scene.add(m)

        // The porch's handrails (`LanderTextures.railORM`): anodised and dusty, a dull grey with
        // short highlights, not chrome lit along its whole length against the sun.
        m = Material(name: "lander.rail", baseColor: SIMD3(0.32, 0.32, 0.31), metallic: 0.7, roughness: 1)
        m.normalTexture = aluNormal
        m.ormTexture = scene.add(LanderTextures.railORM())
        rail = scene.add(m)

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
        let clothNormal = scene.add(LanderTextures.clothNormal())
        m.normalTexture = clothNormal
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

        // The MESA's thermal-blanket covers: aluminised Mylar, embossed and handled to a satin
        // finish: it shows the light and the shapes under it, not a mirror image of the rocks.
        m = Material(name: "lander.mesa.mylar", baseColor: SIMD3(0.74, 0.74, 0.76), metallic: 1, roughness: 0.42)
        m.normalTexture = clothNormal
        mylar = scene.add(m)

        // The MESA's thermal blankets: quilted white beta cloth, aged and dusty (`LanderTextures.betaMaps`).
        // A woven glass fabric: matte, a faint sheen on the cushions.
        let betaMaps = LanderTextures.betaMaps()
        m = Material(name: "lander.mesa.beta", baseColor: SIMD3(1, 1, 1), roughness: 0.82)
        m.baseColorTexture = scene.add(betaMaps.albedo)
        m.normalTexture = scene.add(betaMaps.normal)
        m.ormTexture = scene.add(betaMaps.orm)
        beta = scene.add(m)

        // The footpads' rims and the contact probes: thin aluminium, scuffed and dulled by the soil
        // they slid through and the dust thrown over them at landing (`LanderGear.footpad`: patches
        // of dust and the soil line grey it). A dull, broad sheen: at 0.4 and 90 % metal the lip
        // was a clean chrome ring round each pad and a probe lying in the sun a white rod on the
        // ground; the old fat crumpled-foil rim lit up as a glowing halo, and matte (0.85) and
        // non-metallic it read as grey rubber.
        m = Material(name: "lander.pad.rim", baseColor: SIMD3(0.50, 0.495, 0.48), metallic: 0.55, roughness: 0.62)
        m.normalTexture = aluNormal
        m.ormTexture = scene.add(LanderTextures.aluminiumORM())
        rim = scene.add(m)

        // The footpads' cover: gold Kapton crumpled at landing, dusted with soil
        // (`LanderTextures.padMaps`): the colour, gloss and metal in the maps, from glossy gold film
        // (0.18, steep facets that glint like the struts' wraps) blending to matte, non-metallic
        // grey soil where the dust lies thick. The sun is 14° up, so looking into it the pad tops
        // lie near the mirror angle: a smooth satin film was a blown-out disc there; the crumple
        // tilts most facets off that angle and the soil dulls the rim, so it glints in a scatter.
        let padMaps = LanderTextures.padMaps()
        m = Material(name: "lander.pad.film", baseColor: SIMD3(1, 1, 1), metallic: 1, roughness: 1)
        m.baseColorTexture = scene.add(padMaps.albedo)
        m.normalTexture = scene.add(padMaps.normal)
        m.ormTexture = scene.add(padMaps.orm)
        padFilm = scene.add(m)
    }
}
