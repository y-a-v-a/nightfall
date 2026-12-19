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
///   - Ray-tracing proxy: the same quadtree logic with coarse cells, a little lower; a fine
///     patch round the companion for the ground his visor reflects (`visorGround`).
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
        var generator = TerrainMeshGenerator(terrain: terrain, tree: tree, cellAt: { TerrainDetail.cell($0, layout: layout) })
        generator.decals = TreadDecals(field: terrain.printField, treadFoci: layout.treadFoci)
        let groups = timed("  ground mesh") { generator.buildMeshes() }
        for g in groups {
            var parts: [(MeshGeometry, MaterialID)] = []
            if !g.near.indices.isEmpty { parts.append((g.near, materials.near)) }
            if !g.tread.indices.isEmpty { parts.append((g.tread, materials.tread)) }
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
            for g in visorGround(terrain: terrain) {
                guard let mesh = MeshBatch.single(g.mid, materials.far, name: g.name + ".visor.rt") else { continue }
                stats.proxyTriangles += mesh.triangleCount
                scene.addInstance(of: scene.add(mesh), flags: .rayTracingOnly, name: g.name + ".visor.rt")
            }
        }

        timed("  rocks") { buildRocks(scene: scene, terrain: terrain, materials: materials, stats: &stats, groundTree: tree) }

        if let path = config.debugPath("terrain-tiles.png") { writeTileMap(tree: tree, layout: layout, to: path) }
        if let path = config.debugPath("terrain-sitemap.png") {
            writeSiteMap(terrain: terrain, to: path)
        }
        contentLog("  terrain triangles: ground=\(stats.renderTriangles), proxy=\(stats.proxyTriangles), rocks=\(stats.rockMeshTriangles + stats.pebbleTriangles)")
        contentLog(String(format: "  terrain: %d tiles, %.2f M render triangles, %.0f k proxy, %d rock instances (%.2f M tris in their meshes, LOD 0), %d merged rocks (%.2f M tris)",
                          stats.tiles, Double(stats.renderTriangles) / 1e6, Double(stats.proxyTriangles) / 1e3,
                          stats.rockInstances, Double(stats.rockMeshTriangles) / 1e6, stats.rocksMerged, Double(stats.pebbleTriangles) / 1e6))
        return stats
    }

    /// A fine ray-tracing ground around the companion, for the ground his gold visor reflects.
    ///
    /// The coarse proxy lies 1.5-7 cm under the rendered ground, so that the GI rays leaving the
    /// rendered surface never start beneath it. But a ray that hits it is lit through the sun's
    /// shadow map, which was drawn from the rendered ground: under the 14° sun a point 4 cm down
    /// is 16 cm deep along the light, far past the map's ~2 cm bias, so the near ground in the
    /// visor (all of it off screen, so all from the BVH) came out black in scalloped patches.
    /// Here the cells are 2.5 cm by the helmet, growing to ~15 cm 12 m out, and the surface is
    /// lifted 2 mm: within the window between the shadow map's bias below (~5 mm at 14°) and the
    /// GI rays' 1 cm start offset above. It lies over the coarse proxy, which rays no longer reach.
    static func visorGround(terrain: LunarTerrain) -> [(name: String, near: MeshGeometry, mid: MeshGeometry, tread: MeshGeometry)] {
        let centre = VisitorLayout.companion
        let radius: Float = 12
        let scale = TerrainDetail.meshScale
        let cell: (SIMD2<Float>) -> Float = { p in scale * (0.025 + 0.01 * simd_distance(p, centre)) }
        let tree = TerrainQuadtree(rootLevel: TerrainDetail.rootLevel, quads: 32, baseCell: TerrainDetail.baseCell * 2) { lo, hi in
            let q = simd_clamp(centre, lo, hi)
            let d = simd_distance(q, centre)
            return d > radius ? .greatestFiniteMagnitude : 1.4 * scale * (0.025 + 0.01 * d)
        }
        // Only the fine tiles near the companion: the rest of the tree is the coarse proxy again.
        let maxCell = scale * (0.025 + 0.01 * radius) * 1.4
        let near = tree.keepingLeaves { t in
            let (lo, hi) = tree.bounds(t)
            return tree.cellSize(t.level) <= maxCell && simd_distance(simd_clamp(centre, lo, hi), centre) <= radius
        }
        var generator = TerrainMeshGenerator(terrain: terrain, tree: near, cellAt: cell)
        generator.drop = { _ in -0.002 }
        generator.nearMaxLevel = -1
        // Its cells (up to ~20 cm) cannot follow a bootprint, so over every print it lies a centimetre or
        // two above the drawn floor, and the GI rays leaving that floor start under it: in the stage's
        // shadow, where the bounce light is all the light, the prints near the overshoes came out as
        // ink-black blobs. It is only needed where a hit is sunlit, so it stops at the radius (whole
        // tiles reached ~7 m past it, into the jettison pile) and leaves out the stage's shadow.
        let sun = TranquilityConfig.fromEnvironment().sunDirection
        return generator.buildMeshes(skirts: false).map { g in
            var g = g
            g.mid = keepTriangles(g.mid) { p in simd_distance(p, centre) <= radius && !inStageShadow(p, sun: sun) }
            return g
        }
    }

    /// Whether the ground at `p` lies in the descent stage's shadow (its body, the engine bell
    /// and the deck under it, with a margin; not the legs).
    static func inStageShadow(_ p: SIMD2<Float>, sun: SIMD3<Float>) -> Bool {
        let flat = simd_length(SIMD2(sun.x, sun.z))
        guard sun.y > 0, flat > 1e-4 else { return false }
        let towards = SIMD2(sun.x, sun.z) / flat
        let reach = LanderLayout.acrossCorners / 2 + 0.4
        for y in stride(from: Float(0.3), through: LanderLayout.upperDeck + 0.2, by: 0.1) {
            if simd_length(p + towards * (y * flat / sun.y)) < reach { return true }
        }
        return false
    }

    /// The triangles whose centre (x, z) passes `keep`, with the vertices they use.
    static func keepTriangles(_ g: MeshGeometry, _ keep: (SIMD2<Float>) -> Bool) -> MeshGeometry {
        var out = MeshGeometry()
        var remap = [UInt32](repeating: .max, count: g.vertices.count)
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let tri = [g.indices[t], g.indices[t + 1], g.indices[t + 2]]
            let c = tri.reduce(SIMD3<Float>.zero) { $0 + g.vertices[Int($1)].position } / 3
            guard keep(SIMD2(c.x, c.z)) else { continue }
            for i in tri {
                if remap[Int(i)] == .max {
                    remap[Int(i)] = UInt32(out.vertices.count)
                    out.vertices.append(g.vertices[Int(i)])
                }
                out.indices.append(remap[Int(i)])
            }
        }
        return out
    }

    /// The render quadtree for a layout.
    static func renderQuadtree(layout: TerrainLayout, meshScale: Float = TerrainDetail.meshScale) -> TerrainQuadtree {
        let trample = TrampleMinimum(layout: layout)
        return TerrainQuadtree(rootLevel: TerrainDetail.rootLevel, quads: TerrainDetail.quads, baseCell: TerrainDetail.baseCell) { lo, hi in
            // A tile may be up to 25 % coarser than asked at its nearest point (the mesh footprint is
            // twice the asked cell, so features stay at least ~1.6 cells wide).
            1.25 * meshScale * min(TerrainDetail.fociCell(lo: lo, hi: hi), trample.minimum(lo, hi),
                                                   TerrainDetail.treadCell(lo: lo, hi: hi, layout: layout))
        }
    }

    // MARK: Materials

    struct Materials {
        let near: MaterialID
        /// Print floors with the sole pattern (`TreadTextures`).
        let tread: MaterialID
        let far: MaterialID
        let rock: MaterialID
        let rockVesicular: MaterialID
        /// The dust mantle on the rocks' upward faces, shaded as soil (`RockMeshes.mantle`).
        let rockDust: MaterialID
        let glass: MaterialID

        static let rockColorScale: Float = 0.25

        init(scene: Scene, textures: RegolithTextures.Set) {
            let scale = TerrainMeshGenerator.albedoScale / RegolithTextures.albedoMean
            var n = Material(name: "regolith.near", baseColor: SIMD3(repeating: scale), roughness: 1)
            n.shadingModel = .regolith
            n.baseColorTexture = scene.add(textures.nearAlbedo)
            n.normalTexture = scene.add(textures.nearNormal)
            near = scene.add(n)
            let soles = TreadTextures.make()
            n.name = "regolith.tread"
            n.baseColorTexture = scene.add(soles.albedo)
            n.normalTexture = scene.add(soles.normal)
            tread = scene.add(n)
            var f = Material(name: "regolith.far", baseColor: SIMD3(repeating: scale), roughness: 1)
            f.shadingModel = .regolith
            f.baseColorTexture = scene.add(textures.farAlbedo)
            f.normalTexture = scene.add(textures.farNormal)
            far = scene.add(f)
            // Rocks: albedo in vertex colours (scaled by `rockColorScale`), grain and pits in the detail textures.
            let rockTextures = RockTextures.make()
            // Bare stone is Lambertian, not the soil's backscattering regolith model: under the regolith
            // model a rock face turned to the 14° sun came out no brighter than the flat soil round it,
            // so the rocks showed only their shadowed sides and read as dark flakes. The dust mantle
            // on their tops is soil, and shaded as soil.
            var r = Material(name: "rock.basalt", baseColor: SIMD3(repeating: Self.rockColorScale / RockTextures.albedoMean), roughness: 0.9)
            r.shadingModel = .defaultLit
            let fineAlbedo = scene.add(rockTextures.fine.albedo), fineNormal = scene.add(rockTextures.fine.normal)
            r.baseColorTexture = fineAlbedo
            r.normalTexture = fineNormal
            rock = scene.add(r)
            r.name = "rock.vesicular"
            r.baseColorTexture = scene.add(rockTextures.vesicular.albedo)
            r.normalTexture = scene.add(rockTextures.vesicular.normal)
            rockVesicular = scene.add(r)
            r.name = "rock.dust"
            r.shadingModel = .regolith
            r.roughness = 1
            r.baseColorTexture = fineAlbedo
            r.normalTexture = fineNormal
            r.normalScale = 0.5
            rockDust = scene.add(r)
            // The glassy "solder" blebs: dark, smooth, specular.
            glass = scene.add(Material(name: "rock.glass", baseColor: SIMD3(0.035, 0.032, 0.03), metallic: 0, roughness: 0.12))
        }
    }

    // MARK: Rocks

    /// Basalt fragments: bare Lambertian stone with a dust mantle shaded as soil on the upward
    /// faces. Keep the same material balance through the LODs: fracture structure comes from the
    /// shape, rather than extra smoothing.
    enum RockLook {
        /// Instanced LODs 1-3: tone and extra dust coat.
        static let lodTone: [Float] = [0.97, 0.96, 0.95]
        static let lodDust: [Float] = [0.2, 0.22, 0.25]
        /// Preserve fracture shoulders through LOD changes; the shape supplies edge wear.
        static let lodErosion = [0, 0, 0]
        /// A faint swelling on every LOD of the instanced blocks, so their outline is not a
        /// perfect convex polygon at any distance.
        static let blockLumps: Float = 0.065
        /// The instanced blocks seen up close: a little darker than clean stone and dust-coated.
        static let blockTone: Float = 0.98
        static let blockDust: Float = 0.2
        static let blockTopDust: Float = 0.85
        /// Half-buried boulders: dark flanks, settled soil on top, small hollows between
        /// lightly worn fracture shoulders. One material balance at every distance.
        static let boulderTone: Float = 0.95
        static let boulderLumps: Float = 0.065
        static let boulderTopDust: Float = 0.95
        static let boulderKnobs: Float = 0.018
        /// Merged rocks under 0.5 m (they stay at their one mesh out to ~200 m).
        static let smallTone: Float = 0.98
        static let pebbleTone: Float = 0.96
        /// The small rocks' coarse meshes shade as rounded lumps (see `RockMeshes.geometry`).
        static let smallCrease: Float = 55
        static let smallDust: Float = 0.3
        /// Low-frequency swelling of the merged rocks' outline (fraction of the radius).
        static let smallLumps: Float = 0.1
        /// Light edge wear on one in three merged fragments.
        static let smallErosion = [1, 0, 0]
        /// Instanced shapes whose nearest instance is farther than this from the site (no camera
        /// comes within ~100 m of them) start at the 5 k-triangle mesh, not the 20 k one.
        static let farMeshDistance: Float = 120
    }

    static func buildRocks(scene: Scene, terrain: LunarTerrain, materials: Materials, stats: inout Stats, groundTree: TerrainQuadtree? = nil) {
        let rocks = terrain.layout.rocks
        let shapes = (0..<RockScatter.shapeCount).map { RockMeshes.shape($0) }
        // Instanced shapes with LODs for the rocks ≥ 0.5 m (and every mapped rock).
        func isInstanced(_ r: RockPlacement) -> Bool { r.name != nil || r.diameter >= 0.5 }
        func meshKey(_ r: RockPlacement) -> Int { (r.shape * 8 + Int(r.kind.rawValue)) * 2 + (r.boulder ? 1 : 0) }
        var nearest: [Int: Float] = [:]
        for r in rocks where isInstanced(r) {
            let key = meshKey(r)
            nearest[key] = min(nearest[key] ?? .greatestFiniteMagnitude, simd_length(r.position))
        }
        var shapeMeshes: [Int: MeshID] = [:]
        /// A rock mesh in two parts: its dust mantle shaded as soil, its bare stone as stone.
        func rockMesh(_ g: MeshGeometry, name: String, material: MaterialID) -> Mesh {
            guard material != materials.glass else { return g.mesh(name: name, material: material) }
            let (dusty, bare) = RockMeshes.mantle(g)
            var parts: [(MeshGeometry, MaterialID)] = []
            if !dusty.indices.isEmpty { parts.append((dusty, materials.rockDust)) }
            if !bare.indices.isEmpty { parts.append((bare, material)) }
            return Mesh(name: name, parts: parts)
        }
        func instancedMesh(_ r: RockPlacement) -> MeshID {
            let key = meshKey(r)
            if let m = shapeMeshes[key] { return m }
            let shape = r.shape, kind = r.kind
            let s = r.boulder ? RockMeshes.boulder(shapes[shape % shapes.count]) : shapes[shape % shapes.count]
            let mat = kind == .glass ? materials.glass : (kind == .vesicular ? materials.rockVesicular : materials.rock)
            let top = (nearest[key] ?? 0) > RockLook.farMeshDistance ? 4 : 5
            let name = "rock.\(shape)\(r.boulder ? ".boulder" : "")"
            func lod(_ k: Int, sub: Int) -> Mesh {
                rockMesh(r.boulder
                    ? RockMeshes.geometry(s, subdivisions: sub, kind: kind, colorScale: Materials.rockColorScale,
                                          tone: RockLook.boulderTone, erosion: RockLook.lodErosion[k - 1],
                                          lumps: RockLook.boulderLumps, topDust: RockLook.boulderTopDust, knobs: RockLook.boulderKnobs)
                    : RockMeshes.geometry(s, subdivisions: sub, kind: kind, colorScale: Materials.rockColorScale,
                                          tone: RockLook.lodTone[k - 1], erosion: RockLook.lodErosion[k - 1],
                                          dust: RockLook.lodDust[k - 1], lumps: RockLook.blockLumps, topDust: RockLook.blockTopDust),
                         name: "\(name).lod\(k)", material: mat)
            }
            var mesh = rockMesh(r.boulder
                ? RockMeshes.geometry(s, subdivisions: top, kind: kind, colorScale: Materials.rockColorScale,
                                      tone: RockLook.boulderTone, lumps: RockLook.boulderLumps, topDust: RockLook.boulderTopDust, knobs: RockLook.boulderKnobs)
                : RockMeshes.geometry(s, subdivisions: top, kind: kind, colorScale: Materials.rockColorScale,
                                      tone: RockLook.blockTone, dust: RockLook.blockDust, lumps: RockLook.blockLumps, topDust: RockLook.blockTopDust),
                                name: "\(name).\(kind)", material: mat)
            mesh.lods = [
                MeshLOD(mesh: lod(1, sub: top - 1), screenFraction: 0.08),
                MeshLOD(mesh: lod(2, sub: top - 2), screenFraction: 0.02),
                MeshLOD(mesh: lod(3, sub: 2), screenFraction: 0.006),
            ]
            stats.rockMeshTriangles += mesh.triangleCount
            let id = scene.add(mesh)
            shapeMeshes[key] = id
            return id
        }
        // Small-rock geometry per shape and subdivision, reused when merging.
        var small: [Int: [(MeshGeometry, MaterialID)]] = [:]
        func smallGeometry(_ shape: Int, sub: Int, kind: RockKind, pebble: Bool) -> [(MeshGeometry, MaterialID)] {
            let key = ((shape * 8 + Int(kind.rawValue)) * 8 + sub) * 2 + (pebble ? 1 : 0)
            if let g = small[key] { return g }
            // Pebbles and small rocks are coated in soil: nearly its tone, not pale lumps lying on it.
            // Light edge wear and irregular swelling preserve angular fragments (the
            // low-resolution meshes would otherwise be crisp convex little cubes).
            let glass = kind == .glass
            let g = RockMeshes.geometry(RockMeshes.merged(shapes[shape % shapes.count], subdivisions: sub), subdivisions: sub, kind: kind,
                                        colorScale: Materials.rockColorScale,
                                        tone: glass ? 1 : (pebble ? RockLook.pebbleTone : RockLook.smallTone),
                                        erosion: glass ? 0 : RockLook.smallErosion[shape % 3], dust: glass ? 0 : RockLook.smallDust,
                                        lumps: glass ? 0 : RockLook.smallLumps, topDust: glass ? 0 : RockLook.blockTopDust,
                                        crease: sub <= 2 ? RockLook.smallCrease : 35)
            let parts: [(MeshGeometry, MaterialID)]
            if glass {
                parts = [(g, materials.glass)]
            } else {
                let (dusty, bare) = RockMeshes.mantle(g)
                parts = [(dusty, materials.rockDust), (bare, materials.rock)].filter { !$0.0.indices.isEmpty }
            }
            small[key] = parts
            return parts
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
        func cellKey(_ p: SIMD2<Float>) -> CellKey {
            let far = simd_length(p) > 120
            let cs: Float = far ? 40 : 6
            return CellKey(i: Int(floor(p.x / cs)), j: Int(floor(p.y / cs)), big: far)
        }
        // Soil fillets: a ring of soil banked against each rock of 8 cm or more within 150 m, in the
        // terrain's own material and albedo. The ground carries a low supporting drift;
        // these fitted banks carry the irregular contact above it.
        // Match the tile beneath each bank, including the far texture's world scale.
        let soilDetails: [(near: Bool, uvScale: Float)] = rocks.map { r in
            guard let tree = groundTree,
                  let tile = tree.leaf(atLattice: Int(floor(r.position.x / tree.baseCell)) + tree.half,
                                       Int(floor(r.position.y / tree.baseCell)) + tree.half) else { return (true, 0.5) }
            return tile.level <= 3 ? (true, 0.5) : (false, 1 / (256 * tree.cellSize(tile.level)))
        }
        var fillets = [MeshGeometry?](repeating: nil, count: rocks.count)
        let candidates = rocks.indices.filter { RockFillet.wanted(rocks[$0]) }
        fillets.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: (candidates.count + 63) / 64) { chunk in
                for k in (chunk * 64)..<min(candidates.count, chunk * 64 + 64) {
                    let i = candidates[k], r = rocks[i]
                    let small = !isInstanced(r)
                    var shape = r.boulder ? RockMeshes.boulder(shapes[r.shape % shapes.count]) : shapes[r.shape % shapes.count]
                    if small { shape = RockMeshes.merged(shape, subdivisions: RockFillet.subdivisions(r)) }
                    let unit = RockMeshes.geometry(shape, subdivisions: RockFillet.subdivisions(r), kind: r.kind,
                                                   colorScale: Materials.rockColorScale,
                                                   erosion: small ? RockLook.smallErosion[r.shape % 3] : 0,
                                                   lumps: small ? RockLook.smallLumps : (r.boulder ? RockLook.boulderLumps : RockLook.blockLumps),
                                                   knobs: r.boulder ? RockLook.boulderKnobs : 0)
                    base[i] = RockFillet.ring(r, rock: unit, transform: transforms[i], terrain: terrain,
                                              uvScale: soilDetails[i].uvScale,
                                              footprint: { TerrainMeshGenerator.footprint(cell: TerrainDetail.cell($0, layout: terrain.layout)) })
                }
            }
        }
        var filletTriangles = 0
        for (i, r) in rocks.enumerated() {
            if let f = fillets[i] {
                let key = cellKey(r.position)
                var entry = cells[key] ?? (MeshBatch(), MeshBatch())
                entry.0.add(f, soilDetails[i].near ? materials.near : materials.far)
                cells[key] = entry
                filletTriangles += f.indices.count / 3
            }
            if isInstanced(r) {
                let id = instancedMesh(r)
                // Only blocks of a metre or more go into the ray-tracing scene (software ray
                // tracing pays per TLAS instance); smaller ones are raster and shadow only.
                let flags: InstanceFlags = r.diameter >= 1.0 ? .default : .rasterOnly
                scene.addInstance(of: id, transform: transforms[i], flags: flags, name: r.name ?? "rock")
                stats.rockInstances += 1
                continue
            }
            let key = cellKey(r.position)
            let sub = RockMeshes.mergedSubdivisions(r)
            var entry = cells[key] ?? (MeshBatch(), MeshBatch())
            let pebble = r.diameter < 0.15
            for (g, mat) in smallGeometry(r.shape, sub: sub, kind: r.kind, pebble: pebble) { entry.0.add(g, mat, transform: transforms[i]) }
            // LOD: only the larger rocks, coarser.
            if r.diameter >= 0.06 || r.kind == .glass {
                // Never the 20-triangle icosahedron for a rock of 6 cm or more: it read as a flake.
                for (g, mat) in smallGeometry(r.shape, sub: max(r.kind == .glass ? 0 : 1, sub - 1), kind: r.kind, pebble: pebble) {
                    entry.1.add(g, mat, transform: transforms[i])
                }
            }
            cells[key] = entry
            stats.rocksMerged += 1
        }
        contentLog(String(format: "  rock fillets: %d rings, %.1f k triangles", fillets.compactMap { $0 }.count, Double(filletTriangles) / 1e3))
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
