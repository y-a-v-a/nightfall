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
    /// The LRRR face plate round the cubes: bead-blasted, dust-filmed aluminium (satin, part
    /// diffuse), so the panel reads silver round the dark eyes even out of the sun.
    let lrrrFace: MaterialID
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
    /// Chromel-R: woven stainless-steel cloth (the overshoe uppers), a dull metallic weave.
    let chromel: MaterialID

    /// Dust lying in deposits on the upward faces of white cloth, paint and metal (and on the LEC):
    /// the soil's photometry (`ShadingModel.regolith`) and a fine dust's albedo, so a deposit reads
    /// as the ground does from every side. Vertex colour: a slight mottle.
    let dust: MaterialID

    /// How each material takes dust (`ItemWeather`); materials missing here are left alone.
    let weather: [MaterialID: ItemWeather.Response]

    /// Dust tones (linear) for vertex colours. The white under the dust: Beta cloth and white paint,
    /// near neutral; with the cloth texture and the weathering's `clean` 0.75 it comes to ~0.32
    /// (clean Beta cloth is ~0.75, the visitors' new suits ~0.7). The film of fine dust over it
    /// (`ItemWeather.filmAlbedo`) and its deposits are laid on per face.
    static let dustyWhite = SIMD3<Float>(0.49, 0.47, 0.44)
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
        m.normalScale = 0.3
        fabric = scene.add(m)

        m = Material(name: "items.webbing", baseColor: SIMD3(1, 1, 1), roughness: 0.88)
        m.baseColorTexture = scene.add(ItemTextures.webbingAlbedo())
        m.normalTexture = scene.add(ItemTextures.webbingNormal())
        webbing = scene.add(m)

        m = Material(name: "items.paint", baseColor: SIMD3(1, 1, 1), roughness: 0.7)
        m.baseColorTexture = dust
        paint = scene.add(m)

        m = Material(name: "items.aluminium", baseColor: SIMD3(0.80, 0.80, 0.80), metallic: 1, roughness: 0.38)
        m.baseColorTexture = dust
        aluminium = scene.add(m)

        brightMetal = scene.add(Material(name: "items.brightmetal", baseColor: SIMD3(0.88, 0.88, 0.89), metallic: 1, roughness: 0.18))
        // Black anodising and paint: the base is raised so dust can lighten it; `ItemWeather`
        // brings clean faces back down to 0.035 (its `clean` multiplier).
        black = scene.add(Material(name: "items.black", baseColor: SIMD3(0.1, 0.097, 0.094), roughness: 0.5))

        m = Material(name: "items.kapton", baseColor: SIMD3(0.62, 0.30, 0.10), metallic: 1, roughness: 0.28)
        m.normalTexture = crinkle
        m.normalScale = 0.8
        kapton = scene.add(m)

        m = Material(name: "items.mylar", baseColor: SIMD3(0.80, 0.80, 0.81), metallic: 1, roughness: 0.4)
        m.normalTexture = crinkle
        m.normalScale = 1.3
        mylar = scene.add(m)

        // Seen off the retro direction a corner cube sends the eye back out past the viewer, to
        // the black sky: what shows is the silica's front face (4 % Fresnel, a sun or ground
        // glint) over black. A single traced bounce off mirror facets would show the ground
        // instead and turn the dark eyes grey (reference 5.5: "round dark eyes").
        m = Material(name: "items.cornercube", baseColor: SIMD3(0.004, 0.0045, 0.006), metallic: 0, roughness: 0.05)
        cornerCube = scene.add(m)

        m = Material(name: "items.lrrrface", baseColor: SIMD3(0.62, 0.62, 0.61), metallic: 0.55, roughness: 0.5)
        m.baseColorTexture = dust
        lrrrFace = scene.add(m)

        m = Material(name: "items.solarcell", baseColor: SIMD3(1, 1, 1), metallic: 0, roughness: 0.42)
        m.baseColorTexture = scene.add(ItemTextures.solarCellAlbedo())
        m.ormTexture = scene.add(ItemTextures.solarCellORM())
        m.normalTexture = scene.add(ItemTextures.solarCellNormal())
        solarCell = scene.add(m)

        m = Material(name: "items.panelback", baseColor: SIMD3(0.46, 0.45, 0.43), roughness: 0.6)
        m.baseColorTexture = dust
        panelBack = scene.add(m)

        m = Material(name: "items.flag", baseColor: SIMD3(1, 1, 1), roughness: 0.8)
        m.baseColorTexture = scene.add(ItemTextures.flagAlbedo())
        m.normalTexture = scene.add(ItemTextures.flagNormal())
        m.alphaMode = .mask
        m.alphaCutoff = 0.5
        m.doubleSided = true
        flagCloth = scene.add(m)

        goldAnodised = scene.add(Material(name: "items.goldanodised", baseColor: SIMD3(0.72, 0.58, 0.36), metallic: 0.6, roughness: 0.5))
        // The TV cable's jacket: grey-white, a little rough; the dust it picked up is in the
        // vertex colour. uvs: 1 unit = `cableUVScale` m.
        m = Material(name: "items.cable", baseColor: SIMD3(0.6, 0.59, 0.57), roughness: 0.9)
        m.baseColorTexture = scene.add(ItemTextures.cableAlbedo())
        m.normalTexture = scene.add(ItemTextures.cableNormal())
        cable = scene.add(m)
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

        // Stainless-steel cloth: a dull metal sheen off the threads, so a fold catching the light
        // brightens like brushed steel rather than chalk.
        m = Material(name: "items.chromel", baseColor: SIMD3(0.6, 0.6, 0.59), metallic: 0.55, roughness: 0.48)
        m.baseColorTexture = weaveA
        m.normalTexture = weaveN
        m.normalScale = 1.1
        chromel = scene.add(m)

        m = Material(name: "items.dust", baseColor: ItemWeather.depositAlbedo / 0.92, roughness: 1)
        m.shadingModel = .regolith
        m.baseColorTexture = dust
        self.dust = scene.add(m)

        let d = ItemWeather.dustAlbedo
        typealias R = ItemWeather.Response
        let dullMetal = SIMD3<Float>(0.46, 0.45, 0.43)
        weather = [
            // White cloth and paint after 57 years: dulled all over (UV, thermal cycling, the dust
            // ground into the weave), then the film of dust on top. Bases are the textures' means
            // (the cloth's with its grime). Bare aluminium takes the film too (no refinement: rods
            // and frames would gain tens of thousands of triangles), so the PLSS's OPS plate and
            // the frames read dull rather than bright.
            fabric: R(base: SIMD3(repeating: 0.86), dust: d, clean: 0.75, film: true),
            webbing: R(base: SIMD3(repeating: 0.86), dust: d, clean: 0.75, film: true),
            paint: R(base: SIMD3(repeating: 0.92), dust: d, clean: 0.75, film: true),
            panelBack: R(base: SIMD3(0.46, 0.45, 0.43) * 0.92, dust: d, film: true),
            cable: R(base: SIMD3(0.6, 0.59, 0.57) * 0.9, dust: d),
            rubber: R(base: SIMD3(repeating: 0.92), dust: d),
            chromel: R(base: SIMD3(repeating: 0.6 * 0.86), dust: d, strength: 0.8),
            black: R(base: SIMD3(0.1, 0.097, 0.094), dust: d, clean: 0.35, strength: 0.8),
            aluminium: R(base: SIMD3(repeating: 0.8 * 0.92), dust: dullMetal, clean: 0.7, strength: 0.85, film: true, refine: false),
            brightMetal: R(base: SIMD3(0.88, 0.88, 0.89), dust: dullMetal, strength: 0.4),
            lrrrFace: R(base: SIMD3(0.62, 0.62, 0.61) * 0.92, dust: d * 2, strength: 0.45),
            goldAnodised: R(base: SIMD3(0.72, 0.58, 0.36), dust: dullMetal, strength: 0.5),
            kapton: R(base: SIMD3(0.62, 0.30, 0.10), dust: SIMD3(0.36, 0.26, 0.16), strength: 0.35),
            mylar: R(base: SIMD3(0.80, 0.80, 0.81), dust: dullMetal, strength: 0.4),
            foilGold: R(base: SIMD3(0.78, 0.50, 0.17), dust: SIMD3(0.42, 0.3, 0.16), strength: 0.3),
            foilAged: R(base: SIMD3(0.45, 0.24, 0.09), dust: SIMD3(0.3, 0.2, 0.12), strength: 0.3),
            foilSilver: R(base: SIMD3(0.84, 0.84, 0.85), dust: dullMetal, strength: 0.3),
            foilInconel: R(base: SIMD3(0.42, 0.40, 0.37), dust: SIMD3(0.3, 0.28, 0.25), strength: 0.3),
        ]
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
            // Grime worked into the weave (only the 1969 cloth uses this texture): smudges a few
            // centimetres across, grit specks; it reads at a couple of metres, where the vertex
            // drifts are too coarse.
            let smudge = Noise.tileableFBM(u * 9 + 0.37, v * 9, period: 9, octaves: 4, seed: 403)
            let grit = Noise.tileable(u * 70, v * 70, period: 70, seed: 404)
            k *= 1 - 0.25 * smooth01((smudge - 0.45) / 0.25) - 0.175 * smooth01((grit - 0.7) / 0.15)
            return SIMD4(SIMD3(repeating: k), 1)
        }
    }

    static func smooth01(_ x: Float) -> Float { let t = min(max(x, 0), 1); return t * t * (3 - 2 * t) }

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

    // MARK: Webbing and cable

    /// Webbing (straps, the LEC): a 2/2 twill of ~1.6 mm yarns at 1 uv = 1 m (as `IG.strap`
    /// lays its uvs: across the strap in u, along it in v).
    static func webbingHeight(_ u: Float, _ v: Float) -> Float {
        let n: Float = 640
        let fu = u * n, fv = v * n
        let iu = Int(floor(fu)), iv = Int(floor(fv))
        // Twill: the float steps one yarn per pick, giving diagonal ribs.
        let phase = ((iu - iv) % 4 + 4) % 4
        let a = sin((fu - floor(fu)) * .pi), b = sin((fv - floor(fv)) * .pi)
        return phase < 2 ? b * (0.55 + 0.45 * a) : a * (0.4 + 0.3 * b)
    }

    static func webbingAlbedo() -> TextureAsset {
        TextureGen.color(name: "items.webbing.albedo", width: 1024) { u, v in
            let w = webbingHeight(u * 0.5, v * 0.5)
            let mottle = Noise.tileableFBM(u * 24, v * 24, period: 24, octaves: 3, seed: 481)
            let k: Float = 0.82 + 0.1 * w + 0.14 * (mottle - 0.5)
            return SIMD4(SIMD3(repeating: k), 1)
        }
    }

    static func webbingNormal() -> TextureAsset {
        TextureGen.normalMap(name: "items.webbing.normal", width: 2048, texelSize: 1.0 / 2048, strength: 1) { u, v in
            let fuzz = Noise.tileable(u * 900, v * 900, period: 900, seed: 482)
            return webbingHeight(u, v) * 0.00028 + fuzz * 0.00003
        }
    }

    /// The cable's jacket, one repeat per `cableUVScale` metres: a fine grain, faint
    /// lengthwise extrusion lines, a few scuffs where it was dragged.
    static let cableUVScale: Float = 0.05

    static func cableAlbedo() -> TextureAsset {
        TextureGen.color(name: "items.cable.albedo", width: 256) { u, v in
            let n = Noise.tileableFBM(u * 4, v * 4, period: 4, octaves: 4, seed: 491)
            let scuff = Noise.tileable(u * 3, v * 12, period: 12, seed: 492)
            var k: Float = 0.9 + 0.14 * (n - 0.5)
            if scuff > 0.78 { k *= 0.88 }
            return SIMD4(SIMD3(repeating: k), 1)
        }
    }

    static func cableNormal() -> TextureAsset {
        TextureGen.normalMap(name: "items.cable.normal", width: 512, texelSize: cableUVScale / 512, strength: 1) { u, v in
            let grain = Noise.tileableFBM(u * 32, v * 32, period: 32, octaves: 3, seed: 493)
            let lines = Noise.tileable(u * 48, v * 2, period: 48, seed: 494)
            return grain * 0.00006 + lines * 0.00004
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

    /// Texels across the flag texture (the cloth is 1.52 × 0.91 m: ~0.75 mm a texel, so the
    /// close-up, at ~0.45 mm a pixel, does not magnify the cloth into a blur).
    static let flagTextureWidth = 2048

    /// The flag's surface in its uv (one texture over the 1.52 × 0.91 m cloth): the creases of
    /// the folds it was packed in for 4 days (a grid: halved twice along its length,
    /// accordion-folded across), soft wrinkles between them, and the grain of the nylon.
    /// Everything is isotropic in the cloth (noise in metres, not in the 1.67:1 uv), so no
    /// wrinkle is drawn out into a streak along the stripes.
    static func flagNormal() -> TextureAsset {
        let w = flagTextureWidth
        return TextureGen.normalMap(name: "items.flag.normal", width: w, height: w / 2, texelSize: 1.52 / Float(w), strength: 1,
                                    flagHeight)
    }

    /// The cloth's relief (m) at flag uv (u, v), for `flagNormal`.
    static func flagHeight(_ u: Float, _ v: Float) -> Float {
        var h: Float = 0
        // Packing folds: valleys and ridges alternate; each crease wanders a little.
        // Mostly relaxed after decades: shallow, soft, and fading out along their length.
        for (k, at) in [Float(0.25), 0.5, 0.75].enumerated() {
            let d = (v - at - 0.006 * Noise.tileable(u * 9, Float(k), period: 9, seed: 471)) * 0.91
            let fade = 0.3 + 0.7 * Noise.tileable(u * 5 + 0.5, Float(k) + 3, period: 5, seed: 477)
            h += (k == 1 ? -1 : 1) * 0.00045 * fade * exp(-(d * d) / (2 * 0.006 * 0.006))
        }
        for k in [2, 4, 6] {
            let at = Float(k) / 8
            let d = (u - at - 0.004 * Noise.tileable(v * 7, Float(k), period: 7, seed: 472)) * 1.52
            let fade = 0.3 + 0.7 * Noise.tileable(v * 4 + 0.5, Float(k) + 7, period: 4, seed: 478)
            h += (k == 4 ? -1 : 1) * 0.00035 * fade * exp(-(d * d) / (2 * 0.007 * 0.007))
        }
        // Soft wrinkles in the cloth's own metres: slow undulations, and a network of shallow,
        // rounded creases (a ridged noise softened by a low power) a few centimetres apart.
        let x = u * 1.52, y = v * 0.91
        h += 0.0006 * Noise.fbm(x * 7, y * 7, octaves: 3, seed: 473)
        let warp = 0.35 * Noise.perlin(x * 6 + 3.1, y * 6, seed: 479)
        let r = 1 - abs(Noise.fbm(x * 13 + warp, y * 13 - warp, octaves: 2, seed: 474))
        h += 0.00045 * r * r * r
        // Nylon grain: isotropic, a few texels across (the threads themselves are finer).
        h += 0.000012 * Noise.perlin(x * 420, y * 420, seed: 475)
        return h
    }

    /// The flag cloth in its own uv (u 0 at the hoist → 1 at the fly, v 0 at the top hem →
    /// 1 at the bottom). Bleached nylon (reference 7: "probably ... bleached white"): the dyes
    /// have faded to a ghost, but not to nothing — the stripes are a pale dusty pink, ~12 %
    /// darker than the white ones, and the canton a pale slate blue ~25 % darker, so the
    /// pattern still reads at a few metres. The white stripes are a little greyer where the
    /// red dye ran into them along the stitched seams. Dust in the weave; alpha cuts a frayed,
    /// torn fly edge and a few splits (the film is brittle after 57 years of UV).
    static func flagAlbedo() -> TextureAsset {
        TextureGen.color(name: "items.flag.albedo", width: flagTextureWidth, height: flagTextureWidth / 2) { u, v in
            let sv = v * 13
            let stripe = Int(floor(sv))
            let red = stripe % 2 == 0
            let canton = u < 0.4 && v < 7.0 / 13.0
            var c = SIMD3<Float>(0.54, 0.53, 0.505)
            if canton {
                c = SIMD3(0.36, 0.40, 0.49)
                // Star ghosts: 50 stars in offset rows, faintly whiter.
                let su = u / 0.4 * 12, sv = v / (7.0 / 13.0) * 10
                let iu = Int(floor(su)), iv = Int(floor(sv))
                if (iu + iv) & 1 == 1 && iu >= 1 && iu <= 11 && iv >= 1 && iv <= 9 {
                    let d = simd_length(SIMD2(su - floor(su) - 0.5, (sv - floor(sv) - 0.5) * 0.9))
                    if d < 0.3 { c = SIMD3(0.50, 0.505, 0.50) }
                }
            } else if red {
                // Sun-faded unevenly: the dye survives a little better in patches.
                let fade = Noise.tileableFBM(u * 4 + 0.4, v * 3, period: 4, octaves: 3, seed: 466)
                c = SIMD3(0.53, 0.40, 0.375) + SIMD3(0.0, 0.04, 0.045) * (fade - 0.5) * 2
            } else {
                // Seam lines between stripes, a hair darker.
                let e = min(sv - floor(sv), 1 - (sv - floor(sv)))
                if e < 0.04 { c *= 0.95 }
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
