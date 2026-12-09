import DemoKit
import Foundation
import Nightfall
import simd

/// Materials for everything the crew left (colours linear). After 57 years every
/// white surface is tan-grey with lunar dust (reference 7: Surveyor 3's white paint
/// came back darkened after 2.6 years), the amber films have browned, bare metal is
/// unchanged. Vertex colours multiply the base colour, so one material serves many
/// tones (the dust is laid on per object in the vertex colour).
struct ItemMaterials {
    /// Beta-cloth covers (PLSS, bags, overshoe uppers, memorial packet): woven glass fibre,
    /// matte, weave and wrinkle normal map, dust mottling. Vertex colour = the dust tone.
    let fabric: MaterialID
    /// Heavier woven straps and webbing (LEC, PLSS straps).
    let webbing: MaterialID
    /// Painted structure gone tan-grey (pallets, LRRR body, TV camera, LiOH cans). Vertex colour = tone.
    let paint: MaterialID
    /// Bare and anodised aluminium (handles, frames, tripod, staffs). Vertex colour tints anodising.
    let aluminium: MaterialID
    /// Polished aluminium: corner-cube sockets, Hasselblad body, lens rims.
    let brightMetal: MaterialID
    /// Black anodised / black paint (camera bodies, connectors, lens hoods).
    let black: MaterialID
    /// Amber Kapton over aluminium, crinkled (PSEP canister cover, LRRR thermal skirts).
    let kapton: MaterialID
    /// Aluminised Mylar / foil, crinkled (thermal blankets, the LRRR cover).
    let mylar: MaterialID
    /// The fused-silica corner cubes: a mirror trihedral behind a dusty face; with traced
    /// reflections it sends the view back to the viewer (black sky) as the real ones do.
    let cornerCube: MaterialID
    /// Solar cells: dark blue-black glass with the silver contact grid (texture).
    let solarCell: MaterialID
    /// The back of the solar panels: white paint on aluminium honeycomb.
    let panelBack: MaterialID
    /// The flag's nylon, bleached by 57 years of unfiltered UV to near-white with a ghost of
    /// the stripes and canton; frayed at the fly (alpha-tested), double sided.
    let flagCloth: MaterialID
    /// The flag staff: gold anodised aluminium, faded.
    let goldAnodised: MaterialID
    /// The TV cable: light grey jacket.
    let cable: MaterialID
    /// Blue silicone rubber overshoe soles under dust.
    let rubber: MaterialID
    /// Camera lens front elements: dark coated glass.
    let lens: MaterialID
    /// Foil debris, one material per film (vertex colour varies each scrap's tone).
    let foilGold: MaterialID
    let foilAged: MaterialID
    let foilSilver: MaterialID
    let foilInconel: MaterialID

    /// Dust tones (linear) for vertex colours.
    static let dustyWhite = SIMD3<Float>(0.50, 0.47, 0.42)
    static let dustyWhiteDeep = SIMD3<Float>(0.40, 0.375, 0.335)
    static let paleGrey = SIMD3<Float>(0.42, 0.41, 0.39)

    init(scene: Scene) {
        let weaveA = scene.add(ItemTextures.fabricAlbedo())
        let weaveN = scene.add(ItemTextures.fabricNormal())
        let crinkle = scene.add(ItemTextures.crinkleNormal())
        let dust = scene.add(ItemTextures.dustAlbedo())

        var m = Material(name: "items.fabric", baseColor: SIMD3(1, 1, 1), roughness: 0.92)
        m.baseColorTexture = weaveA
        m.normalTexture = weaveN
        m.normalScale = 1
        fabric = scene.add(m)

        m = Material(name: "items.webbing", baseColor: SIMD3(1, 1, 1), roughness: 0.88)
        m.baseColorTexture = weaveA
        m.normalTexture = weaveN
        webbing = scene.add(m)

        m = Material(name: "items.paint", baseColor: SIMD3(1, 1, 1), roughness: 0.7)
        m.baseColorTexture = dust
        paint = scene.add(m)

        m = Material(name: "items.aluminium", baseColor: SIMD3(0.80, 0.80, 0.80), metallic: 1, roughness: 0.38)
        m.baseColorTexture = dust
        aluminium = scene.add(m)

        brightMetal = scene.add(Material(name: "items.brightmetal", baseColor: SIMD3(0.88, 0.88, 0.89), metallic: 1, roughness: 0.18))
        black = scene.add(Material(name: "items.black", baseColor: SIMD3(0.035, 0.034, 0.033), roughness: 0.5))

        m = Material(name: "items.kapton", baseColor: SIMD3(0.62, 0.30, 0.10), metallic: 1, roughness: 0.28)
        m.normalTexture = crinkle
        m.normalScale = 0.8
        kapton = scene.add(m)

        m = Material(name: "items.mylar", baseColor: SIMD3(0.80, 0.80, 0.81), metallic: 1, roughness: 0.4)
        m.normalTexture = crinkle
        m.normalScale = 1.3
        mylar = scene.add(m)

        m = Material(name: "items.cornercube", baseColor: SIMD3(0.55, 0.58, 0.62), metallic: 1, roughness: 0.07)
        cornerCube = scene.add(m)

        m = Material(name: "items.solarcell", baseColor: SIMD3(1, 1, 1), metallic: 0, roughness: 0.42)
        m.baseColorTexture = scene.add(ItemTextures.solarCellAlbedo())
        m.ormTexture = scene.add(ItemTextures.solarCellORM())
        m.normalTexture = scene.add(ItemTextures.solarCellNormal())
        solarCell = scene.add(m)

        m = Material(name: "items.panelback", baseColor: SIMD3(0.46, 0.45, 0.43), roughness: 0.6)
        m.baseColorTexture = dust
        panelBack = scene.add(m)

        m = Material(name: "items.flag", baseColor: SIMD3(1, 1, 1), roughness: 0.85)
        m.baseColorTexture = scene.add(ItemTextures.flagAlbedo())
        m.alphaMode = .mask
        m.alphaCutoff = 0.5
        m.doubleSided = true
        flagCloth = scene.add(m)

        goldAnodised = scene.add(Material(name: "items.goldanodised", baseColor: SIMD3(0.72, 0.58, 0.36), metallic: 1, roughness: 0.42))
        cable = scene.add(Material(name: "items.cable", baseColor: SIMD3(0.44, 0.43, 0.41), roughness: 0.6))
        m = Material(name: "items.rubber", baseColor: SIMD3(1, 1, 1), roughness: 0.85)
        m.baseColorTexture = dust
        rubber = scene.add(m)
        lens = scene.add(Material(name: "items.lens", baseColor: SIMD3(0.02, 0.022, 0.03), roughness: 0.04))

        func foil(_ name: String, _ c: SIMD3<Float>, _ r: Float, metallic: Float = 1) -> MaterialID {
            var f = Material(name: name, baseColor: c, metallic: metallic, roughness: r)
            f.normalTexture = crinkle
            f.normalScale = 0.6
            return scene.add(f)
        }
        foilGold = foil("items.foil.gold", SIMD3(0.78, 0.50, 0.17), 0.2)
        foilAged = foil("items.foil.aged", SIMD3(0.45, 0.24, 0.09), 0.34)
        foilSilver = foil("items.foil.silver", SIMD3(0.84, 0.84, 0.85), 0.15)
        foilInconel = foil("items.foil.inconel", SIMD3(0.42, 0.40, 0.37), 0.4)
    }
}

/// Procedural textures for the items. uvs are in metres unless noted; a texture
/// covers one uv unit.
enum ItemTextures {
    /// Beta cloth: a fine plain weave (≈1 mm threads at this scale: 1 uv = 0.25 m of cloth when
    /// geometry uses `fabricUVScale`), mottled dust, darker in the creases' general areas.
    static let fabricUVScale: Float = 4

    static func fabricAlbedo() -> TextureAsset {
        TextureGen.color(name: "items.fabric.albedo", width: 512) { u, v in
            let weave = weaveHeight(u, v)
            let mottle = Noise.tileableFBM(u * 6, v * 6, period: 6, octaves: 4, seed: 401)
            let speck = Noise.tileable(u * 180, v * 180, period: 180, seed: 402)
            var k: Float = 0.9 + 0.08 * weave + 0.18 * (mottle - 0.5)
            if speck > 0.9 { k *= 0.86 }
            return SIMD4(SIMD3(repeating: k), 1)
        }
    }

    /// Weave in [0, 1]: over/under threads, 128 per texture repeat each way.
    static func weaveHeight(_ u: Float, _ v: Float) -> Float {
        let n: Float = 128
        let fu = u * n, fv = v * n
        let iu = Int(floor(fu)), iv = Int(floor(fv))
        let over = (iu + iv) & 1 == 0
        let a = sin((fu - floor(fu)) * .pi), b = sin((fv - floor(fv)) * .pi)
        return over ? a * (0.6 + 0.4 * b) : b * (0.6 + 0.4 * a)
    }

    static func fabricNormal() -> TextureAsset {
        TextureGen.normalMap(name: "items.fabric.normal", width: 1024, texelSize: 0.25 / 1024, strength: 1) { u, v in
            // Fine weave plus soft wrinkles: ridged noise stretched one way makes crease lines.
            let weave = weaveHeight(u, v) * 0.00012
            let r1 = Noise.tileableFBM(u * 3, v * 9, period: 3, octaves: 4, seed: 411)
            let r2 = Noise.tileableFBM(u * 8, v * 4, period: 4, octaves: 3, seed: 412)
            let crease = (1 - abs(r1 - 0.5) * 2)
            let crease2 = (1 - abs(r2 - 0.5) * 2)
            return weave + pow(crease, 6) * 0.0016 + pow(crease2, 8) * 0.0009
        }
    }

    /// Crinkled foil: facets and sharp creases (ridged noise at several scales). 1 uv ≈ 0.3 m.
    static func crinkleNormal() -> TextureAsset {
        TextureGen.normalMap(name: "items.crinkle.normal", width: 1024, texelSize: 0.3 / 1024, strength: 1) { u, v in
            var h: Float = 0
            var amp: Float = 0.004, f: Float = 4
            for o in 0..<4 {
                let n = Noise.tileable(u * f, v * f, period: Int(f), seed: 420 + UInt32(o))
                let m = Noise.tileable(u * f * 1.7 + 0.3, v * f * 1.7 + 0.7, period: Int(f * 1.7 + 0.5), seed: 430 + UInt32(o))
                h += amp * (1 - abs(n - 0.5) * 2) + amp * 0.5 * (1 - abs(m - 0.5) * 2)
                amp *= 0.5
                f *= 2
            }
            return h
        }
    }

    /// Generic dust mottle for paint, metal and rubber (1 uv = 1 m).
    static func dustAlbedo() -> TextureAsset {
        TextureGen.color(name: "items.dust.albedo", width: 512) { u, v in
            let n = Noise.tileableFBM(u * 10, v * 10, period: 10, octaves: 5, seed: 441)
            let s = Noise.tileable(u * 160, v * 160, period: 160, seed: 442)
            var k: Float = 0.92 + 0.16 * (n - 0.5)
            if s > 0.88 { k *= 0.85 }
            return SIMD4(SIMD3(repeating: k), 1)
        }
    }

    // MARK: Solar cells

    /// One texture repeat = 4 cells along × 16 cells across the panel; each cell 5.5 × 0.75 in
    /// (139.7 × 19.05 mm), so 1 uv = 0.5588 m along × 0.3048 m across. Geometry divides by these.
    static let cellRepeat = SIMD2<Float>(0.5588, 0.3048)

    /// Cell mask: 0 in a cell, 1 on the silver bus bars and gaps, graded at the edge.
    static func cellGrid(_ u: Float, _ v: Float) -> (gap: Float, finger: Float) {
        let cu = u * 4, cv = v * 16
        let fu = cu - floor(cu), fv = cv - floor(cv)
        // Gap 1.5 mm between cells (of 139.7 and 19.05 mm).
        let gu = min(fu, 1 - fu) * 139.7, gv = min(fv, 1 - fv) * 19.05
        let gap: Float = (gu < 0.9 || gv < 0.9) ? 1 : 0
        // Contact fingers across the narrow cell every ~3.5 mm, and a bus bar along one edge.
        let fingers = cu * 40
        let ff = fingers - floor(fingers)
        let finger: Float = (min(ff, 1 - ff) < 0.03 || fv > 0.93) ? 1 : 0
        return (gap, finger)
    }

    static func solarCellAlbedo() -> TextureAsset {
        TextureGen.color(name: "items.solarcell.albedo", width: 1024) { u, v in
            let g = cellGrid(u, v)
            let cell = Noise.tileable(floor(u * 4) + 0.5, floor(v * 16) + 0.5, period: 64, seed: 451)
            let blue = SIMD3<Float>(0.020, 0.026, 0.050) * (0.85 + 0.3 * cell)
            let silver = SIMD3<Float>(0.55, 0.55, 0.56)
            let dust = Noise.tileableFBM(u * 3, v * 3, period: 3, octaves: 3, seed: 452)
            var c = g.gap > 0 ? silver * 0.8 : (g.finger > 0 ? silver : blue)
            c += SIMD3(0.05, 0.045, 0.04) * dust   // a thin film of dust
            return SIMD4(c, 1)
        }
    }

    static func solarCellORM() -> TextureAsset {
        TextureGen.orm(name: "items.solarcell.orm", width: 512) { u, v in
            let g = cellGrid(u, v)
            // Grid: satin; cells: glossy cover glass (roughness ≈ 0.15), duller where dusty.
            let dust = Noise.tileableFBM(u * 3, v * 3, period: 3, octaves: 3, seed: 452)
            return g.gap > 0 || g.finger > 0 ? SIMD3(1, 1, 0) : SIMD3(1, 0.36 + 0.4 * dust, 0)
        }
    }

    static func solarCellNormal() -> TextureAsset {
        TextureGen.normalMap(name: "items.solarcell.normal", width: 1024, texelSize: cellRepeat.x / 1024, strength: 1) { u, v in
            cellGrid(u, v).gap > 0 ? -0.0006 : 0
        }
    }

    // MARK: Flag

    /// The flag cloth in its own uv (u 0 at the hoist → 1 at the fly, v 0 at the top hem →
    /// 1 at the bottom). Bleached nylon: near-white with the stripes and canton a faint
    /// pink-grey and blue-grey ghost; dust in the weave; alpha cuts a frayed, torn fly edge
    /// and a few splits (the film is brittle after 57 years of UV).
    static func flagAlbedo() -> TextureAsset {
        TextureGen.color(name: "items.flag.albedo", width: 1024, height: 512) { u, v in
            let stripe = Int(floor(v * 13))
            let red = stripe % 2 == 0
            let canton = u < 0.4 && v < 7.0 / 13.0
            var c = SIMD3<Float>(0.66, 0.645, 0.61)
            if canton {
                c = SIMD3(0.56, 0.575, 0.60)
                // Star ghosts: 50 stars in offset rows, faintly whiter.
                let su = u / 0.4 * 12, sv = v / (7.0 / 13.0) * 10
                let iu = Int(floor(su)), iv = Int(floor(sv))
                if (iu + iv) & 1 == 1 && iu >= 1 && iu <= 11 && iv >= 1 && iv <= 9 {
                    let d = simd_length(SIMD2(su - floor(su) - 0.5, (sv - floor(sv) - 0.5) * 0.9))
                    if d < 0.3 { c = SIMD3(0.63, 0.63, 0.62) }
                }
            } else if red {
                c = SIMD3(0.64, 0.585, 0.56)
            }
            let n = Noise.tileableFBM(u * 9, v * 5, period: 9, octaves: 4, seed: 461)
            c *= 0.92 + 0.16 * (n - 0.5)
            // Grime near the hoist (the staff sleeve) and along the bottom.
            let hoist: Float = max(0, 1 - u / 0.06)
            let hem: Float = max(0, (v - 0.85) / 0.15)
            c *= 1 - 0.12 * hoist - 0.08 * hem
            // Fray: the fly edge is ragged; splits run in from it along the threads.
            let ragged = 0.94 - 0.07 * Noise.tileableFBM(v * 14, 0.5, period: 14, octaves: 4, seed: 462)
            var alpha: Float = u < ragged ? 1 : 0
            let splitRow = Noise.tileable(v * 40, 0.5, period: 40, seed: 463)
            if splitRow > 0.9 && u > 0.7 + 0.25 * Noise.tileable(v * 7, 0.2, period: 7, seed: 464) { alpha = 0 }
            // A small torn hole low in the fly half.
            let hole = simd_length(SIMD2((u - 0.74) * 1.6, v - 0.78)) + 0.03 * Noise.tileableFBM(u * 30, v * 30, period: 30, octaves: 2, seed: 465)
            if hole < 0.045 { alpha = 0 }
            return SIMD4(c, alpha)
        }
    }
}
