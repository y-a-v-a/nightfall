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
        m.doubleSided = true
        flagCloth = scene.add(m)

        goldAnodised = scene.add(Material(name: "items.goldanodised", baseColor: SIMD3(0.72, 0.58, 0.36), metallic: 0.6, roughness: 0.5))
        // The TV cable's jacket: grey-white, a little rough; the dust it picked up is in the
        // vertex colour. uvs: 1 unit = `cableUVScale` m.
        m = Material(name: "items.cable", baseColor: SIMD3(0.6, 0.59, 0.57), roughness: 0.9)
        m.baseColorTexture = scene.add(ItemTextures.cableAlbedo())
        m.normalTexture = scene.add(ItemTextures.cableNormal())
        cable = scene.add(m)
        // The overshoe soles (and their insoles): silicone with soil pressed into it.
        m = Material(name: "items.rubber", baseColor: SIMD3(1, 1, 1), roughness: 0.9)
        m.baseColorTexture = scene.add(ItemTextures.soleAlbedo())
        m.normalTexture = scene.add(ItemTextures.soleNormal())
        rubber = scene.add(m)
        lens = scene.add(Material(name: "items.lens", baseColor: SIMD3(0.02, 0.022, 0.03), roughness: 0.04))

        // The blown-off scraps: films scuffed by the blast and 57 years of micrometeorites and
        // dust, so their glint is a soft sheen over a crumpled piece, not a mirror's sparkle
        // (`DebrisBuilder` gives them smooth normals too).
        func foil(_ name: String, _ c: SIMD3<Float>, _ r: Float, metallic: Float = 1) -> MaterialID {
            var f = Material(name: name, baseColor: c, metallic: metallic, roughness: r)
            f.normalTexture = crinkle
            f.normalScale = 0.3
            return scene.add(f)
        }
        // Rough enough, and the metal dulled enough, that a face turned square to an up-sun camera reads
        // as a dull sheen on a crumpled, dusty piece rather than a clipped white card or a spark: 57 years
        // of micrometeorite sandblasting and a film of dust have frosted the metal side. (At roughness
        // 0.6–0.88 and 0.5–0.9 metal the scraps came out as white flecks on the soil in the up-sun and
        // ladder views; a frosted film's forward sheen is broad and low, the lobe's peak a third lower
        // at 0.98 than at 0.88.)
        foilGold = foil("items.foil.gold", SIMD3(0.58, 0.38, 0.15), 0.97, metallic: 0.3)
        foilAged = foil("items.foil.aged", SIMD3(0.38, 0.22, 0.09), 0.98, metallic: 0.3)
        foilSilver = foil("items.foil.silver", SIMD3(0.46, 0.455, 0.44), 0.97, metallic: 0.25)
        foilInconel = foil("items.foil.inconel", SIMD3(0.36, 0.34, 0.31), 0.98, metallic: 0.3)

        // Chromel-R: cloth woven from fine nickel-chromium wire. Silvery grey with a metal sheen off
        // the threads, so a fold catching the light brightens like brushed steel rather than chalk,
        // its own basket weave in the albedo, roughness and normals (not the Beta cloth's mottled
        // glass-fibre weave, whose smudges read as plaster).
        m = Material(name: "items.chromel", baseColor: SIMD3(1, 1, 1), metallic: 1, roughness: 1)
        m.baseColorTexture = scene.add(ItemTextures.chromelAlbedo())
        m.ormTexture = scene.add(ItemTextures.chromelORM())
        m.normalTexture = scene.add(ItemTextures.chromelNormal())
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
            // The overshoe soles: their soil is already in their vertex colour (caked on the bottom and
            // rim, packed in the tread); at full strength the film greyed the blue out entirely.
            rubber: R(base: SIMD3(repeating: 0.92), dust: d, strength: 0.35),
            // The metal cloth walked in the soil: dust ground into the weave (in the vertex colour) and a
            // film over it, lying as soil on its upward faces, so the shoe belongs to the ground.
            chromel: R(base: SIMD3(repeating: ItemTextures.chromelMean), dust: d, strength: 0.55, film: true, refine: false),
            black: R(base: SIMD3(0.1, 0.097, 0.094), dust: d, clean: 0.35, strength: 0.8),
            aluminium: R(base: SIMD3(repeating: 0.8 * 0.92), dust: dullMetal, clean: 0.7, strength: 0.85, film: true, refine: false),
            brightMetal: R(base: SIMD3(0.88, 0.88, 0.89), dust: dullMetal, strength: 0.4),
            lrrrFace: R(base: SIMD3(0.62, 0.62, 0.61) * 0.92, dust: d * 2, strength: 0.45),
            goldAnodised: R(base: SIMD3(0.72, 0.58, 0.36), dust: dullMetal, strength: 0.5),
            kapton: R(base: SIMD3(0.62, 0.30, 0.10), dust: SIMD3(0.36, 0.26, 0.16), strength: 0.35),
            mylar: R(base: SIMD3(0.80, 0.80, 0.81), dust: dullMetal, strength: 0.4),
            // The scraps lie in the open: dust settled on them and in their creases (more than the 0.3 that
            // left them clean metal).
            foilGold: R(base: SIMD3(0.58, 0.38, 0.15), dust: SIMD3(0.3, 0.24, 0.15), strength: 0.6),
            foilAged: R(base: SIMD3(0.38, 0.22, 0.09), dust: SIMD3(0.26, 0.19, 0.12), strength: 0.6),
            foilSilver: R(base: SIMD3(0.46, 0.455, 0.44), dust: SIMD3(0.3, 0.29, 0.27), strength: 0.6),
            foilInconel: R(base: SIMD3(0.36, 0.34, 0.31), dust: SIMD3(0.26, 0.25, 0.23), strength: 0.6),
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

    // MARK: Chromel-R

    /// One chromel texture repeat covers `chromelUVScale` m of cloth: 64 basket-weave cells of
    /// two yarns over two under, so a yarn is ~0.8 mm wide (a flat bundle of fine wires). The weave
    /// is in the relief and the gloss more than the albedo: at a metre it is a fine texture that
    /// catches the low sun on every fold, not a printed pattern (the 3.6 mm yarns of before read as
    /// a coarse basket weave over a toy shoe).
    static let chromelUVScale: Float = 0.1
    static let chromelCells: Float = 64

    /// Height of the basket weave in [0, 1] at chromel uv (one repeat per unit).
    static func chromelWeave(_ u: Float, _ v: Float) -> Float {
        let fu = u * chromelCells, fv = v * chromelCells
        let iu = Int(floor(fu)), iv = Int(floor(fv))
        let over = (iu + iv) & 1 == 0
        // Two parallel yarns per cell, each a rounded ridge; the warp runs along v in "over" cells,
        // the weft along u in the others, dipping at the cell's ends where it goes under.
        let a = fu - floor(fu), b = fv - floor(fv)
        let across = over ? a : b, along = over ? b : a
        let yarn = sin(fmodf(across * 2, 1) * .pi)
        let dip = 0.75 + 0.25 * sin(along * .pi)
        return yarn * dip
    }

    /// Mean albedo of `chromelAlbedo` (for `ItemWeather`).
    static let chromelMean: Float = 0.55

    static func chromelAlbedo() -> TextureAsset {
        TextureGen.color(name: "items.chromel.albedo", width: 1024) { u, v in
            let w = chromelWeave(u, v)
            // Silvery grey wire on the crowns, darker in the interstices where dust sits (a low
            // contrast: a strong weave in the albedo prints a basket pattern); the yarn bundles vary a
            // little; slow tarnish and grime over a few centimetres.
            let bundle = Noise.tileable(u * 48, v * 48, period: 48, seed: 521)
            let tarnish = Noise.tileableFBM(u * 6, v * 6, period: 6, octaves: 3, seed: 522)
            let k: Float = 0.52 + 0.07 * w + 0.05 * (bundle - 0.5) + 0.1 * (tarnish - 0.5)
            return SIMD4(SIMD3(k, k, k * 0.985), 1)
        }
    }

    static func chromelORM() -> TextureAsset {
        TextureGen.orm(name: "items.chromel.orm", width: 1024) { u, v in
            let w = chromelWeave(u, v)
            // Satin metal on the wires' crowns; between them, and in patches, the soil ground into the
            // weave, which is matte and not metal: so the cloth reads as dusty metal fabric, a grey
            // that keeps its tone facing the black sky, with a sheen off the crowns towards the sun
            // (all metal, it mirrored the black sky and went dark as plastic).
            // The crowns are bare wire, polished by flexing: metal and fairly smooth, so a fold turned to
            // the sun shines like brushed steel; the soil ground in between them stays matte. (At 0.3 to
            // 0.75 metal and roughness 0.5 to 0.6 the cloth at a metre read as plain grey canvas.)
            let tarnish = Noise.tileableFBM(u * 6, v * 6, period: 6, octaves: 3, seed: 522)
            let metal = min(1, max(0, 0.45 + 0.55 * w - 0.4 * (tarnish - 0.5)))
            return SIMD3(1 - 0.25 * (1 - w), 0.5 - 0.2 * w + 0.14 * (tarnish - 0.5), metal)
        }
    }

    static func chromelNormal() -> TextureAsset {
        TextureGen.normalMap(name: "items.chromel.normal", width: 1024, texelSize: chromelUVScale / 1024, strength: 1) { u, v in
            // The yarns' relief (~0.08 mm over a 0.8 mm yarn: each yarn a rounded bundle that catches the
            // sun along its crown), and the faint lumpiness of the cloth.
            let lumps = Noise.tileableFBM(u * 12, v * 12, period: 12, octaves: 3, seed: 523)
            return chromelWeave(u, v) * 0.00008 + lumps * 0.0002
        }
    }

    // MARK: Overshoe soles

    /// The overshoe soles' silicone with the soil walked into it: one repeat per `soleUVScale` m.
    static let soleUVScale: Float = 0.08

    /// Grains of soil pressed into the rubber (a fraction of a millimetre to a millimetre), darker
    /// and lighter, a few grit specks, and smears over a centimetre or two. Mean ≈ 0.92.
    static func soleAlbedo() -> TextureAsset {
        TextureGen.color(name: "items.sole.albedo", width: 512) { u, v in
            let smear = Noise.tileableFBM(u * 5, v * 5, period: 5, octaves: 4, seed: 531)
            let grain = Noise.tileable(u * 150, v * 150, period: 150, seed: 532)
            let grit = Noise.tileable(u * 55, v * 55, period: 55, seed: 533)
            var k: Float = 0.92 + 0.34 * (smear - 0.5)
            if grain > 0.7 { k *= 0.72 } else if grain < 0.28 { k *= 1.2 }
            if grit > 0.8 { k *= 0.78 }
            return SIMD4(SIMD3(repeating: k), 1)
        }
    }

    static func soleNormal() -> TextureAsset {
        TextureGen.normalMap(name: "items.sole.normal", width: 512, texelSize: soleUVScale / 512, strength: 1) { u, v in
            let grain = Noise.tileable(u * 150, v * 150, period: 150, seed: 532)
            let lumps = Noise.tileableFBM(u * 10, v * 10, period: 10, octaves: 3, seed: 534)
            return grain * 0.00007 + lumps * 0.00025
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
        // Soft wrinkles in the cloth's own metres: slow undulations only. (A network of ridged
        // creases on top shaded as terraced blotches under the low sun, like a contour map.)
        let x = u * 1.52, y = v * 0.91
        h += 0.0006 * Noise.fbm(x * 7, y * 7, octaves: 3, seed: 473)
        // The hems: the fly edge turned under and double-stitched 1.5 cm in, the bottom edge 1 cm in;
        // the doubled cloth stands a fraction of a millimetre proud and the stitch lines sink.
        let fly = (1 - u) * 1.52, bottom = (1 - v) * 0.91
        func hem(_ d: Float, _ w: Float) -> Float {
            let band = 0.00012 * (1 - ItemTextures.smooth01((d - w) / 0.002))
            let stitch = 0.00008 * exp(-pow((d - w + 0.003) / 0.0007, 2))
            return band - stitch
        }
        h += hem(fly, 0.015) + hem(bottom, 0.01)
        // Nylon grain: isotropic, a few texels across (the threads themselves are finer).
        h += 0.000012 * Noise.perlin(x * 420, y * 420, seed: 475)
        return h
    }

    /// The flag's colours after 57 years of unfiltered sunlight (linear): the nylon bleached to a
    /// cream white, the red and blue dyes faded but not to pastel: the stripes are still a dull brick
    /// red and the canton a greyed navy, so the design reads at any distance the gallery looks from
    /// (stripes ~2.8× darker than the white, the canton ~3.3×). Paler, under the low sun's highlights,
    /// they came out pink and lavender; as strong as the new cloth's, the close-up read as a clean
    /// printed sheet: the dyes have greyed as they faded.
    static let flagWhite = SIMD3<Float>(0.56, 0.548, 0.515)
    static let flagRed = SIMD3<Float>(0.36, 0.155, 0.135)
    static let flagBlue = SIMD3<Float>(0.155, 0.17, 0.27)

    /// The flag's design at a point of the cloth (metres from the hoist-top corner; x along the
    /// fly, y down the hoist): 13 stripes, red at top and bottom, and the canton over seven of them,
    /// 2/5 of the fly wide, with the 50 stars of 1960 in nine offset rows (6, 5, 6, …), each 0.0616
    /// of the hoist across, pointing up. Returns (red, blue, star) coverages over a texel `texel` m
    /// wide (antialiased). Used by `flagAlbedo` and the tests.
    static func flagDesign(x: Float, y: Float, texel: Float) -> (red: Float, blue: Float, star: Float) {
        let W: Float = 1.52, H: Float = 0.91
        let cantonW = 0.4 * W, cantonH = H * 7 / 13
        // Box-filtered coverage of a step at distance d (positive inside).
        func cover(_ d: Float) -> Float { min(max(0.5 + d / texel, 0), 1) }
        // Stripes: distance to the nearest stripe edge, signed positive inside a red stripe.
        let sy = y / H * 13
        let k = floor(sy)
        let inRed = Int(k) % 2 == 0
        let edge = min(sy - k, k + 1 - sy) * H / 13
        let red = cover(inRed ? edge : -edge)
        let inCanton = min(cantonW - x, cantonH - y)
        let blue = cover(inCanton)
        var star: Float = 0
        if inCanton > -texel {
            let dx = cantonW / 12, dy = cantonH / 10
            let col = (x / dx).rounded(), row = (y / dy).rounded()
            // Rows 1, 3, … 9 carry six stars (columns 1, 3, … 11), rows 2, 4, 6, 8 five (2 … 10);
            // check the nearest few lattice points.
            var best: Float = .infinity
            for r in [row - 1, row, row + 1] where r >= 1 && r <= 9 {
                for c in [col - 1, col, col + 1] where c >= 1 && c <= 11 && (Int(c) + Int(r)) % 2 == 0 {
                    // Star centred on the lattice point, one point upwards (−y).
                    let p = SIMD2(x - c * dx, -(y - r * dy))
                    best = min(best, starDistance(p, radius: 0.0616 * H / 2))
                }
            }
            star = cover(-best)
        }
        return (red * (1 - blue), blue, star * blue)
    }

    /// Signed distance (m, negative inside) to a regular five-pointed star of outer `radius`
    /// centred at the origin, one point along +y (Quilez's exact star).
    static func starDistance(_ q: SIMD2<Float>, radius r: Float) -> Float {
        let k1 = SIMD2<Float>(0.809016994, -0.587785252)
        let k2 = SIMD2<Float>(-k1.x, k1.y)
        var p = SIMD2(abs(q.x), q.y)
        p -= 2 * max(simd_dot(k1, p), 0) * k1
        p -= 2 * max(simd_dot(k2, p), 0) * k2
        p.x = abs(p.x)
        p.y -= r
        // Inner radius ratio of a regular pentagram: 0.381966.
        let rf: Float = 0.381966
        let ba = rf * SIMD2(-k1.y, k1.x) - SIMD2(0, 1)
        let h = min(max(simd_dot(p, ba) / simd_dot(ba, ba), 0), r)
        let s: Float = p.y * ba.x - p.x * ba.y > 0 ? 1 : -1
        return simd_length(p - ba * h) * s
    }

    /// The flag cloth in its own uv (u 0 at the hoist → 1 at the fly, v 0 at the top hem →
    /// 1 at the bottom). Bleached nylon (reference 7: "probably ... bleached white"): evenly
    /// faded, the whole cloth lay in the same sun, so the dyes paled together; a faint grain
    /// of the nylon, the seams between the stripes, grime in the hoist sleeve and along the
    /// bottom where it lies on the soil, and the hems' doubled cloth a shade darker. The
    /// edges are whole (the fly edge's hem holds the threads), so no alpha cut-outs.
    static func flagAlbedo() -> TextureAsset {
        let w = flagTextureWidth, texel = 1.52 / Float(w)
        return TextureGen.color(name: "items.flag.albedo", width: w, height: w / 2) { u, v in
            let x = u * 1.52, y = v * 0.91
            let d = flagDesign(x: x, y: y, texel: texel)
            var c = flagWhite
            c = simd_mix(c, flagRed, SIMD3(repeating: d.red))
            c = simd_mix(c, flagBlue, SIMD3(repeating: d.blue))
            c = simd_mix(c, flagWhite * 0.97, SIMD3(repeating: d.star))
            // Seam lines between the stripes, a hair darker (the stitching held a little dust).
            let sv = v * 13
            let e = min(sv - floor(sv), 1 - (sv - floor(sv))) * 0.91 / 13
            if u > 0.4 || v > 7.0 / 13.0 { c *= 1 - 0.05 * exp(-pow(e / 0.0012, 2)) }
            // Even bleaching: only a slow, faint variation (±3 %) and the nylon's grain (±2 %).
            let slow = Noise.tileableFBM(u * 3, v * 2, period: 3, octaves: 2, seed: 461)
            let grain = Noise.tileable(u * 700, v * 420, period: 700, seed: 467)
            c *= 1 + 0.06 * (slow - 0.5) + 0.04 * (grain - 0.5)
            // Grime near the hoist (the staff sleeve) and along the bottom; the hems a shade darker.
            let hoist: Float = max(0, 1 - u / 0.05)
            let bottom: Float = max(0, (v - 0.9) / 0.1)
            let hems: Float = ((1 - u) * 1.52 < 0.015 || (1 - v) * 0.91 < 0.01) ? 1 : 0
            c *= 1 - 0.12 * hoist - 0.07 * bottom - 0.04 * hems
            return SIMD4(c, 1)
        }
    }
}
