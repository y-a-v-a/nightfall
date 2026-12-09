import DemoKit
import Foundation
import Nightfall
import simd

/// The ground: regolith from under the lander to beyond the horizon, craters,
/// rocks, bootprints and tracks.
///
///   - Render mesh: a restricted quadtree of 64 × 64-cell tiles (`TerrainQuadtree`),
///     from 3 mm cells at the AS11-40-5878 print and 2.5 cm over the trampled soil
///     to ~100 m cells 13 km out (the limb seen from 30 m up is 10 km away). Edges
///     next to a coarser tile are stitched and every tile has a skirt. Raster only.
///   - Ray-tracing proxy: the same quadtree logic with coarse cells, a little lower.
///   - Rocks: the mapped rocks and big blocks as instances of ~40 chiselled shapes with
///     LODs (in the ray-tracing scene); pebbles and small rocks merged per cell
///     (raster and shadows only).
enum TerrainBuilder {
    struct Stats {
        var tiles = 0
        var renderTriangles = 0
        var proxyTriangles = 0
        var rockInstances = 0
        var pebbleTriangles = 0
        var rocksMerged = 0
        var rockMeshTriangles = 0
    }

    static func build(scene: Scene, config: TranquilityConfig, terrain: LunarTerrain, rng: ContentRNG) {
        _ = buildWithStats(scene: scene, config: config, terrain: terrain)
    }

    static func buildWithStats(scene: Scene, config: TranquilityConfig, terrain: LunarTerrain) -> Stats {
        var stats = Stats()
        let layout = terrain.layout
        let textures = timed("  regolith textures") { RegolithTextures.make() }
        let materials = Materials(scene: scene, textures: textures)

        let tree = timed("  quadtree") { renderQuadtree(layout: layout) }
        stats.tiles = tree.leaves.count
        var perLevel = [Int](repeating: 0, count: TerrainDetail.rootLevel + 1)
        for t in tree.leaves { perLevel[t.level] += 1 }
        contentLog("  tiles per level: " + perLevel.enumerated().filter { $0.1 > 0 }.map { "L\($0.0) (\(String(format: "%.3g", tree.cellSize($0.0))) m): \($0.1)" }.joined(separator: ", "))
        let generator = TerrainMeshGenerator(terrain: terrain, tree: tree, cellAt: { TerrainDetail.cell($0, layout: layout) })
        let groups = timed("  ground mesh") { generator.buildMeshes() }
        for g in groups {
            var parts: [(MeshGeometry, MaterialID)] = []
            if !g.near.indices.isEmpty { parts.append((g.near, materials.near)) }
            if !g.mid.indices.isEmpty { parts.append((g.mid, materials.far)) }
            guard !parts.isEmpty else { continue }
            let mesh = Mesh(name: g.name, parts: parts)
            stats.renderTriangles += mesh.triangleCount
            scene.addInstance(of: scene.add(mesh), flags: .rasterOnly, name: g.name)
        }

        timed("  ray-tracing ground") {
            let proxyCell: (SIMD2<Float>) -> Float = { p in max(0.5, 0.06 * simd_length(p)) }
            let proxyTree = TerrainQuadtree(rootLevel: TerrainDetail.rootLevel, quads: 32, baseCell: TerrainDetail.baseCell * 2) { lo, hi in
                let q = simd_clamp(SIMD2<Float>.zero, lo, hi)
                return 1.4 * max(0.5, 0.06 * simd_length(q))
            }
            var proxy = TerrainMeshGenerator(terrain: terrain, tree: proxyTree, cellAt: proxyCell)
            proxy.drop = { g in 0.015 + 0.05 * g }
            proxy.nearMaxLevel = -1
            for g in proxy.buildMeshes(skirts: false) {
                guard let mesh = MeshBatch.single(g.mid, materials.far, name: g.name + ".rt") else { continue }
                stats.proxyTriangles += mesh.triangleCount
                scene.addInstance(of: scene.add(mesh), flags: .rayTracingOnly, name: g.name + ".rt")
            }
        }

        timed("  rocks") { buildRocks(scene: scene, terrain: terrain, materials: materials, stats: &stats) }

        if let path = config.debugPath("terrain-tiles.png") { writeTileMap(tree: tree, layout: layout, to: path) }
        if let path = config.debugPath("terrain-sitemap.png") {
            writeSiteMap(terrain: terrain, to: path)
        }
        contentLog(String(format: "  terrain: %d tiles, %.2f M render triangles, %.0f k proxy, %d rock instances (%.2f M tris in their meshes, LOD 0), %d merged rocks (%.2f M tris)",
                          stats.tiles, Double(stats.renderTriangles) / 1e6, Double(stats.proxyTriangles) / 1e3,
                          stats.rockInstances, Double(stats.rockMeshTriangles) / 1e6, stats.rocksMerged, Double(stats.pebbleTriangles) / 1e6))
        return stats
    }

    /// The render quadtree for a layout.
    static func renderQuadtree(layout: TerrainLayout) -> TerrainQuadtree {
        let trample = TrampleMinimum(layout: layout)
        return TerrainQuadtree(rootLevel: TerrainDetail.rootLevel, quads: TerrainDetail.quads, baseCell: TerrainDetail.baseCell) { lo, hi in
            // A tile may be up to 25 % coarser than asked at its nearest point (the mesh footprint is
            // twice the asked cell, so features stay at least ~1.6 cells wide).
            1.25 * TerrainDetail.meshScale * min(TerrainDetail.fociCell(lo: lo, hi: hi), trample.minimum(lo, hi))
        }
    }

    // MARK: Materials

    struct Materials {
        let near: MaterialID
        let far: MaterialID
        let rock: MaterialID
        let rockVesicular: MaterialID
        let glass: MaterialID

        static let rockColorScale: Float = 0.25

        init(scene: Scene, textures: RegolithTextures.Set) {
            let scale = TerrainMeshGenerator.albedoScale / RegolithTextures.albedoMean
            var n = Material(name: "regolith.near", baseColor: SIMD3(repeating: scale), roughness: 1)
            n.shadingModel = .regolith
            n.baseColorTexture = scene.add(textures.nearAlbedo)
            n.normalTexture = scene.add(textures.nearNormal)
            near = scene.add(n)
            var f = Material(name: "regolith.far", baseColor: SIMD3(repeating: scale), roughness: 1)
            f.shadingModel = .regolith
            f.baseColorTexture = scene.add(textures.farAlbedo)
            f.normalTexture = scene.add(textures.farNormal)
            far = scene.add(f)
            // Rocks: albedo in vertex colours (scaled by `rockColorScale`), grain and pits in the detail textures.
            let rockTextures = RockTextures.make()
            var r = Material(name: "rock.basalt", baseColor: SIMD3(repeating: Self.rockColorScale / RockTextures.albedoMean), roughness: 1)
            r.shadingModel = .regolith
            r.baseColorTexture = scene.add(rockTextures.fine.albedo)
            r.normalTexture = scene.add(rockTextures.fine.normal)
            rock = scene.add(r)
            r.name = "rock.vesicular"
            r.baseColorTexture = scene.add(rockTextures.vesicular.albedo)
            r.normalTexture = scene.add(rockTextures.vesicular.normal)
            rockVesicular = scene.add(r)
            // The glassy "solder" blebs: dark, smooth, specular.
            glass = scene.add(Material(name: "rock.glass", baseColor: SIMD3(0.035, 0.032, 0.03), metallic: 0, roughness: 0.12))
        }
    }

    // MARK: Rocks

    static func buildRocks(scene: Scene, terrain: LunarTerrain, materials: Materials, stats: inout Stats) {
        let rocks = terrain.layout.rocks
        let shapes = (0..<RockScatter.shapeCount).map { RockMeshes.shape($0) }
        // Instanced shapes with LODs for the rocks ≥ 0.5 m (and every mapped rock).
        var shapeMeshes: [Int: MeshID] = [:]
        func instancedMesh(_ shape: Int, kind: RockKind) -> MeshID {
            let key = shape * 8 + Int(kind.rawValue)
            if let m = shapeMeshes[key] { return m }
            let s = shapes[shape % shapes.count]
            let mat = kind == .glass ? materials.glass : (kind == .vesicular ? materials.rockVesicular : materials.rock)
            var mesh = RockMeshes.geometry(s, subdivisions: 5, kind: kind, colorScale: Materials.rockColorScale).mesh(name: "rock.\(shape).\(kind)", material: mat)
            mesh.lods = [
                MeshLOD(mesh: RockMeshes.geometry(s, subdivisions: 4, kind: kind, colorScale: Materials.rockColorScale).mesh(name: "rock.\(shape).lod1", material: mat), screenFraction: 0.08),
                MeshLOD(mesh: RockMeshes.geometry(s, subdivisions: 3, kind: kind, colorScale: Materials.rockColorScale).mesh(name: "rock.\(shape).lod2", material: mat), screenFraction: 0.02),
                MeshLOD(mesh: RockMeshes.geometry(s, subdivisions: 1, kind: kind, colorScale: Materials.rockColorScale).mesh(name: "rock.\(shape).lod3", material: mat), screenFraction: 0.006),
            ]
            stats.rockMeshTriangles += mesh.triangleCount
            let id = scene.add(mesh)
            shapeMeshes[key] = id
            return id
        }
        // Small-rock geometry per shape and subdivision, reused when merging.
        var small: [Int: MeshGeometry] = [:]
        func smallGeometry(_ shape: Int, sub: Int, kind: RockKind, pebble: Bool) -> MeshGeometry {
            let key = ((shape * 8 + Int(kind.rawValue)) * 8 + sub) * 2 + (pebble ? 1 : 0)
            if let g = small[key] { return g }
            // Pebbles are coated in soil: nearly its tone, not pale lumps lying on it. Half the small
            // rocks are worn round (the low-resolution meshes would otherwise be crisp little cubes).
            let g = RockMeshes.geometry(shapes[shape % shapes.count], subdivisions: sub, kind: kind, colorScale: Materials.rockColorScale,
                                        tone: pebble && kind != .glass ? 0.85 : 1, erosion: kind != .glass && shape % 2 == 0 ? 1 : 0)
            small[key] = g
            return g
        }
        // Transforms in parallel (each asks the terrain several times).
        var transforms = [simd_float4x4](repeating: matrix_identity_float4x4, count: rocks.count)
        transforms.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: (rocks.count + 255) / 256) { chunk in
                for i in (chunk * 256)..<min(rocks.count, chunk * 256 + 256) { base[i] = RockMeshes.transform(rocks[i], terrain: terrain) }
            }
        }
        // Merge the small ones into cells: 6 m near the site, 40 m beyond 120 m.
        struct CellKey: Hashable { var i: Int; var j: Int; var big: Bool }
        var cells: [CellKey: (MeshBatch, MeshBatch)] = [:]
        for (i, r) in rocks.enumerated() {
            if r.name != nil || r.diameter >= 0.5 {
                let id = instancedMesh(r.shape, kind: r.kind)
                // Only blocks of a metre or more go into the ray-tracing scene (software ray
                // tracing pays per TLAS instance); smaller ones are raster and shadow only.
                let flags: InstanceFlags = r.diameter >= 1.0 ? .default : .rasterOnly
                scene.addInstance(of: id, transform: transforms[i], flags: flags, name: r.name ?? "rock")
                stats.rockInstances += 1
                continue
            }
            let far = simd_length(r.position) > 120
            let cs: Float = far ? 40 : 6
            let key = CellKey(i: Int(floor(r.position.x / cs)), j: Int(floor(r.position.y / cs)), big: far)
            let sub = r.diameter < 0.04 ? 0 : (r.diameter < 0.12 ? 1 : (r.diameter < 0.3 ? 2 : 3))
            let mat = r.kind == .glass ? materials.glass : materials.rock
            var entry = cells[key] ?? (MeshBatch(), MeshBatch())
            let pebble = r.diameter < 0.15
            entry.0.add(smallGeometry(r.shape, sub: sub, kind: r.kind, pebble: pebble), mat, transform: transforms[i])
            // LOD: only the larger rocks, coarser.
            if r.diameter >= 0.06 || r.kind == .glass {
                entry.1.add(smallGeometry(r.shape, sub: max(0, sub - 1), kind: r.kind, pebble: pebble), mat, transform: transforms[i])
            }
            cells[key] = entry
            stats.rocksMerged += 1
        }
        for (key, entry) in cells {
            let name = "pebbles.\(key.big ? "far" : "near").\(key.i).\(key.j)"
            guard var mesh = entry.0.mesh(name: name) else { continue }
            if let lod = entry.1.mesh(name: name + ".lod1") {
                mesh.lods = [MeshLOD(mesh: lod, screenFraction: 0.05)]
            }
            stats.pebbleTriangles += mesh.triangleCount
            scene.addInstance(of: scene.add(mesh), flags: .rasterOnly, name: name)
        }
    }

    // MARK: Debug

    static func writeSiteMap(terrain: LunarTerrain, to path: String) {
        let n = 1024
        let half: Float = 64
        var rgba = [UInt8](repeating: 255, count: n * n * 4)
        rgba.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { y in
                for x in 0..<n {
                    let p = SIMD2<Float>((Float(x) + 0.5) / Float(n) * 2 * half - half, (Float(y) + 0.5) / Float(n) * 2 * half - half)
                    let a = terrain.albedo(p, fresh: 0, printInside: 0)
                    for c in 0..<3 { base[(y * n + x) * 4 + c] = UInt8(min(255, ColorMath.linearToSrgb(a[c] * 4) * 255)) }
                }
            }
        }
        TextureGen.writeRGBA(rgba, width: n, height: n, to: path)
    }
}

/// Lower bound of the trampled-soil cell size over 0.5 m cells, for quadtree refinement.
struct TrampleMinimum {
    let origin: SIMD2<Float>
    let cell: Float = 0.5
    let nx: Int, nz: Int
    let values: [Float]

    init(layout: TerrainLayout) {
        let dm = layout.disturbanceMap
        origin = dm.origin
        nx = Int(ceil(Float(dm.nx) * dm.cell / cell)) + 1
        nz = Int(ceil(Float(dm.nz) * dm.cell / cell)) + 1
        var v = [Float](repeating: .greatestFiniteMagnitude, count: nx * nz)
        let o = origin, c = cell, nxx = nx, nzz = nz
        v.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: nzz) { j in
                for i in 0..<nxx {
                    var m = Float.greatestFiniteMagnitude
                    // Sample the cell and a 0.15 m margin every 5 cm.
                    for b in 0...13 {
                        for a in 0...13 {
                            let p = o + SIMD2(Float(i) * c - 0.15 + Float(a) * 0.0615, Float(j) * c - 0.15 + Float(b) * 0.0615)
                            m = min(m, TerrainDetail.trampledCell(p, layout: layout))
                        }
                    }
                    base[j * nxx + i] = m
                }
            }
        }
        values = v
    }

    func minimum(_ lo: SIMD2<Float>, _ hi: SIMD2<Float>) -> Float {
        let i0 = max(0, Int(floor((lo.x - origin.x) / cell))), i1 = min(nx - 1, Int(floor((hi.x - origin.x) / cell)))
        let j0 = max(0, Int(floor((lo.y - origin.y) / cell))), j1 = min(nz - 1, Int(floor((hi.y - origin.y) / cell)))
        guard i0 <= i1, j0 <= j1 else { return .greatestFiniteMagnitude }
        var m = Float.greatestFiniteMagnitude
        for j in j0...j1 { for i in i0...i1 { m = min(m, values[j * nx + i]) } }
        return m
    }
}

extension MeshBatch {
    static func single(_ g: MeshGeometry, _ material: MaterialID, name: String) -> Mesh? {
        guard !g.indices.isEmpty else { return nil }
        return g.mesh(name: name, material: material)
    }
}

extension TerrainBuilder {
    /// Debug: the quadtree leaves round the site, coloured by level, with the disturbance mask.
    static func writeTileMap(tree: TerrainQuadtree, layout: TerrainLayout, half: Float = 80, to path: String) {
        let n = 1024
        var rgba = [UInt8](repeating: 255, count: n * n * 4)
        let palette: [SIMD3<Float>] = [SIMD3(1, 1, 1), SIMD3(1, 0, 1), SIMD3(1, 0, 0), SIMD3(1, 0.6, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0),
                                       SIMD3(0, 1, 1), SIMD3(0, 0.5, 1), SIMD3(0, 0, 1), SIMD3(0.5, 0, 1), SIMD3(0.3, 0.3, 0.3)]
        for y in 0..<n {
            for x in 0..<n {
                let p = SIMD2<Float>((Float(x) + 0.5) / Float(n) * 2 * half - half, (Float(y) + 0.5) / Float(n) * 2 * half - half)
                let lx = Int((p.x / tree.baseCell).rounded(.down)) + tree.half, lz = Int((p.y / tree.baseCell).rounded(.down)) + tree.half
                let level = tree.leaf(atLattice: lx, lz)?.level ?? 10
                var c = palette[min(level, palette.count - 1)] * 0.7
                c += SIMD3(repeating: 0.3 * layout.disturbanceMap.sample(p))
                for k in 0..<3 { rgba[(y * n + x) * 4 + k] = UInt8(min(255, c[k] * 255)) }
            }
        }
        TextureGen.writeRGBA(rgba, width: n, height: n, to: path)
    }
}
