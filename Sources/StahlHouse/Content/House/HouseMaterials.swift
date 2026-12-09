import DemoKit
import Foundation
import Nightfall
import simd

/// All materials of the house. Colours are linear; picks follow the reference
/// (2.7): "The overall color is light tan and the trim its dark counterpart"
/// (steel, deck soffit and gypsum #D9CDB4, trim #4A3C2F), Van Keppel-Green
/// lacquer colours (sage brush, Jamaica brown, white opal, black) through
/// vertex colours on one lacquer material, pink 1960 GE appliances.
struct HouseMaterials {
    // Structure
    let steel: MaterialID        // light tan painted steel (columns, beams, deck)
    let trim: MaterialID         // dark brown painted trim (fascia, door frames)
    let gypsum: MaterialID       // light tan gypsum board
    let gravel: MaterialID       // roof gravel
    let darkMetal: MaterialID    // tracks, hinges, handles, ladder treads

    // Slab and pool
    let terrace: MaterialID      // light smooth concrete paving, scored joints (uv in bays)
    let floor: MaterialID        // interior slab
    let rough: MaterialID        // board-formed concrete: beams, pad edge, curbs
    let poolTile: MaterialID
    let poolPlaster: MaterialID
    let soil: MaterialID
    let planting: MaterialID
    let water: MaterialID        // only for the pool WaterSurface mesh (not instanced)

    // Interior
    let wood: MaterialID
    let stainless: MaterialID
    let chrome: MaterialID
    let lacquer: MaterialID      // vertex colour carries the colour
    let upholstery: MaterialID   // vertex colour carries the colour
    let shag: MaterialID
    let flatRug: MaterialID
    let stone: MaterialID
    let paper: MaterialID        // books and magazines (vertex colour)
    let glass: MaterialID        // windows (forward shaded)

    // Emitters (unlit)
    let globe: MaterialID
    let luminous: MaterialID
    let fire: MaterialID
    let ember: MaterialID
    let lampShade: MaterialID
    let poolLens: MaterialID
    let downlightLens: MaterialID

    /// Lacquer colours (linear) for vertex tinting.
    static let sage = HouseTextures.lin(140, 148, 118)
    static let jamaicaBrown = HouseTextures.lin(96, 62, 42)
    static let whiteOpal = HouseTextures.lin(232, 228, 216)
    static let black = HouseTextures.lin(24, 23, 22)
    static let pinkEnamel = HouseTextures.lin(226, 160, 164)
    static let charcoal = HouseTextures.lin(52, 50, 48)
    static let oatmeal = HouseTextures.lin(196, 184, 160)
    static let olive = HouseTextures.lin(98, 104, 70)
    static let rust = HouseTextures.lin(150, 78, 44)

    /// Globe and luminous-ceiling luminance, shared with the lights so the meshes and lights agree.
    let globeNits: Float
    let luminousNits: Float
    let luminousTexture: TextureID

    init(scene: Scene) {
        // #D9CDB4 is the paint chip; 80 % of it keeps the brightest painted surface at
        // albedo 0.55, so the ceiling and walls read as light tan, not as white.
        let tan = HouseTextures.lin(0xD9, 0xCD, 0xB4) * 0.8
        let paintAlbedo = scene.add(HouseTextures.paintAlbedo())
        let paintNormal = scene.add(HouseTextures.paintNormal())

        // Semi-gloss enamel on the steel deck: catches the globes as soft highlights along the ribs.
        var m = Material(name: "house.steel", baseColor: tan, roughness: 0.34)
        m.baseColorTexture = paintAlbedo
        m.normalTexture = paintNormal
        steel = scene.add(m)

        m = Material(name: "house.trim", baseColor: HouseTextures.lin(0x4A, 0x3C, 0x2F), roughness: 0.38)
        m.normalTexture = paintNormal
        trim = scene.add(m)

        m = Material(name: "house.gypsum", baseColor: tan * 0.98, roughness: 0.85)
        m.baseColorTexture = paintAlbedo
        gypsum = scene.add(m)

        m = Material(name: "house.gravel", baseColor: SIMD3(1, 1, 1), roughness: 0.95)
        m.baseColorTexture = scene.add(HouseTextures.gravelAlbedo())
        gravel = scene.add(m)

        darkMetal = scene.add(Material(name: "house.darkmetal", baseColor: SIMD3(0.05, 0.048, 0.045), metallic: 1, roughness: 0.45))

        m = Material(name: "house.terrace", baseColor: SIMD3(1, 1, 1), roughness: 0.72)
        m.baseColorTexture = scene.add(HouseTextures.terraceAlbedo())
        m.normalTexture = scene.add(HouseTextures.terraceNormal())
        terrace = scene.add(m)

        // Waxed concrete: roughness 0.14–0.4 in patches, so it reflects the glass wall and lamps softly.
        m = Material(name: "house.floor", baseColor: SIMD3(1, 1, 1), roughness: 0.4)
        m.baseColorTexture = scene.add(HouseTextures.floorAlbedo())
        m.ormTexture = scene.add(HouseTextures.floorORM())
        m.normalTexture = scene.add(HouseTextures.floorNormal())
        floor = scene.add(m)

        m = Material(name: "house.concrete.rough", baseColor: SIMD3(1, 1, 1), roughness: 0.88)
        m.baseColorTexture = scene.add(HouseTextures.roughConcreteAlbedo())
        rough = scene.add(m)

        m = Material(name: "house.pool.tile", baseColor: SIMD3(1, 1, 1), roughness: 0.12)
        m.baseColorTexture = scene.add(HouseTextures.poolTileAlbedo())
        m.normalTexture = scene.add(HouseTextures.poolTileNormal())
        poolTile = scene.add(m)

        m = Material(name: "house.pool.plaster", baseColor: SIMD3(1, 1, 1), roughness: 0.6)
        m.baseColorTexture = scene.add(HouseTextures.poolPlasterAlbedo())
        poolPlaster = scene.add(m)

        soil = scene.add(Material(name: "house.soil", baseColor: SIMD3(0.06, 0.045, 0.035), roughness: 0.95))
        var plant = Material(name: "house.planting", baseColor: SIMD3(0.035, 0.06, 0.03), roughness: 0.8)
        plant.shadingModel = .foliage
        planting = scene.add(plant)

        var w = Material(name: "house.pool.water", baseColor: SIMD3(0.02, 0.05, 0.06), roughness: 0.02)
        w.shadingModel = .water
        water = scene.add(w)

        // Satin-lacquered mahogany: roughness 0.3–0.45 following the grain, with open pores.
        m = Material(name: "house.wood", baseColor: SIMD3(1, 1, 1), roughness: 0.45)
        m.baseColorTexture = scene.add(HouseTextures.woodAlbedo())
        m.normalTexture = scene.add(HouseTextures.woodNormal())
        m.ormTexture = scene.add(HouseTextures.woodORM())
        wood = scene.add(m)

        stainless = scene.add(Material(name: "house.stainless", baseColor: SIMD3(0.80, 0.79, 0.77), metallic: 1, roughness: 0.28))
        chrome = scene.add(Material(name: "house.chrome", baseColor: SIMD3(0.95, 0.94, 0.92), metallic: 1, roughness: 0.07))
        lacquer = scene.add(Material(name: "house.lacquer", baseColor: SIMD3(1, 1, 1), roughness: 0.28))

        m = Material(name: "house.upholstery", baseColor: SIMD3(1, 1, 1), roughness: 0.9)
        m.baseColorTexture = scene.add(HouseTextures.weaveAlbedo())
        m.normalTexture = scene.add(HouseTextures.weaveNormal())
        upholstery = scene.add(m)

        m = Material(name: "house.rug.shag", baseColor: SIMD3(1, 1, 1), roughness: 0.98)
        m.baseColorTexture = scene.add(HouseTextures.shagAlbedo())
        m.normalTexture = scene.add(HouseTextures.shagNormal())
        shag = scene.add(m)

        m = Material(name: "house.rug.flat", baseColor: SIMD3(1, 1, 1), roughness: 0.95)
        m.baseColorTexture = scene.add(HouseTextures.flatRugAlbedo())
        m.normalTexture = scene.add(HouseTextures.weaveNormal())
        flatRug = scene.add(m)

        m = Material(name: "house.stone", baseColor: SIMD3(1, 1, 1), roughness: 0.85)
        m.baseColorTexture = scene.add(HouseTextures.stoneAlbedo())
        stone = scene.add(m)

        paper = scene.add(Material(name: "house.paper", baseColor: SIMD3(1, 1, 1), roughness: 0.7))

        // Clean 1/4" plate glass of 1960: ~90 % transmission with the faint green of its iron content.
        glass = scene.add(Material.glass(name: "house.glass", tint: SIMD3(0.95, 0.975, 0.96), roughness: 0.01))
        // Drinking glasses share the window glass so the glass batch stays a single draw.

        // Opal globe: 1,700 lm leaving a 0.25 m-radius sphere (150 W incandescent ≈ 2,600 lm,
        // ~65 % through opal glass). Lambertian sphere: L = Φ / (4π² r²) ≈ 690 nits.
        globeNits = Photometry.sphereLuminance(lumens: HouseLights.globeLumens, radius: HouseLayout.globeRadius)
        globe = scene.add(Material.emissive(name: "house.globe", color: Photometry.warm2850, nits: globeNits))

        // Luminous ceiling: fluorescent tubes behind a plastic diffuser. Fully on it gives ~10,500 lm;
        // for the photograph only a quarter is left on (2,600 lm out of a 3.84 × 6.0 m panel
        // → L = Φ / (π A) ≈ 36 nits), so the kitchen glows without flooding the living room.
        let area = (HouseLayout.kitchenMax.x - HouseLayout.kitchenMin.x) * (HouseLayout.kitchenMax.y - HouseLayout.kitchenMin.y)
        luminousNits = Photometry.panelLuminance(lumens: HouseLights.kitchenLumens, area: area)
        luminousTexture = scene.add(HouseTextures.luminousCeiling())
        var lum = Material.emissive(name: "house.luminous", color: ColorMath.blackbody(kelvin: 3300), nits: luminousNits)
        lum.emissiveTexture = luminousTexture
        lum.baseColor = SIMD3(0.8, 0.8, 0.8)
        luminous = scene.add(lum)

        // Flames ~3,000–6,000 nits (wood fire), ~1,900 K; glowing embers dimmer and redder.
        fire = scene.add(Material.emissive(name: "house.fire", color: ColorMath.blackbody(kelvin: 1900), nits: 4000))
        ember = scene.add(Material.emissive(name: "house.ember", color: SIMD3(1.0, 0.28, 0.06), nits: 600))
        // Lamp shades: ~500 lm through a 0.15 m-radius drum shade ≈ 560 nits, 2700 K.
        lampShade = scene.add(Material.emissive(name: "house.lampshade", color: Photometry.incandescent2700,
                                                nits: Photometry.sphereLuminance(lumens: 500, radius: 0.15)))
        // Lenses glow at the same luminance as their area lights (see HouseLights).
        poolLens = scene.add(Material.emissive(name: "house.pool.lens", color: Photometry.warm3000, nits: HouseLights.poolLightNits))
        downlightLens = scene.add(Material.emissive(name: "house.downlight.lens", color: Photometry.warm2850, nits: HouseLights.downlightNits))
    }
}
