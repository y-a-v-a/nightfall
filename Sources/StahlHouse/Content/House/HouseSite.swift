import DemoKit
import Foundation
import Nightfall
import simd

/// The concrete pad: interior floors, terraces flush with them, the pool basin,
/// the inlet footbridges, the pad edge at the drop, and the cantilevered living
/// room on its concrete beams (reference 2.2, 2.6).
///
/// Built from a grid of cells cut at every rectangle edge. Each cell gets a class
/// (terrace, interior, water, lip, bridge, planter, outside); top faces, the pool
/// floor and every vertical face (lip edges, pool walls, pad edges) follow from
/// the classes of neighbouring cells, so the pieces always meet.
enum HouseSite {
    typealias L = HouseLayout
    typealias Rect = HouseLayout.Rect

    enum Cell: Equatable {
        case outside, terrace, interior, water, lip, bridge, planter

        var hasTop: Bool { self == .terrace || self == .interior || self == .lip || self == .bridge }
        var inBasin: Bool { self == .water || self == .lip || self == .bridge }
        var isSolid: Bool { self == .terrace || self == .interior || self == .planter }
    }

    /// The cantilevered living-room slab beyond the pad edge.
    static let cantilever = Rect(-0.07, L.padMax.y, 6.16, 21.40)
    static let tileBand: Float = 0.30
    static let cantileverSlabBottom: Float = -0.25
    /// Soil level in the planting pockets, below the paving.
    static let planterSoil: Float = -0.06
    /// The low concrete curb along the drop (south and west edges); the east one is 0.6 as high.
    static let curbHeight: Float = 0.32
    static let curbWidth: Float = 0.2
    /// Diving board: centre line X, the pedestal's Z range and the board's top.
    static let divingBoardX: Float = -10.0
    static let divingPedestalZ: (z0: Float, z1: Float) = (17.35, 18.15)
    static let divingBoardTop: Float = 0.42
    /// X of the pool ladder's two rails (south side of the deep end) and their highest point.
    static let ladderX: [Float] = [-7.55, -7.0]
    static let ladderTop: Float = 0.80

    static var basinRects: [Rect] { L.waterRects.map { $0.expanded(L.lip) } }

    static func classify(_ p: SIMD2<Float>) -> Cell {
        let onPad = p.x > L.padMin.x && p.x < L.padMax.x && p.y > L.padMin.y && p.y < L.padMax.y
        let onCantilever = cantilever.contains(p)
        guard onPad || onCantilever else { return .outside }
        if L.waterRects.contains(where: { $0.contains(p) }) {
            let isInlet = L.inlet1.contains(p) || L.inlet2.contains(p)
            return isInlet && p.y > L.bridgeZ0 && p.y < L.bridgeZ1 ? .bridge : .water
        }
        if basinRects.contains(where: { $0.contains(p) }) { return .lip }
        if L.planters.contains(where: { $0.contains(p) }) { return .planter }
        let interiorFloor = Rect(L.livingInterior.min.x - 0.03, L.livingInterior.min.y, L.livingInterior.max.x + 0.06, L.livingInterior.max.y + 0.06)
        if L.bedroomInterior.contains(p) || interiorFloor.contains(p) || onCantilever { return .interior }
        return .terrace
    }

    static func build(_ b: inout MeshBatch, _ m: HouseMaterials) {
        // Breakpoints.
        var xs: [Float] = [L.padMin.x, L.padMax.x, cantilever.min.x, cantilever.max.x, L.livingInterior.min.x - 0.03, L.livingInterior.max.x + 0.06]
        var zs: [Float] = [L.padMin.y, L.padMax.y, cantilever.max.y, L.bridgeZ0, L.bridgeZ1, L.livingInterior.max.y + 0.06]
        for r in [L.bedroomInterior, L.livingInterior] + L.waterRects + basinRects + L.planters {
            xs += [r.min.x, r.max.x]; zs += [r.min.y, r.max.y]
        }
        // Extra cuts on the grid lines so paving cells stay reasonably small (tangents, vertex variation).
        for x in stride(from: Float(-18.288), through: 6.096, by: 3.048) { xs.append(x) }
        for z in stride(from: Float(0), through: 18.288, by: 3.048) { zs.append(z) }
        xs = Array(Set(xs.map { ($0 * 1000).rounded() / 1000 })).sorted()
        zs = Array(Set(zs.map { ($0 * 1000).rounded() / 1000 })).sorted()

        let nx = xs.count - 1, nz = zs.count - 1
        var cells = [Cell](repeating: .outside, count: nx * nz)
        for j in 0..<nz {
            for i in 0..<nx {
                cells[j * nx + i] = classify(SIMD2((xs[i] + xs[i + 1]) * 0.5, (zs[j] + zs[j + 1]) * 0.5))
            }
        }
        func cell(_ i: Int, _ j: Int) -> Cell {
            guard i >= 0, j >= 0, i < nx, j < nz else { return .outside }
            return cells[j * nx + i]
        }

        let terraceUV: Float = 1 / L.bay
        for j in 0..<nz {
            for i in 0..<nx {
                let c = cell(i, j)
                let x0 = xs[i], x1 = xs[i + 1], z0 = zs[j], z1 = zs[j + 1]
                if c == .outside { continue }
                // Top faces.
                switch c {
                case .terrace, .lip, .bridge:
                    b.add(HG.flat(x0, z0, x1, z1, y: 0, uvScale: terraceUV), m.terrace)
                case .interior:
                    b.add(HG.flat(x0, z0, x1, z1, y: 0, uvScale: 1 / 3.0), m.floor)
                case .planter:
                    b.add(HG.flat(x0, z0, x1, z1, y: planterSoil, uvScale: 1), m.soil)
                default: break
                }
                // Undersides.
                if c == .lip { b.add(HG.flat(x0, z0, x1, z1, y: -L.lipThickness, up: false), m.poolPlaster) }
                if c == .bridge { b.add(HG.flat(x0, z0, x1, z1, y: -L.bridgeThickness, up: false), m.rough) }
                if c == .interior && z0 >= L.padMax.y - 0.001 {
                    b.add(HG.flat(x0, z0, x1, z1, y: cantileverSlabBottom, up: false, uvScale: 0.5), m.rough)
                }
                // Pool floor under every basin cell.
                if c.inBasin { poolFloor(&b, m, x0, z0, x1, z1) }

                // Vertical faces on the four edges.
                let neighbours: [(Cell, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
                    (cell(i - 1, j), SIMD3(-1, 0, 0), SIMD3(x0, 0, z0), SIMD3(x0, 0, z1)),
                    (cell(i + 1, j), SIMD3(1, 0, 0), SIMD3(x1, 0, z0), SIMD3(x1, 0, z1)),
                    (cell(i, j - 1), SIMD3(0, 0, -1), SIMD3(x0, 0, z0), SIMD3(x1, 0, z0)),
                    (cell(i, j + 1), SIMD3(0, 0, 1), SIMD3(x0, 0, z1), SIMD3(x1, 0, z1)),
                ]
                for (n, dir, a, e) in neighbours {
                    // Slab edge over open water: the lip's (or bridge's) front face, facing the water.
                    if (c == .lip || c == .bridge) && n == .water {
                        let t = c == .lip ? L.lipThickness : L.bridgeThickness
                        b.add(vface(a, e, 0, -t, dir), c == .lip ? m.terrace : m.rough)
                    }
                    // Pool wall: basin cell next to solid ground, from under the lip down to the floor.
                    if c.inBasin && (n.isSolid || n == .outside) {
                        poolWall(&b, m, a, e, inward: -dir)
                    }
                    // Planter rim: the paving's edge down to the soil, facing into the planter.
                    if c == .planter && (n.hasTop) { b.add(vface(a, e, 0, planterSoil, -dir), m.rough) }
                    // Pad edge.
                    if (c.hasTop || c == .planter) && n == .outside {
                        let onCantilever = (a.z + e.z) * 0.5 > L.padMax.y + 0.001
                        let bottom: Float
                        if onCantilever { bottom = cantileverSlabBottom }
                        else if dir.x < 0 || dir.z > 0 { bottom = L.retainingBottom }   // the drop: west and south
                        else { bottom = dir.z < 0 ? -0.45 : -0.9 }
                        b.add(vface(a, e, 0, bottom, dir, uvScale: 0.5), m.rough)
                    }
                }
            }
        }
        steps(&b, m)
        curbs(&b, m)
        cantileverBeams(&b, m)
        planting(&b, m)
        poolFittings(&b, m)
    }

    /// A vertical rectangle on the edge a→e (y = 0 there), from y0 down to y1, facing `normal`.
    static func vface(_ a: SIMD3<Float>, _ e: SIMD3<Float>, _ y0: Float, _ y1: Float, _ normal: SIMD3<Float>, uvScale: Float = 1) -> MeshGeometry {
        HG.quad([SIMD3(a.x, y0, a.z), SIMD3(e.x, y0, e.z), SIMD3(e.x, y1, e.z), SIMD3(a.x, y1, a.z)], normal: normal, uvScale: uvScale)
    }

    static func floorY(_ x: Float, _ z: Float) -> Float { L.waterLevel - L.poolDepth(SIMD2(x, z)) }

    /// The pool floor over one cell, subdivided to follow the depth profile.
    static func poolFloor(_ b: inout MeshBatch, _ m: HouseMaterials, _ x0: Float, _ z0: Float, _ x1: Float, _ z1: Float) {
        let step: Float = 0.3
        let nxs = max(1, Int(((x1 - x0) / step).rounded(.up))), nzs = max(1, Int(((z1 - z0) / step).rounded(.up)))
        var g = MeshGeometry()
        for j in 0...nzs {
            for i in 0...nxs {
                let x = x0 + (x1 - x0) * Float(i) / Float(nxs), z = z0 + (z1 - z0) * Float(j) / Float(nzs)
                let e: Float = 0.05
                let n = simd_normalize(SIMD3(floorY(x - e, z) - floorY(x + e, z), 2 * e, floorY(x, z - e) - floorY(x, z + e)))
                g.vertices.append(Vertex(position: SIMD3(x, floorY(x, z), z), normal: n, tangent: SIMD4(1, 0, 0, 1), uv0: SIMD2(x, z)))
            }
        }
        let row = UInt32(nxs + 1)
        for j in 0..<UInt32(nzs) {
            for i in 0..<UInt32(nxs) {
                let a = j * row + i, c = a + row
                g.indices += [a, c, c + 1, a, c + 1, a + 1]
            }
        }
        Shapes.fixWindingUp(&g)
        b.add(g, m.poolPlaster)
    }

    /// A pool wall along a→e (inward = into the water): tile band under the lip, plaster below,
    /// bottom edge following the floor.
    static func poolWall(_ b: inout MeshBatch, _ m: HouseMaterials, _ a: SIMD3<Float>, _ e: SIMD3<Float>, inward: SIMD3<Float>) {
        let top = -L.lipThickness, band = top - tileBand
        let len = simd_distance(a, e)
        let n = max(1, Int((len / 0.3).rounded(.up)))
        let along = simd_normalize(e - a)
        let s0 = simd_dot(a, along)
        b.add(HG.quad([SIMD3(a.x, top, a.z), SIMD3(e.x, top, e.z), SIMD3(e.x, band, e.z), SIMD3(a.x, band, a.z)],
                      normal: inward, uvOrigin: along * s0), m.poolTile)
        for k in 0..<n {
            let p = a + (e - a) * (Float(k) / Float(n)), q = a + (e - a) * (Float(k + 1) / Float(n))
            let fp = floorY(p.x, p.z) - 0.02, fq = floorY(q.x, q.z) - 0.02
            b.add(HG.quad([SIMD3(p.x, band, p.z), SIMD3(q.x, band, q.z), SIMD3(q.x, fq, q.z), SIMD3(p.x, fp, p.z)], normal: inward), m.poolPlaster)
        }
    }

    /// Two steps into the shallow east end of the pool, with tiled nosings.
    static func steps(_ b: inout MeshBatch, _ m: HouseMaterials) {
        let wallX = L.poolNorth.max.x + L.lip          // east wall of the north strip
        let zA: Float = 9.9, zB = L.poolNorth.max.y + L.lip
        let treads: [(Float, Float)] = [(0.32, -0.40), (0.64, -0.62)]
        for (depthIn, y) in treads {
            let x0 = wallX - depthIn
            b.add(HG.box(x0, floorY(x0, zA) - 0.05, zA, wallX, y, zB), m.poolPlaster)
            b.add(HG.box(x0 - 0.002, y - 0.05, zA - 0.002, x0 + 0.05, y + 0.002, zB), m.poolTile)
        }
    }

    /// Low concrete curb at the top of the drop: south edge west of the living room, and the west edge.
    static func curbs(_ b: inout MeshBatch, _ m: HouseMaterials) {
        let h = curbHeight, w = curbWidth
        b.add(HG.cbox(L.padMin.x, 0, L.padMax.y - w, -0.07, h, L.padMax.y, chamfer: 0.012), m.rough)
        b.add(HG.cbox(L.padMin.x, 0, 8.45, L.padMin.x + w, h, L.padMax.y - w, chamfer: 0.012), m.rough)
        // East side, beside the living wing (a garden strip edge).
        b.add(HG.cbox(L.padMax.x - w, 0, L.coreSouth + 1, L.padMax.x, h * 0.6, L.padMax.y, chamfer: 0.01), m.rough)
    }

    /// The 30-inch concrete beams that cantilever the living room "as much as ten feet" over the
    /// rock, under both column lines, with the footings set back from the edge; the retaining face
    /// of the pad below the cantilever.
    static func cantileverBeams(_ b: inout MeshBatch, _ m: HouseMaterials) {
        let bottom = -L.cantileverBeamDepth
        for x in [0, 6.096] as [Float] {
            // Deeper at the root, tapering a little towards the tip.
            let w: Float = 0.30
            var g = Shapes.extrude(profile: [SIMD2(14.0, cantileverSlabBottom), SIMD2(21.40, cantileverSlabBottom),
                                             SIMD2(21.40, bottom + 0.12), SIMD2(19.2, bottom), SIMD2(14.0, bottom - 0.4)],
                                   from: SIMD3(x - w / 2, 0, 0), to: SIMD3(x + w / 2, 0, 0), up: SIMD3(0, 1, 0))
            // The profile was given as (z, y) but the extrusion maps profile x to −Z for an
            // eastward axis; mirror back to +Z.
            g = g.transformed(by: simd_float4x4(scale: SIMD3(1, 1, -1)))
            b.add(Shapes.withWorldUVs(g), m.rough)
        }
        // Edge beam along the south end of the cantilever slab.
        b.add(HG.box(-0.07, -0.45, 21.10, 6.16, cantileverSlabBottom, 21.40), m.rough)
        // Retaining face of the pad under the cantilever.
        b.add(vface(SIMD3(-0.07, 0, L.padMax.y), SIMD3(6.16, 0, L.padMax.y), cantileverSlabBottom, -1.9, SIMD3(0, 0, 1), uvScale: 0.5), m.rough)
    }

    /// Low dark planting in the terrace pockets (succulent mounds and a few tufts).
    static func planting(_ b: inout MeshBatch, _ m: HouseMaterials) {
        var rng = ContentRNG(seed: 2260)
        for r in L.planters {
            let area = r.size.x * r.size.y
            for _ in 0..<Int(area * 2.2) {
                let x = rng.range(r.min.x + 0.2, r.max.x - 0.2), z = rng.range(r.min.y + 0.2, r.max.y - 0.2)
                let s = rng.range(0.18, 0.42)
                var mound = MeshBuilder.sphere(radius: 1, segments: 12, rings: 6)
                mound = mound.transformed(by: simd_float4x4(translation: SIMD3(x, planterSoil, z), scale: SIMD3(s, s * rng.range(0.5, 0.9), s)))
                b.add(HG.tint(mound, SIMD3(1, 1, 1) * rng.range(0.7, 1.2)), m.planting)
            }
        }
    }

    /// Chrome ladder on the south side of the deep end and the diving board (reference 2.6).
    static func poolFittings(_ b: inout MeshBatch, _ m: HouseMaterials) {
        let wallZ = L.poolWest.max.y + L.lip
        for x in ladderX {
            let pts: [SIMD3<Float>] = [SIMD3(x, -1.25, wallZ - 0.12), SIMD3(x, -0.05, wallZ - 0.12), SIMD3(x, 0.45, wallZ - 0.16),
                                       SIMD3(x, 0.78, wallZ - 0.02), SIMD3(x, ladderTop, wallZ + 0.12), SIMD3(x, 0.55, wallZ + 0.30),
                                       SIMD3(x, 0.0, wallZ + 0.34)]
            for k in 0..<(pts.count - 1) {
                b.add(Shapes.cylinder(from: pts[k], to: pts[k + 1], radius: 0.021, segments: 12), m.chrome)
                b.add(MeshBuilder.sphere(radius: 0.021, segments: 10, rings: 5, center: pts[k + 1]), m.chrome)
            }
        }
        for y in [-0.42, -0.72, -1.02] as [Float] {
            b.add(HG.cbox(ladderX[0], y - 0.025, wallZ - 0.20, ladderX[1], y, wallZ - 0.06, chamfer: 0.006), m.stainless)
        }
        // Diving board: a laminated board on a white pedestal at the south edge, over the deep end.
        let bx = divingBoardX
        b.add(HG.cbox(bx - 0.3, 0, divingPedestalZ.z0, bx + 0.3, 0.34, divingPedestalZ.z1, chamfer: 0.02), m.lacquer)
        var board = Shapes.chamferedBox(size: SIMD3(0.5, 0.05, 3.1), chamfer: 0.015, center: SIMD3(bx, 0.395, 16.45))
        board = Shapes.withWorldUVs(board)
        b.add(HG.tint(board, HouseMaterials.oatmeal), m.lacquer)
        b.add(HG.box(bx - 0.27, 0.34, 17.0, bx + 0.27, 0.37, 18.1), m.darkMetal)
    }

    /// The pool's water surface (top face at the water level), for `WaterSurface.mesh`.
    static func waterMesh() -> MeshGeometry {
        var g = MeshGeometry()
        for r in L.waterRects {
            g.append(HG.flat(r.min.x, r.min.y, r.max.x, r.max.y, y: L.waterLevel))
        }
        return g
    }
}
