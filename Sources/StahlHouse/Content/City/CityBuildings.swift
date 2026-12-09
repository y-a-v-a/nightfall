import DemoKit
import Foundation
import Nightfall
import simd

/// Materials shared by the city's buildings. Window emission is not tinted by
/// vertex colour, so variety comes from several window materials (different lit
/// fractions, colours and cell sizes) assigned per building and floor band, plus
/// per-building uv offsets that reshuffle which cells are lit.
///
/// Night photography targets: windows are small (frames take 30–60 % of each cell),
/// most are dark, and a lit window is 8–20 nits in a home (curtained rooms at
/// 50–150 lux) and 35–70 nits in an office (300–500 lux behind tinted glass).
/// Colours vary per building: 2700–3000 K homes and retrofitted offices, 4100 K
/// neutral offices, 5000 K green-tinted fluorescent floors.
final class CityMaterials {
    /// The three office floor states: a mostly dark floor, a working floor, an empty floor.
    struct WindowSet {
        let dim: MaterialID
        let lit: MaterialID
        let dark: MaterialID
    }

    let scene: Scene
    let roof: MaterialID
    let roofTile: MaterialID
    let wall: MaterialID
    let houseWarm: MaterialID
    let houseCool: MaterialID
    let apartmentWarm: MaterialID
    let apartmentCool: MaterialID
    let hotel: MaterialID
    let storefront: MaterialID
    let hospital: MaterialID
    let floodlitStone: MaterialID
    let officeSets: [WindowSet]
    let towerSets: [WindowSet]
    private var emissive: [String: MaterialID] = [:]

    /// A house window material: mostly warm, one in five cool (LED bulbs, television light).
    func house(_ h: Float) -> MaterialID { h < 0.8 ? houseWarm : houseCool }
    func apartment(_ h: Float) -> MaterialID { h < 0.7 ? apartmentWarm : apartmentCool }
    /// Office floors of one building (masonry or concrete frame), picked by a per-building hash.
    func office(_ h: Float) -> WindowSet { officeSets[min(officeSets.count - 1, Int(h * Float(officeSets.count)))] }
    /// Curtain-wall floors of one glass tower.
    func tower(_ h: Float) -> WindowSet { towerSets[min(towerSets.count - 1, Int(h * Float(towerSets.count)))] }

    init(scene: Scene, era: LightingEra) {
        self.scene = scene
        let old = era == .shulman1960
        let warm = ColorMath.blackbody(kelvin: old ? 2600 : 2800)
        let cool = old ? ColorMath.blackbody(kelvin: 6500) * SIMD3(0.8, 0.9, 1.0) : ColorMath.blackbody(kelvin: 4000)
        // Office colours: warm-white retrofit, neutral, green-tinted fluorescent (1960: incandescent and early fluorescent).
        let officeColours: [SIMD3<Float>] = old
            ? [ColorMath.blackbody(kelvin: 3000), ColorMath.blackbody(kelvin: 4200) * SIMD3(0.94, 1.0, 0.92), ColorMath.blackbody(kelvin: 3600)]
            : [ColorMath.blackbody(kelvin: 3000), ColorMath.blackbody(kelvin: 4100), ColorMath.blackbody(kelvin: 5000) * SIMD3(0.93, 1.0, 0.9)]
        func windows(_ name: String, base: SIMD3<Float>, cell: SIMD2<Float>, lit: Float, nits: Float, color: SIMD3<Float>,
                     frame: Float, seed: Float, roughness: Float = 0.6) -> MaterialID {
            var m = Material(name: "city.\(name)", baseColor: base, roughness: roughness)
            var w = ProceduralWindows()
            w.cellsPerMetre = SIMD2(1 / cell.x, 1 / cell.y)
            w.litFraction = lit
            w.luminance = nits
            w.color = color
            w.frameFraction = frame
            w.seed = seed
            m.proceduralWindows = w
            return scene.add(m)
        }
        roof = scene.add(Material(name: "city.roof", baseColor: SIMD3(0.16, 0.16, 0.155), roughness: 0.9))
        roofTile = scene.add(Material(name: "city.roof.tile", baseColor: SIMD3(0.22, 0.12, 0.08), roughness: 0.8))
        wall = scene.add(Material(name: "city.wall", baseColor: SIMD3(0.50, 0.48, 0.44), roughness: 0.85))
        // Houses: small windows (about 1.4 × 1.1 m in a 3.6 × 3 m cell), 7–8 % lit at 6–7 nits.
        houseWarm = windows("house.warm", base: SIMD3(0.55, 0.52, 0.47), cell: SIMD2(3.6, 3.0), lit: 0.08, nits: 7, color: warm, frame: 0.62, seed: 1)
        houseCool = windows("house.cool", base: SIMD3(0.55, 0.52, 0.47), cell: SIMD2(3.6, 3.0), lit: 0.07, nits: 6, color: cool, frame: 0.62, seed: 13)
        apartmentWarm = windows("apartment.warm", base: SIMD3(0.52, 0.50, 0.46), cell: SIMD2(3.2, 3.0), lit: 0.13, nits: 10, color: warm, frame: 0.52, seed: 2)
        apartmentCool = windows("apartment.cool", base: SIMD3(0.52, 0.50, 0.46), cell: SIMD2(3.2, 3.0), lit: 0.1, nits: 9, color: cool, frame: 0.52, seed: 14)
        hotel = windows("hotel", base: SIMD3(0.50, 0.48, 0.45), cell: SIMD2(3.6, 3.1), lit: 0.3, nits: 18, color: warm, frame: 0.45, seed: 3)
        // Shop fronts: big glass, a third still lit late, 35 nits.
        storefront = windows("storefront", base: SIMD3(0.32, 0.31, 0.30), cell: SIMD2(5, 4.5), lit: 0.35, nits: 35,
                             color: ColorMath.blackbody(kelvin: 3500), frame: 0.25, seed: 4)
        // Offices: punched windows about 1.1 × 2.6 m in a 1.6 × 3.8 m cell.
        officeSets = officeColours.enumerated().map { i, c in
            let s = Float(5 + i * 3)
            return WindowSet(
                dim: windows("office.dim.\(i)", base: SIMD3(0.36, 0.36, 0.36), cell: SIMD2(1.6, 3.8), lit: 0.12, nits: 35, color: c, frame: 0.32, seed: s),
                lit: windows("office.lit.\(i)", base: SIMD3(0.36, 0.36, 0.36), cell: SIMD2(1.6, 3.8), lit: 0.45, nits: 55, color: c, frame: 0.32, seed: s + 1),
                dark: windows("office.dark.\(i)", base: SIMD3(0.36, 0.36, 0.36), cell: SIMD2(1.6, 3.8), lit: 0.03, nits: 30, color: c, frame: 0.32, seed: s + 2))
        }
        // Glass towers: dark blue-grey curtain wall, 4 m floors, mullions every 1.5 m.
        let glass = SIMD3<Float>(0.08, 0.10, 0.13)
        towerSets = officeColours.enumerated().map { i, c in
            let s = Float(20 + i * 3)
            return WindowSet(
                dim: windows("tower.dim.\(i)", base: glass, cell: SIMD2(1.5, 4.0), lit: 0.14, nits: 40, color: c, frame: 0.26, seed: s, roughness: 0.15),
                lit: windows("tower.lit.\(i)", base: glass, cell: SIMD2(1.5, 4.0), lit: 0.5, nits: 70, color: c, frame: 0.26, seed: s + 1, roughness: 0.15),
                dark: windows("tower.dark.\(i)", base: glass, cell: SIMD2(1.5, 4.0), lit: 0.03, nits: 35, color: c, frame: 0.26, seed: s + 2, roughness: 0.15))
        }
        hospital = windows("hospital", base: SIMD3(0.55, 0.53, 0.50), cell: SIMD2(3.0, 3.8), lit: 0.45, nits: 35,
                           color: ColorMath.blackbody(kelvin: 4500), frame: 0.4, seed: 11)
        // Floodlit masonry (City Hall, Art Deco towers): about 1.5 nits of surface luminance
        // (soft low-district floodlighting) plus windows.
        var stone = Material(name: "city.floodlit", baseColor: SIMD3(0.68, 0.65, 0.60), roughness: 0.8)
        stone.emissiveColor = ColorMath.blackbody(kelvin: 3400)
        stone.emissiveLuminance = 1.5
        var sw = ProceduralWindows()
        sw.cellsPerMetre = SIMD2(1 / 2.4, 1 / 3.6)
        sw.litFraction = 0.25
        sw.luminance = 25
        sw.color = warm
        sw.frameFraction = 0.55
        sw.seed = 12
        stone.proceduralWindows = sw
        floodlitStone = scene.add(stone)
    }

    /// An unlit emissive material (crowns, logos, signs), shared by colour and luminance.
    func glow(_ color: SIMD3<Float>, nits: Float) -> MaterialID {
        let q = SIMD3<Int>(Int(color.x * 20), Int(color.y * 20), Int(color.z * 20))
        let key = "\(q.x),\(q.y),\(q.z),\(Int(nits))"
        if let m = emissive[key] { return m }
        let m = scene.add(Material.emissive(name: "city.glow.\(key)", color: color, nits: nits))
        emissive[key] = m
        return m
    }
}

/// Facade geometry: prisms over convex footprints with floor bands of window materials.
enum BuildingKit {
    /// A band of floors: from height y0 to y1 above the base, drawn with `material`.
    typealias Band = (y0: Float, y1: Float, material: MaterialID)

    /// Adds a prism with a convex footprint `poly` (world XZ), base at `baseY`, walls split into bands,
    /// and an optional flat roof at the top of the last band.
    static func prism(_ batch: inout MeshBatch, poly: [SIMD2<Float>], baseY: Float, bands: [Band], roof: MaterialID?,
                      uOffset: Float, vOffset: Float, tint: SIMD3<Float>) {
        guard poly.count >= 3, let top = bands.map(\.y1).max() else { return }
        let c = poly.reduce(SIMD2<Float>.zero, +) / Float(poly.count)
        var perimeter: Float = 0
        let color = ColorMath.packRGBA8(SIMD4(tint, 1))
        for i in 0..<poly.count {
            let a = poly[i], b = poly[(i + 1) % poly.count]
            let e = b - a
            let len = simd_length(e)
            guard len > 0.05 else { continue }
            var n2 = SIMD2<Float>(e.y, -e.x) / len
            if simd_dot(n2, (a + b) * 0.5 - c) < 0 { n2 = -n2 }
            let n = SIMD3<Float>(n2.x, 0, n2.y)
            let t = simd_cross(SIMD3<Float>(0, 1, 0), n)
            // Start of the wall in the direction of t.
            let t2 = SIMD2<Float>(t.x, t.z)
            let start = simd_dot(b - a, t2) > 0 ? a : b
            let mid = (a + b) * 0.5
            for band in bands where band.y1 > band.y0 + 0.01 {
                let h = band.y1 - band.y0
                var g = MeshBuilder.quad(center: SIMD3(mid.x, baseY + band.y0 + h * 0.5, mid.y), u: t, v: SIMD3(0, 1, 0),
                                         halfU: len * 0.5, halfV: h * 0.5, uvOrigin: SIMD2(uOffset + perimeter, vOffset + band.y0))
                _ = start
                for k in g.vertices.indices { g.vertices[k].color = color }
                batch.add(g, band.material)
            }
            perimeter += len + 1.7
        }
        if let roof {
            var g = Shapes.convexPolygon(poly.map { SIMD3($0.x, baseY + top, $0.y) }, normal: SIMD3(0, 1, 0))
            for k in g.vertices.indices { g.vertices[k].color = color }
            batch.add(g, roof)
        }
    }

    /// Rectangle footprint centred at `c`, size (width along the rotated x, depth along the rotated z), rotated by `yaw`.
    static func rect(_ c: SIMD2<Float>, _ size: SIMD2<Float>, yaw: Float) -> [SIMD2<Float>] {
        let ca = cos(yaw), sa = sin(yaw)
        let ax = SIMD2<Float>(ca, sa) * (size.x * 0.5), az = SIMD2<Float>(-sa, ca) * (size.y * 0.5)
        return [c - ax - az, c + ax - az, c + ax + az, c - ax + az]
    }

    static func ngon(_ c: SIMD2<Float>, radius: Float, sides: Int, yaw: Float) -> [SIMD2<Float>] {
        (0..<sides).map { i in
            let a = yaw + Float(i) / Float(sides) * 2 * .pi
            return c + SIMD2(cos(a), sin(a)) * radius
        }
    }

    /// Triangle with clipped corners (Century Plaza Towers).
    static func triangle(_ c: SIMD2<Float>, size: Float, yaw: Float) -> [SIMD2<Float>] {
        var out: [SIMD2<Float>] = []
        for i in 0..<3 {
            let a0 = yaw + Float(i) / 3 * 2 * .pi - 0.22, a1 = yaw + Float(i) / 3 * 2 * .pi + 0.22
            out.append(c + SIMD2(cos(a0), sin(a0)) * size * 0.6)
            out.append(c + SIMD2(cos(a1), sin(a1)) * size * 0.6)
        }
        return out
    }

    /// Floor bands for an office/tower facade of `height` metres with floors of `floorH`:
    /// a lit lobby, then groups of floors that are dim, fully lit or dark, then a plain mechanical top.
    static func towerBands(height: Float, floorH: Float, lobby: MaterialID, dim: MaterialID, lit: MaterialID, dark: MaterialID,
                           plain: MaterialID, hash: (Int) -> Float) -> [Band] {
        var bands: [Band] = []
        let lobbyH = min(height * 0.3, floorH * 1.5)
        bands.append((0, lobbyH, lobby))
        let topPlain = height > 40 ? min(8, height * 0.06) : 0
        var y = lobbyH
        var k = 0
        while y < height - topPlain - 0.5 {
            let floors = 1 + Int(hash(k) * 6)
            let y1 = min(height - topPlain, y + Float(floors) * floorH)
            let r = hash(k + 100)
            let m = r < 0.55 ? dim : (r < 0.7 ? lit : dark)   // most floors dim or empty at night
            bands.append((y, y1, m))
            y = y1
            k += 1
        }
        if topPlain > 0 { bands.append((height - topPlain, height, plain)) }
        return bands
    }
}

/// What the building generator produces.
struct CityBuildingResult {
    var lights = CityLightList()           // beacons on towers
    var emissionOnly: [DistantLight] = []  // window light of geometry, for the emission map
    var triangles = 0
}

enum CityBuildings {
    static let nearRadius: Float = 3200

    static func build(scene: Scene, network: RoadNetwork, mask: CityMask, terrain: TerrainModel, config: StahlConfig) -> CityBuildingResult {
        var result = CityBuildingResult()
        let mats = CityMaterials(scene: scene, era: config.era)
        let seed = config.seed ^ 0xB11D

        // Near low-rise blocks, generated in parallel (one job per block range), merged per x-sector.
        let nearBlocks = network.blocks.enumerated().filter { _, b in
            guard b.domain == RoadNetwork.central else { return false }
            let c = network.domains[b.domain].world((b.lo + b.hi) * 0.5)
            return simd_length(c) < nearRadius + 150 && c.y > 200
        }
        let sectorCount = 3
        let jobs = 24
        var jobBatches = [[MeshBatch]](repeating: [MeshBatch](repeating: MeshBatch(), count: sectorCount), count: jobs)
        var jobEmission = [[DistantLight]](repeating: [], count: jobs)
        jobBatches.withUnsafeMutableBufferPointer { bb in
            jobEmission.withUnsafeMutableBufferPointer { eb in
                DispatchQueue.concurrentPerform(iterations: jobs) { j in
                    var batches = [MeshBatch](repeating: MeshBatch(), count: sectorCount)
                    var em: [DistantLight] = []
                    var i = j
                    while i < nearBlocks.count {
                        let (index, block) = nearBlocks[i]
                        nearBlock(block, index: index, network: network, mask: mask, terrain: terrain, mats: mats, seed: seed,
                                  batches: &batches, emission: &em)
                        i += jobs
                    }
                    bb[j] = batches
                    eb[j] = em
                }
            }
        }
        for s in 0..<sectorCount {
            var merged = MeshBatch()
            for j in 0..<jobs { merged.add(jobBatches[j][s]) }
            result.triangles += merged.triangleCount
            merged.addInstance(to: scene, name: "city.lowrise.\(s)", flags: .default)
        }
        for j in 0..<jobs { result.emissionOnly.append(contentsOf: jobEmission[j]) }

        // Towers and landmarks (ray traced), mid-rise scatter (raster only).
        var towers = MeshBatch()
        var mid = MeshBatch()
        for (ti, t) in CityGeo.towers.enumerated() where config.hasModernSkyline || !t.modern {
            tower(t, index: ti, terrain: terrain, mats: mats, batch: &towers, result: &result)
        }
        landmarks(config: config, terrain: terrain, mats: mats, batch: &towers)
        downtownMidRise(network: network, mask: mask, terrain: terrain, mats: mats, config: config, seed: seed, batch: &mid, result: &result)
        boulevardMidRise(network: network, mask: mask, terrain: terrain, mats: mats, config: config, seed: seed, batch: &mid, result: &result)
        result.triangles += towers.triangleCount + mid.triangleCount
        towers.addInstance(to: scene, name: "city.towers", flags: .default)
        mid.addInstance(to: scene, name: "city.midrise", flags: .rasterOnly)
        return result
    }

    // MARK: Near blocks

    private static func nearBlock(_ block: Block, index: Int, network: RoadNetwork, mask: CityMask, terrain: TerrainModel,
                                  mats: CityMaterials, seed: UInt64, batches: inout [MeshBatch], emission: inout [DistantLight]) {
        let d = network.domains[block.domain]
        func rnd(_ a: Int, _ b: Int) -> Float { Hash.unit(a, b, index, seed: seed) }
        let lo = block.lo, hi = block.hi
        let size = hi - lo
        let sides: [(SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, RoadClass)] = [
            (SIMD2(lo.x, lo.y), SIMD2(lo.x, hi.y), SIMD2(1, 0), block.sides.0),
            (SIMD2(hi.x, lo.y), SIMD2(hi.x, hi.y), SIMD2(-1, 0), block.sides.1),
            (SIMD2(lo.x, lo.y), SIMD2(hi.x, lo.y), SIMD2(0, 1), block.sides.2),
            (SIMD2(lo.x, hi.y), SIMD2(hi.x, hi.y), SIMD2(0, -1), block.sides.3),
        ]
        let longIsU = size.x > size.y
        let centerW = d.world((lo + hi) * 0.5)
        let apartmentsP: Float = centerW.y < 1900 ? 0.55 : 0.35
        var placed = 0
        for (si, (a, b, inward, cls)) in sides.enumerated() {
            let isLong = (longIsU && si >= 2) || (!longIsU && si < 2)
            if !isLong && cls == .residential { continue }
            let along = simd_distance(a, b)
            let dir = simd_normalize(b - a)
            let commercial = cls != .residential
            var s: Float = isLong ? 4 : 12
            var k = 0
            let limit = isLong ? along - 4 : min(along - 12, 40)
            while s < limit {
                let r = rnd(si * 1000 + k, 1)
                var width: Float, depth: Float, height: Float
                let kind: Int   // 0 house, 1 apartment, 2 commercial, 3 office
                if commercial {
                    width = 14 + 36 * rnd(si * 1000 + k, 2)
                    depth = 14 + 14 * rnd(si * 1000 + k, 3)
                    let tall = rnd(si * 1000 + k, 4)
                    kind = tall < 0.12 ? 3 : 2
                    height = kind == 3 ? 14 + 22 * rnd(si * 1000 + k, 5) : 4.5 + 6 * rnd(si * 1000 + k, 5)
                } else if r < apartmentsP {
                    width = 15 + 12 * rnd(si * 1000 + k, 2)
                    depth = 22 + 16 * rnd(si * 1000 + k, 3)
                    kind = 1
                    height = 6.5 + 3 * Float(Int(rnd(si * 1000 + k, 5) * 3))
                } else {
                    width = 10 + 4 * rnd(si * 1000 + k, 2)
                    depth = 12 + 6 * rnd(si * 1000 + k, 3)
                    kind = 0
                    height = rnd(si * 1000 + k, 5) < 0.7 ? 4.2 : 6.8
                }
                width = min(width, limit - s)
                depth = min(depth, (isLong ? (longIsU ? size.y : size.x) : (longIsU ? size.x : size.y)) * 0.5 - 2)
                defer { s += width + (commercial ? 0.5 : 2 + 3 * rnd(si * 1000 + k, 6)); k += 1 }
                guard width > 6, depth > 6 else { continue }
                // Gaps: driveways, parking lots, empty lots.
                if rnd(si * 1000 + k, 7) < (commercial ? 0.15 : 0.07) { continue }
                let setback: Float = commercial ? 1.5 : 6 + 3 * rnd(si * 1000 + k, 8)
                let cl = a + dir * (s + width * 0.5) + inward * (setback + depth * 0.5)
                let cw = d.world(cl)
                guard simd_length(cw) < nearRadius + 200, mask.isFlats(cw), !mask.inVoid(cw),
                      network.domainIndex(at: cw) == block.domain else { continue }
                // Keep clear of the curved named roads (Sunset, San Vicente, Santa Monica diagonal…).
                if nearCurvedRoad(cw, margin: max(width, depth) * 0.6 + 14) { continue }
                let yaw = atan2(d.u.y, d.u.x)
                let along3 = isLong == longIsU ? SIMD2(width, depth) : SIMD2(depth, width)
                let poly = BuildingKit.rect(cw, along3, yaw: yaw)
                let base = terrain.height(cw.x, cw.y) - 0.6
                let h = Hash.unit(index, si * 1000 + k, 99, seed: seed)
                let tint = SIMD3<Float>(0.75 + 0.35 * h, 0.72 + 0.3 * h, 0.68 + 0.3 * Hash.unit(index, k, 98, seed: seed))
                let uo = Hash.unit(index, si * 1000 + k, 97, seed: seed) * 900
                let vo = Float(Int(Hash.unit(index, si * 1000 + k, 96, seed: seed) * 40)) * 3.0
                let sector = cw.x < -900 ? 0 : (cw.x < 900 ? 1 : 2)
                var bands: [BuildingKit.Band]
                var roofM = mats.roof
                switch kind {
                case 0:
                    bands = [(0, height, mats.house(h))]
                    roofM = rnd(si * 1000 + k, 9) < 0.5 ? mats.roofTile : mats.roof
                case 1:
                    bands = [(0, height, mats.apartment(h))]
                case 2:
                    bands = [(0, min(height, 4.5), mats.storefront)]
                    if height > 4.6 { bands.append((4.5, height, rnd(si * 1000 + k, 10) < 0.5 ? mats.office(h).dim : mats.wall)) }
                default:
                    let o = mats.office(h)
                    bands = BuildingKit.towerBands(height: height, floorH: 3.8, lobby: mats.storefront, dim: o.dim, lit: o.lit,
                                                   dark: o.dark, plain: mats.wall, hash: { Hash.unit(index, k * 31 + $0, 95, seed: seed) })
                }
                BuildingKit.prism(&batches[sector], poly: poly, baseY: base, bands: bands, roof: roofM, uOffset: uo, vOffset: vo, tint: tint)
                // Hip roofs on some houses.
                if kind == 0 && roofM == mats.roofTile {
                    hipRoof(&batches[sector], poly: poly, y: base + height, rise: 1.6, material: mats.roofTile, tint: tint)
                }
                // Rooftop units on commercial and apartment roofs.
                if kind >= 1 && rnd(si * 1000 + k, 11) < 0.6 {
                    let u = BuildingKit.rect(cw + SIMD2(rnd(k, 12) - 0.5, rnd(k, 13) - 0.5) * 4, SIMD2(2.5, 1.8), yaw: yaw)
                    BuildingKit.prism(&batches[sector], poly: u, baseY: base + height, bands: [(0, 1.4, mats.wall)], roof: mats.wall,
                                      uOffset: 0, vOffset: 0, tint: SIMD3(0.8, 0.8, 0.8))
                }
                // Window light for the emission map (≈ 30 % of half the lit-window flux escapes upwards).
                let facade = 2 * (width + depth) * height
                // (lit fraction × glazed share of the cell, nits), matching the window materials.
                let (lit, nits): (Float, Float) = kind == 0 ? (0.08 * 0.15, 7) : kind == 1 ? (0.13 * 0.23, 10) : (0.25 * 0.45, 40)
                let flux = 0.3 * 0.5 * Float.pi * nits * facade * lit
                emission.append(DistantLight(position: SIMD3(cw.x, base + height * 0.5, cw.y), color: ColorMath.blackbody(kelvin: 3000),
                                             intensity: flux / 5, size: 1, flickerSeed: 0))
                placed += 1
            }
        }
        _ = placed
    }

    /// Distance check against the curved named roads in the near zone.
    private static let nearCurved: [[SIMD2<Float>]] = CityGeo.curvedRoads
        .filter { ["Sunset Blvd", "San Vicente Blvd", "Santa Monica Blvd", "La Cienega Blvd", "Fountain Ave"].contains($0.name) }
        .map(\.points)

    private static func nearCurvedRoad(_ p: SIMD2<Float>, margin: Float) -> Bool {
        for line in nearCurved {
            for i in 0..<(line.count - 1) {
                let a = line[i], b = line[i + 1], ab = b - a
                let t = simd_clamp(simd_dot(p - a, ab) / max(1e-3, simd_dot(ab, ab)), 0, 1)
                if simd_distance(p, a + ab * t) < margin { return true }
            }
        }
        return false
    }

    private static func hipRoof(_ batch: inout MeshBatch, poly: [SIMD2<Float>], y: Float, rise: Float, material: MaterialID, tint: SIMD3<Float>) {
        guard poly.count == 4 else { return }
        let c = poly.reduce(SIMD2<Float>.zero, +) / 4
        // Ridge along the longer side.
        let e0 = poly[1] - poly[0], e1 = poly[3] - poly[0]
        let ridgeDir = simd_length(e0) > simd_length(e1) ? e0 : e1
        let ridgeHalf = simd_normalize(ridgeDir) * max(0, (max(simd_length(e0), simd_length(e1)) - min(simd_length(e0), simd_length(e1))) * 0.5)
        let r0 = SIMD3(c.x - ridgeHalf.x, y + rise, c.y - ridgeHalf.y), r1 = SIMD3(c.x + ridgeHalf.x, y + rise, c.y + ridgeHalf.y)
        let color = ColorMath.packRGBA8(SIMD4(tint * 0.9, 1))
        for i in 0..<4 {
            let a = SIMD3(poly[i].x, y + 0.02, poly[i].y), b = SIMD3(poly[(i + 1) % 4].x, y + 0.02, poly[(i + 1) % 4].y)
            let mid = (a + b) * 0.5
            // Nearest ridge end(s) for this eave.
            let ra = simd_distance(a, r0) < simd_distance(a, r1) ? r0 : r1
            let rb = simd_distance(b, r0) < simd_distance(b, r1) ? r0 : r1
            var pts = [a, b, rb]
            if simd_distance(ra, rb) > 0.01 { pts.append(ra) }
            let n0 = simd_cross(b - a, rb - a)
            var n = simd_normalize(n0)
            let outward = SIMD3(mid.x - c.x, 0, mid.z - c.y)
            if simd_dot(n, outward) < 0 || n.y < 0 { n = -n }
            if n.y < 0 { n = -n }
            var g = Shapes.convexPolygon(pts, normal: n)
            for k in g.vertices.indices { g.vertices[k].color = color }
            batch.add(g, material)
        }
    }

    // MARK: Towers

    private static func tower(_ t: CityGeo.Tower, index: Int, terrain: TerrainModel, mats: CityMaterials,
                              batch: inout MeshBatch, result: inout CityBuildingResult) {
        let base = terrain.height(t.position.x, t.position.y) - 2
        let seedF = Float(index) * 7.31
        func hash(_ k: Int) -> Float { Hash.unit(index, k, 501) }
        let isGlass = t.modern && t.height > 90
        let lobby = mats.storefront
        let set = isGlass ? mats.tower(hash(6)) : mats.office(hash(6))
        let dim = isGlass ? set.dim : (t.name.contains("Cedars") ? mats.hospital : (t.name.contains("Hotel") || t.name.contains("Hilton") || t.name.contains("condo") ? mats.hotel : set.dim))
        let lit = set.lit
        let dark = set.dark
        let floorH: Float = isGlass ? 4.0 : 3.6
        let stone = t.name.contains("City Hall") || t.name.contains("Sunset Tower") || t.name.contains("Bullocks") || t.name.contains("Taft")
        let tint = SIMD3<Float>(0.85 + 0.25 * hash(1), 0.85 + 0.25 * hash(2), 0.85 + 0.25 * hash(3))
        let uo = hash(4) * 800
        let vo = Float(Int(hash(5) * 30)) * floorH

        // Tiers: (footprint scale, top height fraction).
        var tiers: [(Float, Float)]
        switch t.shape {
        case .box, .cylinder, .triangle: tiers = [(1, 1)]
        case .setback: tiers = [(1, 0.72), (0.8, 0.9), (0.62, 1)]
        case .stepped: tiers = [(1, 0.55), (0.82, 0.75), (0.64, 0.9), (0.45, 1)]
        }
        var y0: Float = 0
        for (ti, (scale, frac)) in tiers.enumerated() {
            let y1 = t.height * frac
            let poly: [SIMD2<Float>]
            switch t.shape {
            case .cylinder: poly = BuildingKit.ngon(t.position, radius: t.footprint.x * 0.5 * scale, sides: 20, yaw: t.yaw)
            case .triangle: poly = BuildingKit.triangle(t.position, size: t.footprint.x * scale, yaw: t.yaw)
            default: poly = BuildingKit.rect(t.position, t.footprint * scale, yaw: t.yaw)
            }
            var bands: [BuildingKit.Band]
            if stone {
                bands = [(y0, y1, mats.floodlitStone)]
            } else {
                let all = BuildingKit.towerBands(height: t.height, floorH: floorH, lobby: lobby, dim: dim, lit: lit, dark: dark,
                                                 plain: mats.wall, hash: { hash(10 + $0) })
                bands = all.compactMap { b in
                    let a = max(b.y0, y0), c = min(b.y1, y1)
                    return c > a + 0.01 ? (a, c, b.material) : nil
                }
            }
            BuildingKit.prism(&batch, poly: poly, baseY: base, bands: bands, roof: ti == tiers.count - 1 ? mats.roof : mats.wall,
                              uOffset: uo + Float(ti) * 137, vOffset: vo, tint: tint)
            y0 = y1
        }
        let topScale = tiers.last!.0
        // Crown lighting: a glowing band just under the roof, slightly proud of the facade.
        if t.crownNits > 0 {
            let poly: [SIMD2<Float>]
            switch t.shape {
            case .cylinder: poly = BuildingKit.ngon(t.position, radius: t.footprint.x * 0.5 * topScale + 0.3, sides: 20, yaw: t.yaw)
            case .triangle: poly = BuildingKit.triangle(t.position, size: t.footprint.x * topScale + 0.6, yaw: t.yaw)
            default: poly = BuildingKit.rect(t.position, t.footprint * topScale + 0.6, yaw: t.yaw)
            }
            let bandH = max(2.5, t.height * 0.025)
            BuildingKit.prism(&batch, poly: poly, baseY: base + t.height - bandH - 1, bands: [(0, bandH, mats.glow(t.crown, nits: t.crownNits))],
                              roof: nil, uOffset: 0, vOffset: 0, tint: SIMD3(1, 1, 1))
            // A logo on two faces of some office towers (red / blue / white signs).
            if t.modern && t.height > 150 && hash(40) < 0.6 {
                let logoColors: [SIMD3<Float>] = [SIMD3(1, 0.1, 0.08), SIMD3(0.2, 0.45, 1), SIMD3(1, 1, 1)]
                let col = logoColors[Int(hash(41) * 3) % 3]
                let w = t.footprint.x * topScale * 0.35
                let fwd = SIMD2<Float>(-sin(t.yaw), cos(t.yaw)), side = SIMD2<Float>(cos(t.yaw), sin(t.yaw))
                for face: Float in [-1, 1] {
                    let c2 = t.position + fwd * (face * (t.footprint.y * topScale * 0.5 + 0.5))
                    let cy = base + t.height - bandH - 8
                    var g = MeshBuilder.quad(center: SIMD3(c2.x, cy, c2.y), u: SIMD3(side.x, 0, side.y) * face, v: SIMD3(0, 1, 0), halfU: w * 0.5, halfV: 2.2)
                    // Make sure it faces outwards.
                    if simd_dot(g.vertices[0].normal, SIMD3(fwd.x, 0, fwd.y) * face) < 0 {
                        g = MeshBuilder.quad(center: SIMD3(c2.x, cy, c2.y), u: SIMD3(side.x, 0, side.y) * -face, v: SIMD3(0, 1, 0), halfU: w * 0.5, halfV: 2.2)
                    }
                    batch.add(g, mats.glow(col, nits: 300))
                }
            }
        }
        // Spire (Wilshire Grand, Capitol Records): a lit mast.
        if t.spire > 0 {
            let p0 = SIMD3(t.position.x, base + t.height, t.position.y)
            let g = Shapes.cylinder(from: p0, to: p0 + SIMD3(0, t.spire, 0), radius: t.name.contains("Capitol") ? 0.4 : 1.2, segments: 8)
            batch.add(g, mats.glow(SIMD3(1, 1, 1), nits: t.name.contains("Capitol") ? 30 : 400))
        }
        // Obstruction lights: steady red L-810 on the roof corners above 45 m, flashing L-864 on the tallest.
        let topY = base + t.height + t.spire + 0.5
        if t.height + t.spire > 45 {
            let corners = BuildingKit.rect(t.position, t.footprint * topScale * 0.9, yaw: t.yaw)
            for (ci, c) in corners.enumerated() where t.height > 90 || ci % 2 == 0 {
                result.lights.add(SIMD3(c.x, base + t.height + 0.8, c.y), SIMD3(1, 0.04, 0.02), 32.5, size: 0.3,
                                  seed: Float(ci) * 0.25 + seedF.truncatingRemainder(dividingBy: 1), .beacon)
            }
            if t.height + t.spire > 150 {
                result.lights.add(SIMD3(t.position.x, topY, t.position.y), SIMD3(1, 0.04, 0.02), 400, size: 0.4, seed: 0.5, .beacon)
            }
        }
        // Window light for the emission map.
        let facade = 2 * (t.footprint.x + t.footprint.y) * t.height
        let flux = 0.3 * 0.5 * Float.pi * 45 * facade * 0.6 * 0.3
        result.emissionOnly.append(DistantLight(position: SIMD3(t.position.x, base + t.height * 0.5, t.position.y),
                                                color: ColorMath.blackbody(kelvin: 4000), intensity: flux / 5, size: 1, flickerSeed: 0))
    }

    // MARK: Landmark volumes

    private static func landmarks(config: StahlConfig, terrain: TerrainModel, mats: CityMaterials, batch: inout MeshBatch) {
        let modern = config.hasModernSkyline
        func ground(_ p: SIMD2<Float>) -> Float { terrain.height(p.x, p.y) - 1 }
        // Beverly Center: a huge windowless box over its parking decks, with signs.
        let bc = SIMD2<Float>(-646, 2847)
        if modern {
            BuildingKit.prism(&batch, poly: BuildingKit.rect(bc, SIMD2(250, 190), yaw: 0), baseY: ground(bc),
                              bands: [(0, 12, mats.storefront), (12, 40, mats.wall)], roof: mats.roof, uOffset: 0, vOffset: 0, tint: SIMD3(0.7, 0.68, 0.64))
            for (i, off) in [SIMD2<Float>(0, -95.6), SIMD2<Float>(125.6, 0)].enumerated() {
                let p = bc + off
                let n = simd_normalize(off)
                let t = SIMD3<Float>(-n.y, 0, n.x) * (i == 0 ? -1 : 1)
                var g = MeshBuilder.quad(center: SIMD3(p.x, ground(bc) + 32, p.y), u: t, v: SIMD3(0, 1, 0), halfU: 24, halfV: 2.5)
                if simd_dot(g.vertices[0].normal, SIMD3(n.x, 0, n.y)) < 0 {
                    g = MeshBuilder.quad(center: SIMD3(p.x, ground(bc) + 32, p.y), u: -t, v: SIMD3(0, 1, 0), halfU: 24, halfV: 2.5)
                }
                batch.add(g, mats.glow(SIMD3(1, 1, 1), nits: 250))
            }
            // Pacific Design Center's Blue Whale: a long blue-glass wedge that glows from inside.
            let pdc = SIMD2<Float>(-1180, 1990)
            BuildingKit.prism(&batch, poly: BuildingKit.rect(pdc, SIMD2(160, 45), yaw: 0.05), baseY: ground(pdc),
                              bands: [(0, 30, mats.glow(SIMD3(0.15, 0.35, 1.0), nits: 8))], roof: mats.roof, uOffset: 0, vOffset: 0, tint: SIMD3(1, 1, 1))
            // SoFi Stadium's translucent canopy, lit from below on event nights (ETFE at ~15 nits).
            let s = CityGeo.sofiStadium
            var poly: [SIMD2<Float>] = []
            for i in 0..<24 { let a = Float(i) / 24 * 2 * .pi; poly.append(s + SIMD2(cos(a) * 150, sin(a) * 125)) }
            var g = Shapes.convexPolygon(poly.map { SIMD3($0.x, ground(s) + 55, $0.y) }, normal: SIMD3(0, 1, 0))
            g.setColor(SIMD4(1, 1, 1, 1))
            batch.add(g, mats.glow(ColorMath.blackbody(kelvin: 5200), nits: 15))
        }
    }

    // MARK: Mid-rise

    /// Downtown's mid-rise blocks (historic core, Bunker Hill, South Park), filling its rotated grid.
    private static func downtownMidRise(network: RoadNetwork, mask: CityMask, terrain: TerrainModel, mats: CityMaterials, config: StahlConfig,
                                        seed: UInt64, batch: inout MeshBatch, result: inout CityBuildingResult) {
        let d = network.domains[RoadNetwork.downtown]
        let towerSpots = CityGeo.towers.filter { config.hasModernSkyline || !$0.modern }.map(\.position)
        for (bi, b) in network.blocks.enumerated() where b.domain == RoadNetwork.downtown {
            let size = b.hi - b.lo
            let n = 2 + Int(Hash.unit(bi, 1, 601, seed: seed) * 4)
            for k in 0..<n {
                let r = SIMD2(Hash.unit(bi, k, 602, seed: seed), Hash.unit(bi, k, 603, seed: seed))
                let fw = SIMD2<Float>(30 + 40 * Hash.unit(bi, k, 604, seed: seed), 30 + 40 * Hash.unit(bi, k, 605, seed: seed))
                let l = b.lo + SIMD2(12, 12) + fw * 0.5 + r * simd_max(SIMD2(0, 0), size - fw - SIMD2(24, 24))
                let w = d.world(l)
                guard mask.isFlats(w) || mask.terrain.hillMask(w.x, w.y) < 0.8 else { continue }
                if towerSpots.contains(where: { simd_distance($0, w) < 60 }) { continue }
                // Height: the 1960 core was capped at 150 ft (46 m) except City Hall.
                let core = simd_distance(w, SIMD2(10700, 5450)) < 900
                var h: Float = config.hasModernSkyline ? (core ? 40 + 100 * pow(Hash.unit(bi, k, 606, seed: seed), 2) : 15 + 45 * Hash.unit(bi, k, 606, seed: seed))
                    : 15 + 31 * Hash.unit(bi, k, 606, seed: seed)
                if !config.hasModernSkyline { h = min(h, 46) }
                let yaw = atan2(d.u.y, d.u.x)
                let poly = BuildingKit.rect(w, fw, yaw: yaw)
                let base = terrain.height(w.x, w.y) - 1
                let old = h < 50 && Hash.unit(bi, k, 607, seed: seed) < 0.5
                let oldBands: [BuildingKit.Band] = [(0, 5, mats.storefront), (5, h, mats.hotel)]
                let o = mats.office(Hash.unit(bi, k, 612, seed: seed))
                let bands = old ? oldBands
                    : BuildingKit.towerBands(height: h, floorH: 3.8, lobby: mats.storefront, dim: o.dim, lit: o.lit,
                                             dark: o.dark, plain: mats.wall, hash: { Hash.unit(bi, k * 50 + $0, 608, seed: seed) })
                let tint = SIMD3<Float>(repeating: 0.8 + 0.3 * Hash.unit(bi, k, 609, seed: seed))
                BuildingKit.prism(&batch, poly: poly, baseY: base, bands: bands, roof: mats.roof,
                                  uOffset: Hash.unit(bi, k, 610, seed: seed) * 700, vOffset: Float(Int(Hash.unit(bi, k, 611, seed: seed) * 20)) * 3.8, tint: tint)
                if h > 60 {
                    let c = poly[2]
                    result.lights.add(SIMD3(c.x, base + h + 0.5, c.y), SIMD3(1, 0.04, 0.02), 32.5, size: 0.3, seed: r.x, .beacon)
                }
                let flux = 0.3 * 0.5 * Float.pi * 40 * (2 * (fw.x + fw.y) * h) * 0.25 * 0.4
                result.emissionOnly.append(DistantLight(position: SIMD3(w.x, base + h * 0.5, w.y), color: ColorMath.blackbody(kelvin: 3800),
                                                        intensity: flux / 5, size: 1, flickerSeed: 0))
            }
        }
    }

    /// Mid-rise scatter along the boulevards beyond the near zone (Wilshire, Sunset, Santa Monica,
    /// Hollywood, Koreatown, Culver City): offices and apartment slabs of 4–25 storeys.
    private static func boulevardMidRise(network: RoadNetwork, mask: CityMask, terrain: TerrainModel, mats: CityMaterials, config: StahlConfig,
                                         seed: UInt64, batch: inout MeshBatch, result: inout CityBuildingResult) {
        for (ri, road) in network.roads.enumerated() where road.isNamed && road.cls == .boulevard {
            var cum: Float = 0
            for i in 0..<(road.points.count - 1) {
                let a = road.points[i], b = road.points[i + 1]
                let len = simd_distance(a, b)
                let dir = (b - a) / max(len, 1e-3)
                var s: Float = 0
                var k = 0
                while s < len {
                    defer { s += 70; k += 1 }
                    let p = a + dir * s
                    let dist = simd_length(p)
                    guard dist > nearRadius, dist < 26_000 else { continue }
                    let (hot, _) = CityStreetLights.hotSpot(p)
                    let wilshire = road.name == "Wilshire Blvd" ? 0.35 : 0
                    let prob = (0.05 + 0.5 * hot + Float(wilshire)) * (config.era == .shulman1960 ? 0.5 : 1)
                    let r = Hash.unit(ri, Int(cum + s), 701, seed: seed)
                    guard r < prob else { continue }
                    let side: Float = Hash.unit(ri, Int(cum + s), 702, seed: seed) < 0.5 ? 1 : -1
                    let fw = SIMD2<Float>(25 + 30 * Hash.unit(ri, k, 703, seed: seed), 20 + 15 * Hash.unit(ri, k, 704, seed: seed))
                    let c = p + SIMD2(-dir.y, dir.x) * (side * (18 + fw.y * 0.5))
                    guard mask.isFlats(c), !mask.inVoid(c) else { continue }
                    if network.domainIndex(at: c) == RoadNetwork.downtown { continue }
                    let maxH: Float = config.era == .shulman1960 ? 46 : 20 + 80 * hot + Float(wilshire) * 60
                    let h = 12 + (maxH - 12) * pow(Hash.unit(ri, k, 705, seed: seed), 1.6)
                    let yaw = atan2(dir.y, dir.x)
                    let poly = BuildingKit.rect(c, fw, yaw: yaw)
                    let base = terrain.height(c.x, c.y) - 1
                    let residential = Hash.unit(ri, k, 706, seed: seed) < 0.4
                    let pick = Hash.unit(ri, k, 710, seed: seed)
                    let slab: [BuildingKit.Band] = [(0, 5, mats.storefront), (5, h, mats.apartment(pick))]
                    let o = mats.office(pick)
                    let bands: [BuildingKit.Band] = residential ? slab
                        : BuildingKit.towerBands(height: h, floorH: 3.8, lobby: mats.storefront, dim: o.dim, lit: o.lit,
                                                 dark: o.dark, plain: mats.wall, hash: { Hash.unit(ri, k * 40 + $0, 707, seed: seed) })
                    let tint = SIMD3<Float>(repeating: 0.75 + 0.35 * Hash.unit(ri, k, 708, seed: seed))
                    BuildingKit.prism(&batch, poly: poly, baseY: base, bands: bands, roof: mats.roof,
                                      uOffset: Hash.unit(ri, k, 709, seed: seed) * 600, vOffset: 0, tint: tint)
                    if h > 60 {
                        result.lights.add(SIMD3(c.x, base + h + 0.5, c.y), SIMD3(1, 0.04, 0.02), 32.5, size: 0.3, seed: r, .beacon)
                    }
                    let flux = 0.3 * 0.5 * Float.pi * 35 * (2 * (fw.x + fw.y) * h) * 0.25 * 0.4
                    result.emissionOnly.append(DistantLight(position: SIMD3(c.x, base + h * 0.5, c.y), color: ColorMath.blackbody(kelvin: 3600),
                                                            intensity: flux / 5, size: 1, flickerSeed: 0))
                }
                cum += len
            }
        }
    }
}
