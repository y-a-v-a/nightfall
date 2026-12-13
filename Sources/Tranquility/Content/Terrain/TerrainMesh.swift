import DemoKit
import Foundation
import Nightfall
import simd

/// A tile of the terrain quadtree. Level L tiles are `quads` cells of
/// `baseCell · 2^L` on a side; (i, j) index tiles of that level from the
/// quadtree's south-west... north-west corner (−x, −z).
struct TerrainTile: Hashable, Sendable {
    var level: Int
    var i: Int
    var j: Int
}

/// A restricted quadtree over the ground: tiles split until their cells are no
/// larger than the desired cell size anywhere inside them, then balanced so
/// neighbours differ by at most one level. Positions live on an integer
/// lattice of level-0 cells, so a vertex shared by two tiles has bit-identical
/// coordinates in both.
struct TerrainQuadtree: Sendable {
    let rootLevel: Int
    let quads: Int
    let baseCell: Float
    private(set) var leaves: [TerrainTile]
    private let leafSet: Set<TerrainTile>

    /// Lattice units per tile side at `level`.
    func span(_ level: Int) -> Int { quads << level }
    var half: Int { span(rootLevel) / 2 }

    func world(_ lattice: Int) -> Float { Float(lattice - half) * baseCell }
    func cellSize(_ level: Int) -> Float { baseCell * Float(1 << level) }

    func bounds(_ t: TerrainTile) -> (SIMD2<Float>, SIMD2<Float>) {
        let s = span(t.level)
        return (SIMD2(world(t.i * s), world(t.j * s)), SIMD2(world((t.i + 1) * s), world((t.j + 1) * s)))
    }

    /// `minCell(lo, hi)`: a lower bound of the desired cell size over the rectangle.
    init(rootLevel: Int, quads: Int, baseCell: Float, minLevel: Int = 0, minCell: (SIMD2<Float>, SIMD2<Float>) -> Float) {
        self.rootLevel = rootLevel
        self.quads = quads
        self.baseCell = baseCell
        var set = Set<TerrainTile>()
        var stack = [TerrainTile(level: rootLevel, i: 0, j: 0)]
        let s0 = quads << rootLevel
        let h0 = s0 / 2
        func bnds(_ t: TerrainTile) -> (SIMD2<Float>, SIMD2<Float>) {
            let s = quads << t.level
            return (SIMD2(Float(t.i * s - h0) * baseCell, Float(t.j * s - h0) * baseCell),
                    SIMD2(Float((t.i + 1) * s - h0) * baseCell, Float((t.j + 1) * s - h0) * baseCell))
        }
        while let t = stack.popLast() {
            let (lo, hi) = bnds(t)
            let cell = baseCell * Float(1 << t.level)
            if t.level > minLevel && cell > minCell(lo, hi) {
                for dj in 0..<2 { for di in 0..<2 { stack.append(TerrainTile(level: t.level - 1, i: t.i * 2 + di, j: t.j * 2 + dj)) } }
            } else {
                set.insert(t)
            }
        }
        // Balance: no leaf next to one more than a level coarser.
        func locate(_ x: Int, _ z: Int, in set: Set<TerrainTile>) -> TerrainTile? {
            guard x >= 0, z >= 0, x < s0, z < s0 else { return nil }
            var level = rootLevel
            while level >= 0 {
                let s = quads << level
                let t = TerrainTile(level: level, i: x / s, j: z / s)
                if set.contains(t) { return t }
                level -= 1
            }
            return nil
        }
        var changed = true
        while changed {
            changed = false
            for t in Array(set) where set.contains(t) {
                let s = quads << t.level
                let x0 = t.i * s, z0 = t.j * s
                let probes = [(x0 - 1, z0 + s / 2), (x0 + s, z0 + s / 2), (x0 + s / 2, z0 - 1), (x0 + s / 2, z0 + s)]
                for (px, pz) in probes {
                    guard let n = locate(px, pz, in: set), n.level > t.level + 1 else { continue }
                    set.remove(n)
                    for dj in 0..<2 { for di in 0..<2 { set.insert(TerrainTile(level: n.level - 1, i: n.i * 2 + di, j: n.j * 2 + dj)) } }
                    changed = true
                }
            }
        }
        leafSet = set
        leaves = set.sorted { ($0.level, $0.j, $0.i) < ($1.level, $1.j, $1.i) }
    }

    func leaf(atLattice x: Int, _ z: Int) -> TerrainTile? {
        let s0 = span(rootLevel)
        guard x >= 0, z >= 0, x < s0, z < s0 else { return nil }
        var level = rootLevel
        while level >= 0 {
            let s = span(level)
            let t = TerrainTile(level: level, i: x / s, j: z / s)
            if leafSet.contains(t) { return t }
            level -= 1
        }
        return nil
    }

    /// The same tree with only the leaves that pass `keep` left to build; edges still stitch to
    /// the whole tree.
    func keepingLeaves(_ keep: (TerrainTile) -> Bool) -> TerrainQuadtree {
        var t = self
        t.leaves = leaves.filter(keep)
        return t
    }

    /// Which sides (−x, +x, −z, +z) border a coarser tile.
    func coarseSides(_ t: TerrainTile) -> [Bool] {
        let s = span(t.level)
        let x0 = t.i * s, z0 = t.j * s
        let probes = [(x0 - 1, z0 + s / 2), (x0 + s, z0 + s / 2), (x0 + s / 2, z0 - 1), (x0 + s / 2, z0 + s)]
        return probes.map { p in (leaf(atLattice: p.0, p.1)?.level ?? t.level) > t.level }
    }
}

/// Builds the ground meshes from the quadtree and the height model.
struct TerrainMeshGenerator {
    let terrain: LunarTerrain
    let tree: TerrainQuadtree
    /// Desired cell size at a point (the footprint is twice this).
    let cellAt: (SIMD2<Float>) -> Float
    /// Lowered by this much (proxy meshes sit under the render surface).
    var drop: (Float) -> Float = { _ in 0 }
    /// Highest level that uses the near (clod-scale) material.
    var nearMaxLevel = 3
    /// The print floors that take the tread atlas (render mesh only), on near tiles of at least
    /// `TreadDecals.minLevel`: finer tiles carry their ribs as geometry.
    var decals: TreadDecals?

    /// Albedo is stored in vertex colours divided by this (so 8-bit steps are < 1 %).
    static let albedoScale: Float = 0.16

    struct TileGeometry {
        var tile: TerrainTile
        var geometry: MeshGeometry
        var near: Bool
        /// Surface vertices (no skirt) in grid order, (quads + 1)², for tests.
        var surfaceCount: Int
        /// Print-floor triangles taken out of `geometry`, in the tread material.
        var tread = MeshGeometry()
    }

    static func footprint(cell: Float) -> Float { 2 * cell }

    func build(_ t: TerrainTile, skirts: Bool = true) -> TileGeometry {
        let q = tree.quads
        let n = q + 1
        let step = 1 << t.level
        let s = tree.span(t.level)
        let ox = t.i * s, oz = t.j * s
        let c = tree.cellSize(t.level)
        let coarse = tree.coarseSides(t)
        var pos = [SIMD3<Float>](repeating: .zero, count: n * n)
        var albedo = [SIMD3<Float>](repeating: .zero, count: n * n)
        var cells = [Float](repeating: 0, count: n * n)
        for b in 0..<n {
            for a in 0..<n {
                let x = tree.world(ox + a * step), z = tree.world(oz + b * step)
                let p = SIMD2(x, z)
                let g = cellAt(p)
                let smp = terrain.sample(p, footprint: Self.footprint(cell: g))
                pos[b * n + a] = SIMD3(x, smp.height - drop(g), z)
                albedo[b * n + a] = terrain.albedo(p, fresh: smp.fresh, printInside: smp.printInside)
                cells[b * n + a] = g
            }
        }
        // Stitch: on a side next to a coarser tile, odd vertices lie on the line between
        // their even neighbours (the coarser tile's edge).
        func stitch(_ idx: (Int) -> Int) {
            for k in stride(from: 1, to: q, by: 2) {
                let a = pos[idx(k - 1)], b = pos[idx(k + 1)]
                pos[idx(k)].y = (a.y + b.y) * 0.5
            }
        }
        if coarse[0] { stitch { $0 * n } }
        if coarse[1] { stitch { $0 * n + q } }
        if coarse[2] { stitch { $0 } }
        if coarse[3] { stitch { q * n + $0 } }

        var normals = [SIMD3<Float>](repeating: SIMD3(0, 1, 0), count: n * n)
        for b in 0..<n {
            for a in 0..<n {
                let i = b * n + a
                if a > 0 && a < q && b > 0 && b < q {
                    let dx = pos[i + 1].y - pos[i - 1].y, dz = pos[i + n].y - pos[i - n].y
                    normals[i] = simd_normalize(SIMD3(-dx, 2 * c, -dz))
                } else {
                    // Boundary: from the height model with a position-only step, so the tile
                    // across the edge computes the same normal.
                    let p = SIMD2(pos[i].x, pos[i].z)
                    let g = cells[i]
                    let fp = Self.footprint(cell: g)
                    let e = max(g, c)
                    let hx0 = terrain.sample(p - SIMD2(e, 0), footprint: fp).height
                    let hx1 = terrain.sample(p + SIMD2(e, 0), footprint: fp).height
                    let hz0 = terrain.sample(p - SIMD2(0, e), footprint: fp).height
                    let hz1 = terrain.sample(p + SIMD2(0, e), footprint: fp).height
                    normals[i] = simd_normalize(SIMD3(-(hx1 - hx0), 2 * e, -(hz1 - hz0)))
                }
            }
        }
        func averageNormals(_ idx: (Int) -> Int) {
            for k in stride(from: 1, to: q, by: 2) {
                normals[idx(k)] = simd_normalize(normals[idx(k - 1)] + normals[idx(k + 1)])
            }
        }
        if coarse[0] { averageNormals { $0 * n } }
        if coarse[1] { averageNormals { $0 * n + q } }
        if coarse[2] { averageNormals { $0 } }
        if coarse[3] { averageNormals { q * n + $0 } }

        let near = t.level <= nearMaxLevel
        // Near: a 2 m tile of clod-scale detail; farther: a self-similar crater field
        // repeating every 256 cells of the tile's level.
        let uvScale: Float = near ? 0.5 : 1 / (256 * c)
        var g = MeshGeometry()
        g.vertices.reserveCapacity(n * n + (skirts ? 4 * n : 0))
        g.indices.reserveCapacity(q * q * 6 + (skirts ? 4 * q * 6 : 0))
        for i in 0..<(n * n) {
            let p = pos[i], nn = normals[i]
            var tangent = SIMD3<Float>(1, 0, 0) - nn * nn.x
            tangent = simd_normalize(tangent)
            // Dither the 8-bit albedo so gentle gradients (the blast halo) do not band.
            let hsh = TMath.hash(UInt32(bitPattern: Int32(truncatingIfNeeded: Int(p.x * 997))) ^ TMath.hash(UInt32(bitPattern: Int32(truncatingIfNeeded: Int(p.z * 991)))))
            let dither = (Float(hsh >> 8) / 16_777_216 - 0.5) / 255
            let col = albedo[i] / Self.albedoScale + dither
            g.vertices.append(Vertex(position: p, normal: nn, tangent: SIMD4(tangent, -1),
                                     uv0: SIMD2(p.x, p.z) * uvScale, color: ColorMath.packRGBA8(SIMD4(col, 1))))
        }
        // The print floors: which print's floor each vertex lies in.
        var owner: [Int32] = []
        var tread = MeshGeometry()
        var remap: [Int32] = []
        if near, t.level >= TreadDecals.minLevel, let decals {
            owner = [Int32](repeating: -1, count: n * n)
            for i in 0..<(n * n) { owner[i] = decals.owner(SIMD2(pos[i].x, pos[i].z)) }
            remap = [Int32](repeating: -1, count: n * n)
        }
        func emit(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
            if !owner.isEmpty {
                let k = owner[Int(a)]
                if k >= 0 && owner[Int(b)] == k && owner[Int(c)] == k, let decals {
                    for v in [a, b, c] {
                        if remap[Int(v)] < 0 {
                            remap[Int(v)] = Int32(tread.vertices.count)
                            tread.vertices.append(decals.vertex(g.vertices[Int(v)], print: Int(k)))
                        }
                        tread.indices.append(UInt32(remap[Int(v)]))
                    }
                    return
                }
            }
            g.indices += [a, b, c]
        }
        for b in 0..<q {
            for a in 0..<q {
                let i0 = UInt32(b * n + a), i1 = i0 + 1, i2 = i0 + UInt32(n), i3 = i2 + 1
                // Split each quad along its shorter diagonal in 3D (crater rims stay crisp).
                let d03 = simd_distance_squared(pos[Int(i0)], pos[Int(i3)])
                let d12 = simd_distance_squared(pos[Int(i1)], pos[Int(i2)])
                if d03 <= d12 {
                    emit(i0, i2, i3); emit(i0, i3, i1)
                } else {
                    emit(i0, i2, i1); emit(i1, i2, i3)
                }
            }
        }
        if skirts {
            // A short curtain under every edge hides any pinhole where tiles of different
            // levels meet.
            let depth = 0.6 * c + 0.004
            let sides: [[Int]] = [
                (0..<n).map { $0 * n },                  // −x, running +z
                (0..<n).map { (n - 1 - $0) * n + q },    // +x, running −z
                (0..<n).map { n - 1 - $0 },              // −z, running −x
                (0..<n).map { q * n + $0 },              // +z, running +x
            ]
            for side in sides {
                let base = UInt32(g.vertices.count)
                for idx in side {
                    var v = g.vertices[idx]
                    v.position.y -= depth
                    g.vertices.append(v)
                }
                for k in 0..<(side.count - 1) {
                    let a = UInt32(side[k]), b = UInt32(side[k + 1])
                    let a2 = base + UInt32(k), b2 = a2 + 1
                    g.indices += [a, a2, b2, a, b2, b]
                }
            }
        }
        return TileGeometry(tile: t, geometry: g, near: near, surfaceCount: n * n, tread: tread)
    }

    /// Builds every leaf in parallel and groups them into meshes of up to ~16 tiles
    /// (the renderer culls large meshes in chunks).
    func buildMeshes(skirts: Bool = true) -> [(name: String, near: MeshGeometry, mid: MeshGeometry, tread: MeshGeometry)] {
        let leaves = tree.leaves
        var tiles = [TileGeometry?](repeating: nil, count: leaves.count)
        tiles.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: leaves.count) { k in
                base[k] = build(leaves[k], skirts: skirts)
            }
        }
        var groups: [TerrainTile: (MeshGeometry, MeshGeometry, MeshGeometry)] = [:]
        var order: [TerrainTile] = []
        for t in tiles.compactMap({ $0 }) {
            let gl = min(tree.rootLevel, max(t.tile.level + 3, 9))
            let shift = gl - t.tile.level
            let key = TerrainTile(level: gl, i: t.tile.i >> shift, j: t.tile.j >> shift)
            if groups[key] == nil { groups[key] = (MeshGeometry(), MeshGeometry(), MeshGeometry()); order.append(key) }
            if t.near { groups[key]!.0.append(t.geometry) } else { groups[key]!.1.append(t.geometry) }
            if !t.tread.indices.isEmpty { groups[key]!.2.append(t.tread) }
        }
        return order.map { k in ("terrain.L\(k.level).\(k.i).\(k.j)", groups[k]!.0, groups[k]!.1, groups[k]!.2) }
    }
}
