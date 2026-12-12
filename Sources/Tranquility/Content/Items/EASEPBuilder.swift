import DemoKit
import Foundation
import Nightfall
import simd

/// The Early Apollo Scientific Experiments Package south of the lander (reference 5.4, 5.5):
/// the Passive Seismic Experiment with its two solar wings, and the Laser Ranging
/// Retro-Reflector with its 10 × 10 corner cubes, plus what was discarded next to them.
///
/// Both are modelled in a local frame with +X north, +Y up, +Z east (`IG.basis(heading: 0)`),
/// origin on the ground under the pallet's centre.
enum EASEPBuilder {
    typealias M = ItemMaterials

    static func build(into cluster: inout ItemCluster, _ m: ItemMaterials, terrain: LunarTerrain, rng: ContentRNG) {
        var r = rng
        // The PSEP was levelled by eye ("the BB ended right in the middle"): upright, not on the slope.
        let psepFrame = IG.groundFrame(terrain, ItemLayout.psep, heading: 0, align: 0, footprint: 0.35)
        cluster.add("psep", IG.settle(psep(m), psepFrame, sink: 0.015, terrain))
        cluster.add("psep.pins", IG.settle(pins(m, rng: &r), IG.groundFrame(terrain, ItemLayout.psepPins, heading: 20, footprint: 0.1),
                                           sink: 0.004, terrain))
        // The LRRR was levelled with its bubble too.
        let lrrrFrame = IG.groundFrame(terrain, ItemLayout.lrrr, heading: 0, align: 0, footprint: 0.34)
        // Dustier than the average: at the usual amount the film's blotches crossed the deposit threshold all
        // over the base plate, white islands in the soil grey like camouflage; this much lays the soil over
        // the plate nearly everywhere, with the white paint showing at its raised edges and in a few gaps.
        cluster.add("lrrr", IG.settle(lrrr(m), lrrrFrame, sink: 0.015, terrain), weather: 1.4)
        // Evenly dust-filmed (no drifts or deposits: see `lrrrCover`).
        cluster.add("lrrr.cover", lrrrCover(m, terrain: terrain), weather: 0)
        cluster.add("lrrr.fitting", hockeyStick(m, terrain: terrain))
    }

    // MARK: Passive Seismic Experiment Package

    static func psep(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        let white = M.dustyWhite
        // Pallet: 26.25 × 24 in (0.667 E–W × 0.610 N–S), 9 in high. A light frame on four feet,
        // the electronics box wrapped in aluminised blanket, a ribbed aluminium top deck.
        let hx: Float = 0.305, hz: Float = 0.333, top: Float = 0.229
        for sx: Float in [-1, 1] { for sz: Float in [-1, 1] {
            // Feet and corner posts.
            b.add(Shapes.box(SIMD3(sx * hx - 0.025, 0, sz * hz - 0.025), SIMD3(sx * hx + 0.025, 0.012, sz * hz + 0.025)), m.aluminium)
            b.add(Shapes.chamferedBox(size: SIMD3(0.024, top - 0.012, 0.024), chamfer: 0.003,
                                      center: SIMD3(sx * (hx - 0.012), (top + 0.012) / 2, sz * (hz - 0.012))), m.aluminium)
        } }
        // Base frame rails.
        for sx: Float in [-1, 1] {
            b.add(Shapes.box(SIMD3(sx * hx - 0.012, 0.012, -hz), SIMD3(sx * hx + 0.012, 0.04, hz)), m.aluminium)
        }
        for sz: Float in [-1, 1] {
            b.add(Shapes.box(SIMD3(-hx, 0.012, sz * hz - 0.012), SIMD3(hx, 0.04, sz * hz + 0.012)), m.aluminium)
        }
        // Electronics box in its thermal blanket: puffy, quilted, crinkled.
        var blanket = Soft.box(SIMD3(-hx + 0.02, 0.04, -hz + 0.02), SIMD3(hx - 0.02, top - 0.01, hz - 0.02), radius: 0.015,
                               bulge: SIMD3(0.012, 0, 0.012), arc: 2, middle: 6)
        IG.lumpy(&blanket, seed: 501, amount: 0.004, scale: 14)
        b.add(IG.scaleUV(blanket, 3.3), m.mylar)
        // Top deck with stiffening ribs.
        b.add(Shapes.chamferedBox(size: SIMD3(2 * hx, 0.012, 2 * hz), chamfer: 0.003, center: SIMD3(0, top - 0.006, 0)), m.aluminium)
        for k in -2...2 {
            b.add(Shapes.box(SIMD3(-hx + 0.02, top, Float(k) * 0.12 - 0.004), SIMD3(hx - 0.02, top + 0.008, Float(k) * 0.12 + 0.004)), m.aluminium)
        }
        // Hex bolts round the deck edge and at the rib ends.
        for k in 0..<6 {
            let x = -hx + 0.012 + Float(k) * (2 * hx - 0.024) / 5
            for sz: Float in [-1, 1] {
                b.add(Shapes.cylinder(from: SIMD3(x, top, sz * (hz - 0.012)), to: SIMD3(x, top + 0.004, sz * (hz - 0.012)), radius: 0.0045, segments: 6), m.brightMetal)
            }
        }
        for k in -2...2 {
            for sx: Float in [-1, 1] {
                b.add(Shapes.cylinder(from: SIMD3(sx * (hx - 0.012), top, Float(k) * 0.12), to: SIMD3(sx * (hx - 0.012), top + 0.004, Float(k) * 0.12),
                                      radius: 0.0045, segments: 6), m.brightMetal)
            }
        }
        // Instruction placard on the deck: black anodised with raised bright lettering lines.
        let plc = SIMD3<Float>(0.21, top + 0.009, 0.215)
        b.add(Shapes.chamferedBox(size: SIMD3(0.07, 0.002, 0.05), chamfer: 0.0006, center: plc), m.black)
        for (k, lw) in [Float(0.05), 0.04, 0.046, 0.03].enumerated() {
            let z = plc.z - 0.016 + Float(k) * 0.0105
            b.add(Shapes.box(SIMD3(plc.x - 0.026, plc.y + 0.0008, z - 0.0013), SIMD3(plc.x - 0.026 + lw, plc.y + 0.0016, z + 0.0013)), m.brightMetal)
        }

        // Seismometer canister: 11 in (0.279 m) across, 9 in high, in a copper-amber thermal
        // cover (AS11-40-5947/5948), a reflective cap, a lip at the top.
        let cc = SIMD3<Float>(0.03, top + 0.008, -0.04)
        let cr: Float = 0.1395, ch: Float = 0.229
        var can = Shapes.lathe([SIMD2(0, 0), SIMD2(cr + 0.004, 0), SIMD2(cr + 0.006, 0.008), SIMD2(cr, 0.02), SIMD2(cr + 0.002, ch * 0.5),
                                SIMD2(cr, ch - 0.02), SIMD2(cr + 0.008, ch - 0.012), SIMD2(cr + 0.008, ch), SIMD2(0, ch)], segments: 40, center: cc)
        // Hand-wrapped cover: shallow vertical pleats.
        for i in can.vertices.indices {
            let p = can.vertices[i].position - cc
            let a = atan2(p.z, p.x)
            let r = simd_length(SIMD2(p.x, p.z))
            if r > 0.05 && p.y > 0.015 && p.y < ch - 0.015 {
                let pleat = 0.0025 * sin(a * 11 + 0.8) + 0.0015 * sin(a * 23 + p.y * 30)
                can.vertices[i].position += SIMD3(cos(a), 0, sin(a)) * pleat
            }
        }
        IG.recomputeNormals(&can)
        b.add(IG.scaleUV(can, 2.2), m.kapton)
        // Reflective cap plate and the levelling fittings on it.
        let capY = cc.y + ch
        b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.12, 0), SIMD2(0.125, 0.006), SIMD2(0, 0.008)], segments: 32, center: SIMD3(cc.x, capY, cc.z)), m.brightMetal)
        // BB level: a small domed glass cup.
        let bb = SIMD3(cc.x - 0.05, capY + 0.008, cc.z + 0.04)
        b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.022, 0), SIMD2(0.022, 0.008), SIMD2(0.016, 0.014), SIMD2(0, 0.016)], segments: 20, center: bb), m.lens)
        b.add(Shapes.lathe([SIMD2(0.021, 0), SIMD2(0.025, 0), SIMD2(0.025, 0.009), SIMD2(0.021, 0.009)], segments: 20, center: bb), m.aluminium)
        // The three-pronged "cricket wicket" gnomon: three stakes and a bail, shadow marks on a dial.
        let gn = SIMD3(cc.x + 0.04, capY + 0.008, cc.z - 0.03)
        b.add(Shapes.cylinder(from: gn, to: gn + SIMD3(0, 0.003, 0), radius: 0.04, segments: 28), m.paint)
        for k in -1...1 {
            let p = gn + SIMD3(0, 0, Float(k) * 0.012)
            b.add(Shapes.cylinder(from: p, to: p + SIMD3(0, 0.055, 0), radius: 0.0018, segments: 6), m.aluminium)
        }
        b.add(Shapes.cylinder(from: gn + SIMD3(0, 0.055, -0.014), to: gn + SIMD3(0, 0.055, 0.014), radius: 0.0016, segments: 6), m.aluminium)
        // Dial ticks (45° mark, at which Aldrin set the shadow).
        for k in 0..<8 {
            let a = Float(k) * .pi / 4
            let d = SIMD3<Float>(cos(a), 0, sin(a))
            b.add(Shapes.cylinder(from: gn + d * 0.028 + SIMD3(0, 0.003, 0), to: gn + d * 0.038 + SIMD3(0, 0.003, 0), radius: 0.0012, segments: 4), m.black)
        }

        // Isotope heaters: two 3-in finned capsules on the south side of the deck.
        for dz: Float in [-0.12, 0.12] {
            let p = SIMD3<Float>(-0.21, top + 0.008, dz)
            b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.038, 0), SIMD2(0.038, 0.06), SIMD2(0.03, 0.07), SIMD2(0, 0.07)], segments: 20, center: p), m.paint)
            for f in 0..<6 {
                let a = Float(f) * .pi / 3
                b.add(Shapes.box(SIMD3(-0.0015, 0.008, 0.036), SIMD3(0.0015, 0.058, 0.05))
                      .transformed(by: IG.translation(p) * IG.rotation(a, SIMD3(0, 1, 0))), m.aluminium)
            }
        }

        // Antenna mast at the east side of the canister: a square post, the pivot head, the
        // dust detector, and the helical antenna aimed at the Earth (west, 59° up).
        let mastBase = SIMD3<Float>(0.06, top + 0.008, 0.17)
        let mastTop = mastBase + SIMD3(0, 0.27, 0)
        b.add(Shapes.chamferedBox(size: SIMD3(0.04, 0.27, 0.04), chamfer: 0.004, center: (mastBase + mastTop) / 2), m.aluminium)
        b.add(Shapes.chamferedBox(size: SIMD3(0.07, 0.05, 0.06), chamfer: 0.006, center: mastTop + SIMD3(0, 0.02, 0)), m.paint)
        b.add(Shapes.box(mastTop + SIMD3(-0.024, 0.045, -0.022), mastTop + SIMD3(0.02, 0.113, 0.022)), m.paint)      // dust detector
        b.add(Shapes.box(mastTop + SIMD3(-0.02, 0.113, -0.018), mastTop + SIMD3(0.016, 0.116, 0.018)), m.solarCell)  // its three cells
        let pivot = mastTop + SIMD3(0, 0.03, -0.045)
        b.add(Shapes.cylinder(from: pivot + SIMD3(-0.03, 0, 0), to: pivot + SIMD3(0.03, 0, 0), radius: 0.012, segments: 12), m.aluminium)
        // Earth direction in the local frame (local X north, Z east): world (x, y, z) → local (−z, y, x).
        let e = Site.sky(azimuth: ItemLayout.earthAzimuth, elevation: ItemLayout.earthElevation)
        let dir = simd_normalize(SIMD3(-e.z, e.y, e.x))
        let a0 = pivot + dir * 0.03, a1 = a0 + dir * 0.584
        b.add(Shapes.cylinder(from: pivot, to: a0, radius: 0.01, segments: 10), m.aluminium)
        b.add(Shapes.cylinder(from: a0, to: a1, radius: 0.019, segments: 18), m.paint)   // fibreglass former, painted white
        // The helical ribbon round it.
        var helix: [SIMD3<Float>] = []
        let (hu, hv) = Shapes.basis(dir)
        let turns: Float = 9
        for k in 0...180 {
            let t = Float(k) / 180
            let a = t * turns * 2 * .pi
            helix.append(a0 + dir * (0.02 + t * 0.55) + (hu * cos(a) + hv * sin(a)) * 0.0205)
        }
        b.add(Soft.tube(helix, radius: 0.0018, sides: 5), m.brightMetal)
        b.add(Shapes.cylinder(from: a1, to: a1 + dir * 0.012, radius: 0.021, segments: 18), m.aluminium)

        // Carry handle: a U of tube over the west half of the deck.
        b.add(Soft.tube([SIMD3(-0.18, top, -0.25), SIMD3(-0.18, top + 0.15, -0.25), SIMD3(0.18, top + 0.15, -0.25), SIMD3(0.18, top, -0.25)],
                        radius: 0.007, bend: 0.04, sides: 8), m.aluminium)

        // Solar panels: east and west, long side north–south, cells facing outward and up.
        for side: Float in [-1, 1] { b.add(solarWing(side: side, m)) }
        // Wire harness from each wing into the box.
        for side: Float in [-1, 1] {
            b.add(Soft.tube([SIMD3(0.25, 0.2, side * 0.3), SIMD3(0.25, 0.14, side * 0.5), SIMD3(0.2, 0.2, side * 0.74)], radius: 0.004, bend: 0.05, sides: 5), m.black)
        }
        _ = white
        return b
    }

    /// One wing: three 23.75 × 13 in segments of cells in an aluminium frame, 0.5 in thick,
    /// tilted 30° from vertical with the cells outwards, hinge arms back to the pallet.
    static func solarWing(side: Float, _ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        let tilt = IG.deg(ItemLayout.psepPanelTilt)
        let w = ItemLayout.psepPanelWidth, len = ItemLayout.psepPanelLength, th: Float = 0.013
        let clear: Float = 0.064
        // Panel frame: u along the panel (local X, north), v up the panel (towards the pallet),
        // n out of the cells.
        let topZ = side * ItemLayout.psepPanelTopSeparation / 2
        let bottomZ = topZ + side * w * sin(tilt)
        let bottomY = clear, topY = clear + w * cos(tilt)
        let bottomEdge = SIMD3<Float>(0, bottomY, bottomZ), topEdge = SIMD3<Float>(0, topY, topZ)
        let v = simd_normalize(topEdge - bottomEdge)
        let u = SIMD3<Float>(1, 0, 0)
        var n = simd_cross(u, v)
        if simd_dot(n, SIMD3(0, 0, side)) < 0 { n = -n }
        let centre = (bottomEdge + topEdge) / 2
        // Panel slab: back face and sides as a thin box in panel space.
        let toWorld = simd_float4x4(columns: (SIMD4(u, 0), SIMD4(v, 0), SIMD4(n, 0), SIMD4(centre - n * th / 2, 1)))
        let back = MeshBuilder.box(size: SIMD3(len, w, th)).transformed(by: toWorld)
        b.add(back, m.panelBack)
        // The back of the panel: channel rails along both long edges, a rib at each segment
        // joint and two between, riveted; the white honeycomb skin shows between them.
        for sv: Float in [-1, 1] {
            b.add(Shapes.chamferedBox(size: SIMD3(len - 0.01, 0.016, 0.011), chamfer: 0.0015, center: SIMD3(0, sv * (w / 2 - 0.009), -th / 2 - 0.0055))
                  .transformed(by: toWorld), m.aluminium)
        }
        for k in 1..<6 {
            let cu = -len / 2 + Float(k) * len / 6
            b.add(Shapes.chamferedBox(size: SIMD3(k % 2 == 0 ? 0.014 : 0.01, w - 0.03, k % 2 == 0 ? 0.009 : 0.006), chamfer: 0.0012,
                                      center: SIMD3(cu, 0, -th / 2 - 0.004)).transformed(by: toWorld), m.aluminium)
        }
        for k in 0..<24 {
            let cu = -len / 2 + 0.03 + Float(k) * (len - 0.06) / 23
            for sv: Float in [-1, 1] {
                b.add(Shapes.cylinder(from: SIMD3(cu, sv * (w / 2 - 0.009), -th / 2 - 0.011), to: SIMD3(cu, sv * (w / 2 - 0.009), -th / 2 - 0.0125),
                                      radius: 0.0022, segments: 5).transformed(by: toWorld), m.brightMetal)
            }
        }
        // Cells on the front, one quad per segment, uvs in cell-texture units; frames between.
        let seg = len / 3
        for k in 0..<3 {
            let c0 = -len / 2 + Float(k) * seg
            let a = c0 + 0.012, bb = c0 + seg - 0.012
            let cv0: Float = -w / 2 + 0.014, cv1: Float = w / 2 - 0.014
            var q = MeshGeometry()
            let corners: [(Float, Float)] = [(a, cv0), (bb, cv0), (bb, cv1), (a, cv1)]
            for (cu, cv) in corners {
                let p = centre + u * cu + v * cv + n * 0.0006
                q.vertices.append(Vertex(position: p, normal: n, tangent: SIMD4(u, 1),
                                         uv0: SIMD2((cu - a) / ItemTextures.cellRepeat.x, (cv - cv0) / ItemTextures.cellRepeat.y)))
            }
            q.indices = simd_dot(simd_cross(u, v), n) > 0 ? [0, 1, 2, 0, 2, 3] : [0, 2, 1, 0, 3, 2]
            if simd_dot(simd_cross(u, v), n) < 0 { for i in q.vertices.indices { q.vertices[i].tangent.w = -1 } }
            b.add(q, m.solarCell)
            // Frame bars between segments and round the edge (slightly proud of the cells).
            let bar = MeshBuilder.box(size: SIMD3(0.022, w, 0.004)).transformed(by: toWorld * IG.translation(SIMD3(c0 - (k == 0 ? -0.011 : 0), 0, th / 2 + 0.001)))
            b.add(bar, m.aluminium)
        }
        b.add(MeshBuilder.box(size: SIMD3(0.022, w, 0.004)).transformed(by: toWorld * IG.translation(SIMD3(len / 2 - 0.011, 0, th / 2 + 0.001))), m.aluminium)
        for sv: Float in [-1, 1] {
            b.add(MeshBuilder.box(size: SIMD3(len, 0.02, 0.004)).transformed(by: toWorld * IG.translation(SIMD3(0, sv * (w / 2 - 0.01), th / 2 + 0.001))), m.aluminium)
        }
        // Hinge arms: from the pallet's side to the back of the panel, at two stations.
        for x: Float in [-0.25, 0.25] {
            let onPanel = centre + u * x * 1.6 - n * th + v * 0.04
            let onPallet = SIMD3<Float>(x, 0.19, side * 0.335)
            b.add(Shapes.cylinder(from: onPallet, to: onPanel, radius: 0.0065, segments: 8), m.aluminium)
            b.add(Shapes.cylinder(from: SIMD3(x, 0.06, side * 0.335), to: onPanel - v * 0.1, radius: 0.005, segments: 8), m.aluminium)
        }
        // Panel feet resting near the soil at the outer corners.
        for x: Float in [-len / 2 + 0.03, len / 2 - 0.03] {
            let p = bottomEdge + u * x
            b.add(Shapes.cylinder(from: p - n * th, to: SIMD3(p.x, 0, p.z) - n * th, radius: 0.006, segments: 8), m.aluminium)
        }
        return b
    }

    /// Release pins, a lanyard ring and a small bracket discarded 1–2 m from the PSEP.
    static func pins(_ m: ItemMaterials, rng: inout ContentRNG) -> MeshBatch {
        var b = MeshBatch()
        for k in 0..<3 {
            let p = SIMD3<Float>(rng.range(-0.1, 0.1), 0.004, rng.range(-0.1, 0.1))
            let a = rng.range(0, 2 * .pi)
            let d = SIMD3<Float>(cos(a), 0, sin(a))
            b.add(Shapes.cylinder(from: p, to: p + d * 0.075, radius: 0.003, segments: 6), m.brightMetal)
            // Pull ring lying flat at the end.
            var ring: [SIMD3<Float>] = []
            for i in 0..<12 { let t = Float(i) / 12 * 2 * .pi; ring.append(p - d * 0.013 + SIMD3(cos(t), 0, sin(t)) * 0.012) }
            b.add(Soft.loop(ring, radius: 0.0022, bend: 0.004, sides: 5), m.aluminium)
            _ = k
        }
        b.add(Shapes.chamferedBox(size: SIMD3(0.06, 0.012, 0.03), chamfer: 0.002, center: SIMD3(0.12, 0.006, -0.05)), m.aluminium)
        return b
    }

    // MARK: Laser Ranging Retro-Reflector

    static func lrrr(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        let white = M.dustyWhite
        // Pallet: ~0.68 m square bearing area; a low white-painted base with ribs and feet.
        let h: Float = 0.33
        b.add(IG.tint(Shapes.chamferedBox(size: SIMD3(2 * h, 0.03, 2 * h), chamfer: 0.006, center: SIMD3(0, 0.035, 0)), white), m.paint)
        for sx: Float in [-1, 1] { for sz: Float in [-1, 1] {
            b.add(Shapes.chamferedBox(size: SIMD3(0.06, 0.02, 0.06), chamfer: 0.004, center: SIMD3(sx * (h - 0.04), 0.01, sz * (h - 0.04))), m.aluminium)
        } }
        for k in -1...1 {
            b.add(IG.tint(Shapes.box(SIMD3(-h + 0.02, 0.05, Float(k) * 0.2 - 0.008), SIMD3(h - 0.02, 0.07, Float(k) * 0.2 + 0.008)), white), m.paint)
        }
        // Central support block and the aim-angle bracket.
        b.add(IG.tint(Shapes.chamferedBox(size: SIMD3(0.3, 0.045, 0.25), chamfer: 0.008, center: SIMD3(0, 0.072, 0.06)), white), m.paint)

        // The array: 0.46 m square, its face towards the west, tilted 23.5° (east edge high),
        // hinged along its west edge.
        let tilt = IG.deg(ItemLayout.lrrrTilt)
        let side: Float = 0.46, thick: Float = 0.06
        let hinge = SIMD3<Float>(0, 0.15, -side / 2 + 0.02)   // west edge (−Z local is west)
        // Array frame: local a (along N–S = X), c (up the slope towards the east), f (face normal).
        let c = SIMD3<Float>(0, sin(tilt), cos(tilt))
        let f = SIMD3<Float>(0, cos(tilt), -sin(tilt))
        let ax = SIMD3<Float>(1, 0, 0)
        let mid = hinge + c * (side / 2)
        let toArray = simd_float4x4(columns: (SIMD4(ax, 0), SIMD4(f, 0), SIMD4(c, 0), SIMD4(mid, 1)))
        // Body under the face (the cube housings): bare aluminium.
        b.add(Shapes.chamferedBox(size: SIMD3(side, thick, side), chamfer: 0.006, center: SIMD3(0, -thick / 2 - 0.002, 0)).transformed(by: toArray), m.aluminium)
        // Face plate with 100 recessed sockets and corner cubes.
        let (plate, cubes, walls) = cubeArray(size: side - 0.02, n: ItemLayout.lrrrCubeGrid)
        b.add(plate.transformed(by: toArray), m.lrrrFace)
        b.add(walls.transformed(by: toArray), m.brightMetal)
        b.add(cubes.transformed(by: toArray), m.cornerCube)
        // Raised rim round the face.
        for (cx, cz, sx, sz) in [(Float(0), side / 2 - 0.006, side, Float(0.012)), (0, -side / 2 + 0.006, side, 0.012),
                                 (side / 2 - 0.006, 0, 0.012, side), (-side / 2 + 0.006, 0, 0.012, side)] {
            b.add(Shapes.box(SIMD3(cx - sx / 2, -0.002, cz - sz / 2), SIMD3(cx + sx / 2, 0.006, cz + sz / 2)).transformed(by: toArray), m.aluminium)
        }
        // Side frames (N and S) between the base and the tilted array: an open truss of square
        // aluminium tube, a bottom rail on the base, a post under the high edge, a diagonal.
        let under = hinge - f * thick, highUnder = hinge + c * side - f * thick
        let tubeProfile = Shapes.rectProfile(width: 0.014, height: 0.014, chamfer: 0.0015)
        for sx: Float in [-1, 1] {
            let x = sx * (side / 2 + 0.006)
            let foot0 = SIMD3<Float>(x, 0.057, hinge.z), foot1 = SIMD3<Float>(x, 0.057, highUnder.z)
            let top0 = SIMD3<Float>(x, under.y, under.z), top1 = SIMD3<Float>(x, highUnder.y, highUnder.z)
            for (a, e) in [(foot0, foot1), (foot1, top1), (foot0 + SIMD3(0, 0, 0.01), top1 - SIMD3(0, 0.02, 0.01)), (top0, top1)] {
                b.add(Shapes.extrude(profile: tubeProfile, from: a, to: e), m.aluminium)
            }
            // Gusset plates at the joints, bolted.
            for p in [foot1, top1] {
                b.add(Shapes.chamferedBox(size: SIMD3(0.004, 0.04, 0.04), chamfer: 0.001, center: p + SIMD3(sx * 0.009, 0, 0)), m.aluminium)
                b.add(Shapes.cylinder(from: p + SIMD3(sx * 0.011, 0.008, 0.008), to: p + SIMD3(sx * 0.015, 0.008, 0.008), radius: 0.004, segments: 6), m.brightMetal)
                b.add(Shapes.cylinder(from: p + SIMD3(sx * 0.011, -0.008, -0.008), to: p + SIMD3(sx * 0.015, -0.008, -0.008), radius: 0.004, segments: 6), m.brightMetal)
            }
        }
        // Bolt heads round the face rim.
        for k in 0..<8 {
            let t = -side / 2 + 0.03 + Float(k) * (side - 0.06) / 7
            for (cx, cz) in [(t, side / 2 - 0.006), (t, -side / 2 + 0.006), (side / 2 - 0.006, t), (-side / 2 + 0.006, t)] {
                b.add(Shapes.cylinder(from: SIMD3(cx, 0.006, cz), to: SIMD3(cx, 0.009, cz), radius: 0.0035, segments: 6).transformed(by: toArray), m.brightMetal)
            }
        }
        // Bolts round the base plate and its placard (black anodised, bright lettering lines).
        for k in 0..<7 {
            let t = -h + 0.03 + Float(k) * (2 * h - 0.06) / 6
            for (cx, cz) in [(t, h - 0.012), (t, -h + 0.012), (h - 0.012, t), (-h + 0.012, t)] {
                b.add(Shapes.cylinder(from: SIMD3(cx, 0.05, cz), to: SIMD3(cx, 0.054, cz), radius: 0.0045, segments: 6), m.brightMetal)
            }
        }
        let plc = SIMD3<Float>(0.288, 0.051, -0.1)
        b.add(Shapes.chamferedBox(size: SIMD3(0.045, 0.002, 0.08), chamfer: 0.0006, center: plc), m.black)
        for (k, lw) in [Float(0.06), 0.044, 0.05].enumerated() {
            let x = plc.x + 0.012 - Float(k) * 0.012
            b.add(Shapes.box(SIMD3(x - 0.0014, plc.y + 0.0008, plc.z - 0.03), SIMD3(x + 0.0014, plc.y + 0.0016, plc.z - 0.03 + lw)), m.brightMetal)
        }

        // The aim bracket strut under the high edge.
        let high = hinge + c * (side - 0.03) - f * thick
        b.add(Shapes.cylinder(from: SIMD3(0.1, 0.13, 0.12), to: high + SIMD3(0.1, 0, 0), radius: 0.008, segments: 8), m.aluminium)
        b.add(Shapes.cylinder(from: SIMD3(-0.1, 0.13, 0.12), to: high + SIMD3(-0.1, 0, 0), radius: 0.008, segments: 8), m.aluminium)
        // Alignment handle: a tall U of tube rising from the east side (AS11-40-5952).
        let hb = SIMD3<Float>(0, 0.05, h - 0.05)
        b.add(Soft.tube([hb + SIMD3(-0.17, 0, 0), hb + SIMD3(-0.17, 0.42, 0), hb + SIMD3(0.17, 0.42, 0), hb + SIMD3(0.17, 0, 0)],
                        radius: 0.011, bend: 0.05, sides: 10), m.aluminium)
        // Bubble level and sun-compass on the south-west corner of the base.
        let lv = SIMD3<Float>(-0.25, 0.05, -0.25)
        b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.025, 0), SIMD2(0.025, 0.012), SIMD2(0, 0.014)], segments: 20, center: lv), m.aluminium)
        b.add(Shapes.lathe([SIMD2(0, 0.012), SIMD2(0.019, 0.012), SIMD2(0.012, 0.02), SIMD2(0, 0.022)], segments: 16, center: lv), m.lens)
        b.add(Shapes.cylinder(from: lv + SIMD3(0.05, 0, 0), to: lv + SIMD3(0.05, 0.06, 0), radius: 0.002, segments: 6), m.black)
        return b
    }

    /// The retro-reflector face: a plate (y = 0 is the face, +Y out) with an n × n grid of
    /// round sockets, each holding a corner cube (three mutually perpendicular mirror faces
    /// whose apex points into the plate). Returns (plate, cube faces, socket walls).
    static func cubeArray(size: Float, n: Int) -> (MeshGeometry, MeshGeometry, MeshGeometry) {
        var plate = MeshGeometry(), cubes = MeshGeometry(), walls = MeshGeometry()
        let pitch = size / Float(n)
        let R: Float = 0.019      // 3.8 cm cubes
        let apexDepth: Float = 0.034
        let segs = 24
        // Cube axes a_i: unit vectors with a_i · up = 1/√3, azimuths 90°, 210°, 330°.
        let s = sqrt(Float(2) / 3), c = 1 / sqrt(Float(3))
        let axes: [SIMD3<Float>] = (0..<3).map { k in
            let az = IG.deg(90 + Float(k) * 120)
            return SIMD3(s * cos(az), c, s * sin(az))
        }
        // Height of the trihedral above its apex at radius r and azimuth φ.
        func rise(_ phi: Float) -> Float {
            var mx: Float = -1
            for k in 0..<3 {
                let az = IG.deg(90 + Float(k) * 120)
                mx = max(mx, -cos(phi - az))
            }
            return sqrt(2) * mx
        }
        func face(_ phi: Float) -> Int {
            var best = 0, mx: Float = -2
            for k in 0..<3 {
                let v = -cos(phi - IG.deg(90 + Float(k) * 120))
                if v > mx { mx = v; best = k }
            }
            return best
        }
        let up = SIMD3<Float>(0, 1, 0)
        for j in 0..<n {
            for i in 0..<n {
                let ctr = SIMD3<Float>((Float(i) + 0.5) * pitch - size / 2, 0, (Float(j) + 0.5) * pitch - size / 2)
                let apex = ctr - up * apexDepth
                // Rim points of the trihedral and of the bore.
                var rimCube: [SIMD3<Float>] = [], rimTop: [SIMD3<Float>] = [], square: [SIMD3<Float>] = []
                for k in 0...segs {
                    let phi = Float(k) / Float(segs) * 2 * .pi
                    let d = SIMD3<Float>(cos(phi), 0, sin(phi))
                    rimCube.append(apex + d * R + up * (R * rise(phi)))
                    rimTop.append(ctr + d * R)
                    // Point on the cell square along the same direction.
                    let m = max(abs(d.x), abs(d.z))
                    square.append(ctr + d * (pitch / 2 / m))
                }
                for k in 0..<segs {
                    // Corner-cube faces: flat, one normal per face.
                    let phiMid = (Float(k) + 0.5) / Float(segs) * 2 * .pi
                    let nrm = axes[face(phiMid)]
                    let base = UInt32(cubes.vertices.count)
                    for p in [apex, rimCube[k + 1], rimCube[k]] {
                        cubes.vertices.append(Vertex(position: p, normal: nrm, uv0: SIMD2(p.x, p.z)))
                    }
                    // Wound so the face points along +normal (towards the opening).
                    let e = simd_cross(rimCube[k + 1] - apex, rimCube[k] - apex)
                    cubes.indices += simd_dot(e, nrm) >= 0 ? [base, base + 1, base + 2] : [base, base + 2, base + 1]

                    // Bore wall from the face down to the trihedral rim, facing inwards.
                    let wb = UInt32(walls.vertices.count)
                    let n0 = -SIMD3(cos(Float(k) / Float(segs) * 2 * .pi), 0, sin(Float(k) / Float(segs) * 2 * .pi))
                    let n1 = -SIMD3(cos(Float(k + 1) / Float(segs) * 2 * .pi), 0, sin(Float(k + 1) / Float(segs) * 2 * .pi))
                    walls.vertices += [Vertex(position: rimTop[k], normal: n0, uv0: SIMD2(Float(k) * 0.005, 0)),
                                       Vertex(position: rimTop[k + 1], normal: n1, uv0: SIMD2(Float(k + 1) * 0.005, 0)),
                                       Vertex(position: rimCube[k + 1], normal: n1, uv0: SIMD2(Float(k + 1) * 0.005, 0.02)),
                                       Vertex(position: rimCube[k], normal: n0, uv0: SIMD2(Float(k) * 0.005, 0.02))]
                    let we = simd_cross(rimTop[k + 1] - rimTop[k], rimCube[k] - rimTop[k])
                    walls.indices += simd_dot(we, n0 + n1) >= 0 ? [wb, wb + 1, wb + 2, wb, wb + 2, wb + 3] : [wb, wb + 2, wb + 1, wb, wb + 3, wb + 2]

                    // Plate: the ring between the hole and the cell square, facing up.
                    let pb = UInt32(plate.vertices.count)
                    for p in [rimTop[k], rimTop[k + 1], square[k + 1], square[k]] {
                        plate.vertices.append(Vertex(position: p, normal: up, tangent: SIMD4(1, 0, 0, 1), uv0: SIMD2(p.x, -p.z)))
                    }
                    let pe = simd_cross(rimTop[k + 1] - rimTop[k], square[k] - rimTop[k])
                    plate.indices += pe.y >= 0 ? [pb, pb + 1, pb + 2, pb, pb + 2, pb + 3] : [pb, pb + 2, pb + 1, pb, pb + 3, pb + 2]
                }
            }
        }
        return (plate, cubes, walls)
    }

    /// The array's dust cover, discarded flat on the ground east of the LRRR: a shallow
    /// white-painted tray 0.5 m square lying lip-down, its aluminised inside hidden. It landed
    /// on loose soil and bedded in: its rim sits a few millimetres into the ground with the soil
    /// it pushed aside banked against its sides, so it meets the ground all round (set on its
    /// lowest point as a rigid plate it stood clear of the dips and read as a panel floating
    /// over the soil). The paint is evenly dulled by a film of fine dust (as the other white
    /// things are, but no drifts: drawn as soil, those blotched the plain square like a cow's hide).
    static func lrrrCover(_ m: ItemMaterials, terrain: LunarTerrain) -> MeshBatch {
        var b = MeshBatch()
        let h: Float = 0.25, sink: Float = 0.005
        let centre = ItemLayout.lrrrCover
        let frame = IG.translation(SIMD3(centre.x, 0, centre.y)) * IG.basis(heading: lrrrCoverHeading)
        // A thin tray flexes: it rests on the ground smoothed over ~12 cm (it bridges prints and
        // clods but follows the swell of the soil).
        func rest(_ x: Float, _ z: Float) -> Float { terrain.height(x: x, z: z, footprint: 0.12) }
        func place(_ g: MeshGeometry) -> MeshGeometry {
            var out = g.transformed(by: frame)
            for i in out.vertices.indices {
                let p = out.vertices[i].position
                out.vertices[i].position.y = rest(p.x, p.z) + p.y - sink
            }
            IG.recomputeNormals(&out)
            return out
        }
        var top = Soft.box(SIMD3(-h, 0, -h), SIMD3(h, 0.02, h), radius: 0.006, arc: 2, middle: 6)
        // A slight dish where it was flexed off.
        for i in top.vertices.indices {
            let p = top.vertices[i].position
            top.vertices[i].position.y += 0.004 * (1 - (p.x * p.x + p.z * p.z) / (2 * h * h)) * (p.y > 0.01 ? 1 : 0.3)
        }
        var tray = place(top)
        let seed = UInt32(truncatingIfNeeded: 0x1A2C0)
        for i in tray.vertices.indices {
            let p = tray.vertices[i].position
            let mottle = Noise.perlin(p.x * 9, p.z * 9, seed: seed)
            tray.vertices[i].color = ColorMath.packRGBA8(SIMD4(lrrrCoverTone * (1 + 0.05 * mottle), 1))
        }
        b.add(tray, m.paint)
        // Two latch tabs on opposite edges.
        for sx: Float in [-1, 1] {
            b.add(IG.tint(place(Shapes.box(SIMD3(sx * h - 0.012, 0.004, -0.03), SIMD3(sx * h + 0.012, 0.014, 0.03))),
                          SIMD3(repeating: 0.8)), m.aluminium)
        }
        // The soil banked against its sides: from 6–9 mm up the rim out to the undisturbed ground
        // 3–7 cm away, irregular round the edge.
        let nu = 160, nv = 6
        func perimeter(_ t: Float) -> (p: SIMD2<Float>, n: SIMD2<Float>) {
            // A rounded square (superellipse), its outward normal from the gradient.
            let a = t * 2 * .pi
            let c = cos(a), s = sin(a), e: Float = 2.0 / 10
            let q = SIMD2(copysign(pow(abs(c), e), c), copysign(pow(abs(s), e), s)) * (h + 0.001)
            let gx = copysign(pow(abs(q.x / h), 9), q.x), gz = copysign(pow(abs(q.y / h), 9), q.y)
            return (q, simd_normalize(SIMD2(gx, gz) + SIMD2(c, s) * 1e-3))
        }
        let skirt = IG.gridSurface(nu: nu, nv: nv, uvScale: SIMD2(2, 0.05), outward: { _ in SIMD3(0, 1, 0) }) { u, v in
            let (q, n) = perimeter(u)
            let wide = 0.05 + 0.02 * Noise.perlin(u * 23, 0.5, seed: seed &+ 1)
            let local = q + n * (wide * v)
            let w = frame * SIMD4(local.x, 0, local.y, 1)
            let rim = rest(w.x, w.z) - sink + 0.0075 + 0.0015 * Noise.perlin(u * 41, 1.5, seed: seed &+ 2)
            let ground = terrain.height(x: w.x, z: w.z)
            // Concave fall from the rim to the ground, tucked 1.5 mm under it at the outer edge.
            let fall = (1 - v) * (1 - v)
            let y = max(ground, rim * fall + ground * (1 - fall)) - 0.0015 * v * v
            return SIMD3(w.x, y, w.z)
        }
        b.add(IG.tint(skirt, SIMD3(repeating: ItemWeather.depositShade)), m.dust)
        return b
    }

    /// The cover's heading and the tone of its dust-filmed paint (vertex colour over `paint`,
    /// before `ItemWeather`'s clean multiplier).
    static let lrrrCoverHeading: Float = 17
    static let lrrrCoverTone = SIMD3<Float>(0.47, 0.45, 0.415)

    /// The "hockey stick": the LRRR's carrying fitting, a bent square tube about 0.5 m long,
    /// lying where it was dropped beside the array. It lies across the morning sun (NNW–SSE),
    /// a third of its depth pressed into the loose soil, so it casts its own shadow on the
    /// west side: lying along the light, as it did, it hid its shadow under itself and seemed
    /// to float.
    static let hockeyStickBearing: Float = 160

    static func hockeyStick(_ m: ItemMaterials, terrain: LunarTerrain) -> MeshBatch {
        var b = MeshBatch()
        let p = ItemLayout.lrrrFittingCentre
        let heading = hockeyStickBearing
        let dir = ItemLayout.bearingVector(heading)
        let a = p - dir * 0.17, e = p + dir * 0.15
        let (a3, e3) = IG.restRod(a, e, radius: 0.011, sink: 0.008, terrain)
        let axis = simd_normalize(e3 - a3)
        b.add(Shapes.extrude(profile: Shapes.rectProfile(width: 0.022, height: 0.022, chamfer: 0.003), from: a3, to: e3), m.aluminium)
        // The blade: bent 120° at the end, lying on the soil.
        let bladeDir2 = ItemLayout.bearingVector(heading + 60)
        let bEnd2 = SIMD2(e3.x, e3.z) + bladeDir2 * 0.1
        let bEnd = SIMD3(bEnd2.x, terrain.height(x: bEnd2.x, z: bEnd2.y) + 0.003, bEnd2.y)
        b.add(Shapes.extrude(profile: Shapes.rectProfile(width: 0.04, height: 0.012, chamfer: 0.002), from: e3 - axis * 0.01, to: bEnd), m.aluminium)
        // The soil it was dropped into: pushed up a few millimetres along both sides of the tube and
        // filling under it wherever the ground dips (it rests on the high points), so it meets the
        // soil along its length. The disturbed patch is wider on the west, where the tube's shadow falls:
        // the terrain's own shadow lookup is too coarse for a shadow a few centimetres long, but this
        // thin skin of soil a few millimetres up does receive it.
        var side = SIMD3(-axis.z, 0, axis.x) / max(1e-6, simd_length(SIMD2(axis.x, axis.z)))
        if side.x > 0 { side = -side }   // towards the west
        let half: Float = 0.011, east: Float = 0.035, west: Float = 0.09
        let berm = IG.gridSurface(nu: 48, nv: 18, uvScale: SIMD2(1, 0.2), outward: { _ in SIMD3(0, 1, 0) }) { u, v in
            let c = a3 + (e3 - a3) * (u * 1.08 - 0.04)
            let o = -east + (east + west) * v
            let p = c + side * o
            let ground = terrain.height(x: p.x, z: p.z)
            let reach = o < 0 ? east : west
            let r = abs(o)
            // A rim 4 mm above the tube's underside at its sides, a skin 3 mm over the soil beyond,
            // tucked down into the soil at the patch's edges.
            let rim = c.y - half + 0.004 + 0.0015 * Noise.perlin(p.x * 60, p.z * 60, seed: 517)
            let f = 1 - ItemTextures.smooth01((r - half * 0.6) / 0.02)
            let skin = 0.003 * (1 - ItemTextures.smooth01((r - reach * 0.7) / (reach * 0.3)))
            let endFade = ItemTextures.smooth01(min(u, 1 - u) / 0.05)
            let lift = max(skin, max(0, rim - ground) * f * f)
            return SIMD3(p.x, ground + (lift + 0.0012) * endFade - 0.0012, p.z)
        }
        b.add(berm, m.dust)
        // The socket end: a clamp block, bedded like the tube.
        b.add(Shapes.chamferedBox(size: SIMD3(0.04, 0.03, 0.04), chamfer: 0.005, center: .zero)
              .transformed(by: IG.translation(a3 + SIMD3(0, 0.001, 0)) * IG.basis(heading: heading)), m.aluminium)
        return b
    }
}
