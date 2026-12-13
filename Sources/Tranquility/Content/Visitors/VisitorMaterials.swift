import DemoKit
import Foundation
import Nightfall
import simd

/// Materials of the visitors and their gear. Linear colours. Dust and colour
/// accents are vertex colours multiplied into the base colour, so the suit is a
/// handful of materials (one draw each).
struct VisitorMaterials {
    /// White outer garment (a woven, coated fabric over the pressure layers).
    let fabric: MaterialID
    /// Painted composite and plastics: helmet shell, backpack, chest unit, case.
    let hard: MaterialID
    /// Anodised aluminium bearings, rings, tripod tubes (vertex colour tints the anodising).
    let metal: MaterialID
    /// The gold-coated sun visor.
    let gold: MaterialID
    /// The camera case: moulded polypropylene with a fine matte texture.
    let casePlastic: MaterialID
    /// Boot soles, tripod feet, cable.
    let rubber: MaterialID
    /// Black plastics: lamp housings, displays, knobs, panel housings.
    let dark: MaterialID
    /// Helmet lamp lenses: lit at night.
    let lampLens: MaterialID
    /// Work-light diffusers: lit at night.
    let panelFace: MaterialID
    /// The photographer stand-in (never drawn; shadow maps only).
    let shadowOnly: MaterialID

    /// Lunar dust on the white fabric, as a multiplier at full coverage: the soil's grey-brown,
    /// warmer than the cloth, so the dusty shins read as dust in the sun and not as shade.
    static let dustTint = SIMD3<Float>(0.17, 0.15, 0.124)

    init(scene: Scene, config: TranquilityConfig, lampNits: Float, panelNits: Float) {
        let night = config.time == .night

        // A new suit is clean but not snow: coated woven fabric ~0.68 (Beta cloth when new is
        // ~0.75); under the low sun its lit side stays bright with the weave and folds holding.
        var m = Material(name: "visitor.fabric", baseColor: SIMD3(0.705, 0.70, 0.68), roughness: 0.86)
        m.normalTexture = scene.add(Self.weaveNormal())
        m.baseColorTexture = scene.add(Self.weaveAlbedo())
        m.normalScale = 1
        fabric = scene.add(m)

        // Painted composite, not a glossy toy: an orange-peel paint, scuffed and dulled where it is
        // handled and knocked (a scuff texture in the normals and the roughness).
        m = Material(name: "visitor.hard", baseColor: SIMD3(0.67, 0.67, 0.655), roughness: 1)
        m.normalTexture = scene.add(Self.scuffNormal())
        m.ormTexture = scene.add(Self.scuffORM())
        m.normalScale = 1
        hard = scene.add(m)

        m = Material(name: "visitor.case", baseColor: SIMD3(0.6, 0.6, 0.59), roughness: 0.62)
        casePlastic = scene.add(m)

        m = Material(name: "visitor.metal", baseColor: SIMD3(0.86, 0.865, 0.87), metallic: 1, roughness: 0.3)
        metal = scene.add(m)

        // Gold film on polycarbonate: a mirror with gold's reflectance (F0 ≈ 1.0, 0.77, 0.34).
        m = Material(name: "visitor.visor", baseColor: SIMD3(1.0, 0.77, 0.34), metallic: 1, roughness: 0.035)
        gold = scene.add(m)

        m = Material(name: "visitor.rubber", baseColor: SIMD3(0.035, 0.035, 0.037), roughness: 0.78)
        rubber = scene.add(m)

        m = Material(name: "visitor.dark", baseColor: SIMD3(0.028, 0.028, 0.03), roughness: 0.38)
        dark = scene.add(m)

        if night {
            lampLens = scene.add(Material.emissive(name: "visitor.lamp.on", color: Photometry.cool5000, nits: lampNits))
            panelFace = scene.add(Material.emissive(name: "visitor.panel.on", color: Photometry.cool5000, nits: panelNits))
        } else {
            m = Material(name: "visitor.lamp.off", baseColor: SIMD3(0.06, 0.06, 0.065), roughness: 0.08)
            lampLens = scene.add(m)
            // An opal diffuser, switched off.
            m = Material(name: "visitor.panel.off", baseColor: SIMD3(0.62, 0.63, 0.64), roughness: 0.22)
            panelFace = scene.add(m)
        }

        m = Material(name: "visitor.shadow-only", baseColor: SIMD3(0.6, 0.6, 0.6), roughness: 0.9)
        shadowOnly = scene.add(m)
    }

    // MARK: Textures

    /// Tile size of the fabric textures (metres per repeat).
    static let weaveTile: Float = 0.2

    /// Ripstop: a plain weave with a heavier thread every 6.25 mm both ways, a soft pucker of the
    /// coated cloth at a few centimetres, and the small creases a worn garment takes everywhere it
    /// flexes (ridged noise drawn out along a few directions: narrow crease lines a few centimetres
    /// long, crossing). Without the creases the cloth between the modelled folds was as smooth as a
    /// moulding and the suit read as a plastic toy.
    static func weaveHeight(_ u: Float, _ v: Float) -> Float {
        let cells: Float = 32          // ripstop squares per tile
        let threads: Float = 256       // plain-weave threads per tile
        let ru = abs(sin(.pi * u * cells)), rv = abs(sin(.pi * v * cells))
        let rip = pow(1 - ru, 24) + pow(1 - rv, 24)
        let weave = 0.5 + 0.25 * (sin(2 * .pi * u * threads) * sin(.pi * v * threads))
        let pucker = Noise.tileableFBM(u * 5, v * 5, period: 5, octaves: 3, seed: 41)
        let c1 = Noise.tileableFBM(u * 4, v * 12, period: 4, octaves: 3, seed: 43)
        let c2 = Noise.tileableFBM(u * 11, v * 5, period: 5, octaves: 3, seed: 44)
        let c3 = Noise.tileableFBM(u * 7 + v * 7, v * 7 - u * 7, period: 7, octaves: 2, seed: 45)
        let creases = pow(1 - abs(c1 - 0.5) * 2, 4) + 0.8 * pow(1 - abs(c2 - 0.5) * 2, 5) + 0.6 * pow(1 - abs(c3 - 0.5) * 2, 5)
        return 0.00012 * rip + 0.00003 * weave + 0.0006 * pucker + 0.0009 * creases
    }

    static func weaveNormal() -> TextureAsset {
        TextureGen.normalMap(name: "visitor.weave.n", width: 512, texelSize: weaveTile / 512, strength: 1) { u, v in
            weaveHeight(u, v)
        }
    }

    /// The hard parts' paint, one repeat per metre (their uvs are in metres): an orange peel of a few
    /// millimetres, and scuffs (short scratch lines, crossing) where they are handled and knocked.
    static func scuff(_ u: Float, _ v: Float) -> (peel: Float, scratch: Float, wear: Float) {
        let peel = Noise.tileable(u * 220, v * 220, period: 220, seed: 61)
        let s1 = Noise.tileable(u * 40, v * 160, period: 40, seed: 62)
        let s2 = Noise.tileable(u * 150 + v * 30, v * 45, period: 45, seed: 63)
        let scratch = max(pow(1 - abs(s1 - 0.5) * 2, 30), pow(1 - abs(s2 - 0.5) * 2, 34))
        let wear = Noise.tileableFBM(u * 9, v * 9, period: 9, octaves: 4, seed: 64)
        return (peel, scratch * ItemTextures.smooth01((wear - 0.45) / 0.2), wear)
    }

    static func scuffNormal() -> TextureAsset {
        TextureGen.normalMap(name: "visitor.scuff.n", width: 1024, texelSize: 1.0 / 1024, strength: 1) { u, v in
            let s = scuff(u, v)
            return 0.00005 * s.peel - 0.00006 * s.scratch
        }
    }

    /// Satin paint (roughness ~0.45), duller in the worn patches and along the scratches.
    static func scuffORM() -> TextureAsset {
        TextureGen.orm(name: "visitor.scuff.orm", width: 512) { u, v in
            let s = scuff(u, v)
            return SIMD3(1, min(0.85, 0.42 + 0.2 * ItemTextures.smooth01((s.wear - 0.4) / 0.3) + 0.3 * s.scratch), 0)
        }
    }

    static func weaveAlbedo() -> TextureAsset {
        TextureGen.color(name: "visitor.weave.a", width: 256) { u, v in
            let n = Noise.tileableFBM(u * 6, v * 6, period: 6, octaves: 4, seed: 7)
            let fleck = Noise.tileable(u * 48, v * 48, period: 48, seed: 9)
            let k = 0.965 + 0.03 * n - 0.025 * max(0, fleck - 0.25)
            return SIMD4(k, k, k * 0.995, 1)
        }
    }
}
