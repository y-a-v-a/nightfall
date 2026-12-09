import DemoKit
import Foundation
import Nightfall
import simd

/// The Hollywood Hills around the house (0–1.5 km, hillside only): the hill
/// streets with retaining walls, neighbouring houses as simple lit volumes
/// (many on posts over the slope, some with decks and lit pools), street lamps,
/// a few cars, and the chaparral, pines and palms. Merged by material into a
/// handful of meshes; all of it is in the ray-tracing scene.
///
/// Photometric assumptions (intensity seen from the terrace, i.e. 60–80° from nadir,
/// where cobra-head street lights throw most of their light along the street):
///   - LED residential street light, ~4,000–6,000 lm: ~900 cd toward the viewer.
///   - 100 W HPS (9,500 lm, sodium era): ~1,200 cd. 1960: 2,500 lm incandescent
///     (~250 cd) or 175 W mercury (7,000 lm, ~700 cd).
///   - Porch / garden light, 60 W-equivalent (800 lm) in a lantern: ~60 cd.
///   - Lit window seen from outside: 3–15 nits typical, a few up to ~25. A living
///     room lit to 50–100 lux with walls of reflectance ~0.5 is 8–16 nits; seen
///     through glass, from an angle, past furniture and curtains, less. The
///     materials give the mean (6–10 nits); nf_procedural_windows spreads each
///     window over 0.2–2x and gives it its own bulb colour and curtains.
///   - Headlight low beam: ~1,000 lm per lamp, but the hot spot points down the road;
///     seen obliquely from above ~150–400 cd. Tail light ~10–25 cd (red).
///   - Lit pool: ~10 nits turquoise (two 300 W pool lamps under ~30 m² of water).
enum Neighbourhood {
    struct Materials {
        let asphalt: MaterialID
        let concrete: MaterialID
        let stucco: MaterialID
        let windows: [MaterialID]
        let roofGravel: MaterialID
        let roofTile: MaterialID
        let deck: MaterialID
        let pool: MaterialID
        let metal: MaterialID
        let lampLens: MaterialID

        init(scene: Scene, era: LightingEra) {
            asphalt = scene.add(Material(name: "hills.asphalt", baseColor: SIMD3(0.055, 0.055, 0.058), roughness: 0.85))
            concrete = scene.add(Material(name: "hills.concrete", baseColor: SIMD3(0.36, 0.35, 0.33), roughness: 0.9))
            stucco = scene.add(Material(name: "hills.stucco", baseColor: SIMD3(1, 1, 1), roughness: 0.85))
            func windowMaterial(_ name: String, kelvin: Float, nits: Float, lit: Float, seed: Float) -> MaterialID {
                var m = Material(name: name, baseColor: SIMD3(1, 1, 1), roughness: 0.8)
                var w = ProceduralWindows()
                w.cellsPerMetre = SIMD2(1 / 2.6, 1 / 3.1)   // 2.6 m bays, 3.1 m storeys
                w.frameFraction = 0.28
                w.litFraction = lit
                w.luminance = nits
                w.color = ColorMath.blackbody(kelvin: kelvin)
                w.seed = seed
                m.proceduralWindows = w
                return scene.add(m)
            }
            windows = [
                windowMaterial("hills.windows.warm", kelvin: 2700, nits: 8, lit: 0.34, seed: 11),
                windowMaterial("hills.windows.soft", kelvin: 3000, nits: 10, lit: 0.22, seed: 23),
                windowMaterial("hills.windows.cool", kelvin: era == .shulman1960 ? 3200 : 3600, nits: 6, lit: 0.12, seed: 37),
            ]
            roofGravel = scene.add(Material(name: "hills.roof.gravel", baseColor: SIMD3(0.20, 0.19, 0.18), roughness: 0.95))
            roofTile = scene.add(Material(name: "hills.roof.tile", baseColor: SIMD3(0.20, 0.075, 0.045), roughness: 0.8))
            deck = scene.add(Material(name: "hills.deck", baseColor: SIMD3(0.16, 0.12, 0.09), roughness: 0.8))
            pool = scene.add(Material.emissive(name: "hills.pool", color: SIMD3(0.25, 0.85, 1.0), nits: 10))
            metal = scene.add(Material(name: "hills.metal", baseColor: SIMD3(0.12, 0.12, 0.12), metallic: 1, roughness: 0.5))
            lampLens = scene.add(Material.emissive(name: "hills.lamp.lens", color: Neighbourhood.lampColor(era, 0.5), nits: 25_000))
        }
    }

    /// Street-lamp colour for an era; `pick` in [0, 1) chooses within the era's mix.
    static func lampColor(_ era: LightingEra, _ pick: Float) -> SIMD3<Float> {
        switch era {
        case .led: return pick < 0.8 ? Photometry.led4000 : (pick < 0.93 ? Photometry.warm3000 : Photometry.sodium)
        case .sodium: return pick < 0.92 ? Photometry.sodium : Photometry.mercury
        case .shulman1960: return pick < 0.6 ? Photometry.incandescent2700 : Photometry.mercury
        }
    }

    static func lampIntensity(_ era: LightingEra, _ pick: Float) -> Float {
        switch era {
        case .led: return 900
        case .sodium: return pick < 0.92 ? 1200 : 700
        case .shulman1960: return pick < 0.6 ? 250 : 700
        }
    }

    /// Output batches, by region (so culling can drop what is behind the camera).
    struct Batches {
        var inner = MeshBatch()     // within 450 m of the house
        var west = MeshBatch()
        var east = MeshBatch()
        static let innerRadius: Float = 450

        mutating func add(_ g: MeshGeometry, _ m: MaterialID, at p: SIMD2<Float>) {
            if simd_length(p) < Self.innerRadius { inner.add(g, m) } else if p.x < 0 { west.add(g, m) } else { east.add(g, m) }
        }
    }

    struct HouseFootprint {
        var center: SIMD2<Float>
        var radius: Float
    }

    static func build(scene: Scene, config: StahlConfig, terrain: TerrainModel, roads: [HillRoad], index: RoadIndex,
                      rng: ContentRNG) -> TerrainResult {
        let m = Materials(scene: scene, era: config.era)
        let veg = Vegetation.Materials(scene: scene)
        var out = Batches()
        var result = TerrainResult()
        func ground(_ x: Float, _ z: Float) -> Float { index.adjust(x, z, terrain.height(x, z)) }

        // Roads, retaining walls, lamps, cars.
        var roadRNG = rng.fork("roads")
        for road in roads {
            addRoad(road, terrain: terrain, materials: m, rng: &roadRNG, out: &out, lights: &result.distantLights, era: config.era)
        }

        // Houses along the streets.
        var houses: [HouseFootprint] = []
        var houseRNG = rng.fork("houses")
        let houseDensity: Float = config.era == .shulman1960 ? 0.5 : 0.8
        for road in roads where road.name != "woods-drive" {
            placeHouses(along: road, terrain: terrain, index: index, ground: ground, density: houseDensity, materials: m, veg: veg,
                        rng: &houseRNG, houses: &houses, out: &out, result: &result, era: config.era)
        }
        // The real neighbours on Woods Drive: two houses east and west of the Stahl House along the street.
        for (c, yaw) in [(SIMD2<Float>(-52, -26), Float(0.25)), (SIMD2<Float>(46, -30), Float(-0.45)), (SIMD2<Float>(78, -62), Float(-0.9))] {
            let h = ground(c.x, c.y)
            addHouseVolume(center: c, yaw: yaw, size: SIMD2(15, 11), floorY: h + 0.2, storeys: 1, downhill: false,
                           terrain: terrain, ground: ground, materials: m, veg: veg, rng: &houseRNG, out: &out, result: &result, era: config.era)
            houses.append(HouseFootprint(center: c, radius: 10))
        }

        // Vegetation.
        var vegRNG = rng.fork("vegetation")
        scatterVegetation(terrain: terrain, index: index, ground: ground, houses: houses, veg: veg, rng: &vegRNG, out: &out)
        addForegroundTrees(ground: ground, veg: veg, rng: &vegRNG, out: &out)

        // Rasterised only (2.5 M triangles): rays see the coarse ground proxy
        // (TerrainBuilder.buildRayTracingProxy) where the hillside is.
        out.inner.addInstance(to: scene, name: "hills.inner", flags: .rasterOnly)
        out.west.addInstance(to: scene, name: "hills.west", flags: .rasterOnly)
        out.east.addInstance(to: scene, name: "hills.east", flags: .rasterOnly)
        contentLog("hills: \(roads.count) streets (\(Int(roads.reduce(0) { $0 + $1.length })) m), \(houses.count) houses, \(result.distantLights.count) lights, \((out.inner.triangleCount + out.west.triangleCount + out.east.triangleCount) / 1000)k triangles")
        return result
    }

    // MARK: Roads

    static func addRoad(_ road: HillRoad, terrain: TerrainModel, materials m: Materials, rng: inout ContentRNG,
                        out: inout Batches, lights: inout [DistantLight], era: LightingEra) {
        let pts = road.points
        guard pts.count >= 2 else { return }
        let hw = road.width / 2
        // Surface ribbon with explicit heights, split into ~60 m chunks for region assignment.
        var chunkStart = 0
        while chunkStart < pts.count - 1 {
            let chunkEnd = min(pts.count - 1, chunkStart + 8)
            var g = MeshGeometry()
            var dist: Float = 0
            for i in chunkStart...chunkEnd {
                let p = pts[i]
                let d2 = simd_normalize(SIMD2(pts[min(pts.count - 1, i + 1)].x - pts[max(0, i - 1)].x,
                                              pts[min(pts.count - 1, i + 1)].z - pts[max(0, i - 1)].z))
                let side = SIMD3<Float>(-d2.y, 0, d2.x)
                if i > chunkStart { dist += simd_distance(pts[i], pts[i - 1]) }
                for k in [Float(-1), 1] {
                    g.vertices.append(Vertex(position: p + side * (hw * k), normal: SIMD3(0, 1, 0),
                                             tangent: SIMD4(d2.x, 0, d2.y, 1), uv0: SIMD2((k + 1) * hw, dist)))
                }
            }
            for i in 0..<UInt32(chunkEnd - chunkStart) {
                let a = i * 2
                g.indices += [a, a + 2, a + 3, a, a + 3, a + 1]
            }
            Shapes.fixWindingUp(&g)
            let mid = pts[(chunkStart + chunkEnd) / 2]
            out.add(g, m.asphalt, at: SIMD2(mid.x, mid.z))
            chunkStart = chunkEnd
        }

        // Retaining walls where the shelf is cut deep into the slope (uphill edge), and a low
        // concrete curb on the downhill edge where the road sits on fill.
        let wallChance = Hash.unit(Int(pts[0].x), Int(pts[0].z), 3)
        for i in 0..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            let d = simd_normalize(SIMD2(b.x - a.x, b.z - a.z))
            let side = SIMD2<Float>(-d.y, d.x)
            for k in [Float(-1), 1] {
                let ea = SIMD2(a.x, a.z) + side * (hw + 0.35) * k
                let eb = SIMD2(b.x, b.z) + side * (hw + 0.35) * k
                let natural = terrain.height((ea.x + eb.x) / 2 + side.x * k * 3, (ea.y + eb.y) / 2 + side.y * k * 3)
                let cut = natural - a.y
                if cut > 1.6 && wallChance < 0.75 {
                    let top = min(cut, 4.0) + 0.3
                    out.add(wallSegment(ea, eb, y0: a.y - 0.3, y1: a.y + top, thickness: 0.3), m.concrete, at: ea)
                } else if cut < -1.5 {
                    out.add(wallSegment(ea, eb, y0: a.y - 0.6, y1: a.y + 0.25, thickness: 0.2), m.concrete, at: ea)
                }
            }
        }

        // Street lamps.
        if road.lit {
            var along: Float = rng.range(0, 30)
            var side: Float = 1
            var acc: Float = 0
            for i in 0..<(pts.count - 1) {
                let a = pts[i], b = pts[i + 1]
                let seg = simd_distance(a, b)
                while along < acc + seg {
                    let t = (along - acc) / seg
                    let p = a + (b - a) * t
                    let d = simd_normalize(SIMD2(b.x - a.x, b.z - a.z))
                    let n = SIMD3<Float>(-d.y, 0, d.x) * side
                    let pick = rng.unit()
                    let base = p + n * (hw + 0.4)
                    let head = base + SIMD3(0, 7.5, 0) - n * 1.4
                    lights.append(DistantLight(position: head, color: lampColor(era, pick), intensity: lampIntensity(era, pick),
                                               size: 0.25, flickerSeed: rng.unit()))
                    if simd_length(SIMD2(p.x, p.z)) < 600 {
                        out.add(Shapes.cylinder(from: base, to: base + SIMD3(0, 7.7, 0), radius: 0.08, segments: 6), m.metal, at: SIMD2(p.x, p.z))
                        out.add(Shapes.cylinder(from: base + SIMD3(0, 7.6, 0), to: head + SIMD3(0, 0.1, 0), radius: 0.04, segments: 5, capped: false), m.metal, at: SIMD2(p.x, p.z))
                        let lens = MeshBuilder.box(size: SIMD3(0.55, 0.12, 0.25), center: head)
                        out.add(lens, m.lampLens, at: SIMD2(p.x, p.z))
                    }
                    along += rng.range(42, 60)
                    side = -side
                }
                acc += seg
            }
        }

        // A few cars (headlights toward one end, tail lights toward the other), ~1 per 300 m.
        let length = road.length
        let spacing: Float = road.busy ? 70 : 300
        let cars = Int(length / spacing) + (rng.chance((length.truncatingRemainder(dividingBy: spacing)) / spacing) ? 1 : 0)
        for _ in 0..<cars {
            let s = rng.range(0, length)
            guard let (p, d) = pointAlong(pts, s) else { continue }
            let forward = rng.chance(0.5)
            let dir = forward ? d : -d
            let right = SIMD3<Float>(-dir.z, 0, dir.x)
            let laneCentre = p + right * 1.4 + SIMD3(0, 0.7, 0)
            let headlights = rng.chance(0.5)
            let lateral = right * 0.7
            let colour = headlights ? SIMD3<Float>(1, 0.95, 0.88) : SIMD3<Float>(1, 0.03, 0.01)
            let intensity: Float = headlights ? rng.range(150, 400) : rng.range(10, 25)
            let front = laneCentre + dir * (headlights ? 2.2 : -2.2)
            for k in [Float(-1), 1] {
                lights.append(DistantLight(position: front + lateral * k, color: colour, intensity: intensity, size: 0.1, flickerSeed: rng.unit()))
            }
        }
    }

    static func pointAlong(_ pts: [SIMD3<Float>], _ s: Float) -> (SIMD3<Float>, SIMD3<Float>)? {
        var acc: Float = 0
        for i in 0..<(pts.count - 1) {
            let seg = simd_distance(pts[i], pts[i + 1])
            if acc + seg >= s && seg > 1e-4 {
                let t = (s - acc) / seg
                return (pts[i] + (pts[i + 1] - pts[i]) * t, simd_normalize(pts[i + 1] - pts[i]))
            }
            acc += seg
        }
        return nil
    }

    /// A vertical wall slab between two ground points.
    static func wallSegment(_ a: SIMD2<Float>, _ b: SIMD2<Float>, y0: Float, y1: Float, thickness: Float) -> MeshGeometry {
        let pa = SIMD3(a.x, (y0 + y1) / 2, a.y), pb = SIMD3(b.x, (y0 + y1) / 2, b.y)
        let len = simd_distance(a, b) + 0.05
        let yaw = atan2(-(b.y - a.y), b.x - a.x)
        return Shapes.orientedBox(size: SIMD3(len, y1 - y0, thickness), center: (pa + pb) / 2, yaw: yaw)
    }

    // MARK: Houses

    static func placeHouses(along road: HillRoad, terrain: TerrainModel, index: RoadIndex, ground: (Float, Float) -> Float,
                            density: Float, materials m: Materials, veg: Vegetation.Materials, rng: inout ContentRNG,
                            houses: inout [HouseFootprint], out: inout Batches, result: inout TerrainResult, era: LightingEra) {
        let pts = road.points
        let length = road.length
        var s: Float = rng.range(5, 25)
        let hw = road.width / 2
        while s < length - 10 {
            defer { s += rng.range(22, 38) }
            guard let (p, d3) = pointAlong(pts, s) else { continue }
            let d = simd_normalize(SIMD2(d3.x, d3.z))
            for side in [Float(-1), 1] {
                guard rng.chance(density * 0.85) else { continue }
                let n = SIMD2<Float>(-d.y, d.x) * side
                let width = rng.range(10, 16), depth = rng.range(8, 12)
                let setback = rng.range(2.5, 7)
                let c = SIMD2(p.x, p.z) + n * (hw + setback + depth / 2)
                let r = max(width, depth) * 0.6
                // Inside the hillside zone, clear of the site, roads and other houses.
                guard simd_length(c) < HillRoads.zoneRadius - 20,
                      simd_distance(c, HillRoads.siteCenter) > 45,
                      terrain.hillMask(c.x, c.y) > 0.55 else { continue }
                if let near = index.nearest(c.x, c.y), near.edgeDistance < depth / 2 + 0.5 { continue }
                if houses.contains(where: { simd_distance($0.center, c) < $0.radius + r + 2 }) { continue }
                let natural = terrain.height(c.x, c.y)
                let downhill = natural < p.y - 1
                let storeys = rng.chance(0.35) ? 2 : 1
                let floorY: Float = downhill ? p.y + 0.3 - Float(storeys - 1) * 3.1 : max(ground(c.x, c.y), p.y - 0.5) + 0.2
                let yaw = atan2(-n.y, n.x) + .pi / 2
                // Too steep to build: the floor would stand more than 12 m above the slope.
                let lowest = [SIMD2<Float>(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)].map { k in
                    ground(c.x + k.x * max(width, depth) / 2, c.y + k.y * max(width, depth) / 2)
                }.min() ?? floorY
                if floorY - lowest > 12 { continue }
                addHouseVolume(center: c, yaw: yaw, size: SIMD2(width, depth), floorY: floorY, storeys: storeys, downhill: downhill,
                               terrain: terrain, ground: ground, materials: m, veg: veg, rng: &rng, out: &out, result: &result, era: era,
                               downhillDirection: downhill ? n : -n)
                houses.append(HouseFootprint(center: c, radius: r))
            }
        }
    }

    /// One house: a box (or two) with procedural windows, foundation down to the ground,
    /// posts and a deck on the downhill side when it overhangs the slope, a roof, maybe a lit pool,
    /// a porch light and a garden tree.
    static func addHouseVolume(center c: SIMD2<Float>, yaw: Float, size: SIMD2<Float>, floorY: Float, storeys: Int, downhill: Bool,
                               terrain: TerrainModel, ground: (Float, Float) -> Float, materials m: Materials, veg: Vegetation.Materials,
                               rng: inout ContentRNG, out: inout Batches, result: inout TerrainResult, era: LightingEra,
                               downhillDirection: SIMD2<Float>? = nil) {
        let rot = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
        let ax = rot.act(SIMD3(1, 0, 0)), az = rot.act(SIMD3(0, 0, 1))
        let hx = size.x / 2, hz = size.y / 2
        // Lowest ground under the footprint.
        var gmin = Float.infinity
        for (u, v) in [(-1, -1), (1, -1), (1, 1), (-1, 1), (0, 0)] as [(Float, Float)] {
            let q = SIMD3(c.x, 0, c.y) + ax * (u * hx) + az * (v * hz)
            gmin = min(gmin, ground(q.x, q.z))
        }
        let height = Float(storeys) * 3.1
        let top = floorY + height
        let tint = rng.pick([SIMD3<Float>(0.72, 0.70, 0.66), SIMD3(0.62, 0.57, 0.48), SIMD3(0.50, 0.50, 0.50),
                             SIMD3(0.78, 0.76, 0.72), SIMD3(0.45, 0.40, 0.34)])
        let windowMat = rng.pick(m.windows)
        let uOffset = rng.range(0, 400)
        let world = SIMD3(c.x, 0, c.y)
        let key = c

        // Walls with windows: four quads with uvs (u along the wall, v up from the floor).
        var walls = MeshGeometry()
        let corners: [SIMD3<Float>] = [ax * -hx + az * -hz, ax * hx + az * -hz, ax * hx + az * hz, ax * -hx + az * hz]
        var u0 = uOffset
        for i in 0..<4 {
            let a = world + corners[i], b = world + corners[(i + 1) % 4]
            let len = simd_distance(a, b)
            let along = (b - a) / len
            let n = simd_normalize(simd_cross(along, SIMD3(0, 1, 0)))   // outward for this (clockwise from above) order
            let base = UInt32(walls.vertices.count)
            for (p, uv) in [(a + SIMD3(0, floorY, 0), SIMD2(u0, 0)), (b + SIMD3(0, floorY, 0), SIMD2(u0 + len, 0)),
                            (b + SIMD3(0, top, 0), SIMD2(u0 + len, height)), (a + SIMD3(0, top, 0), SIMD2(u0, height))] {
                walls.vertices.append(Vertex(position: p, normal: n, tangent: SIMD4(along, 1), uv0: uv,
                                             color: ColorMath.packRGBA8(SIMD4(tint, 1))))
            }
            walls.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
            u0 += len + 1.3
        }
        fixOutward(&walls, center: world + SIMD3(0, (floorY + top) / 2, 0))
        out.add(walls, windowMat, at: key)

        // Foundation / undercroft below the floor down to the ground.
        if gmin < floorY - 0.05 {
            let overhang = downhill && (floorY - gmin) > 2.5
            if overhang, let dd = downhillDirection {
                // Box set back from the downhill side, posts at the overhanging corners.
                let back = SIMD3(dd.x, 0, dd.y) * -1
                let inset = size.y * 0.45
                let fc = world + back * (inset / 2)
                var f = Shapes.orientedBox(size: SIMD3(size.x * 0.9, floorY - gmin + 0.4, size.y - inset),
                                           center: fc + SIMD3(0, (floorY + gmin - 0.4) / 2, 0), yaw: yaw)
                f.setColor(SIMD4(tint * 0.8, 1))
                out.add(f, m.stucco, at: key)
                for u in [Float(-0.9), 0, 0.9] {
                    let q = world + ax * (u * hx) + SIMD3(dd.x, 0, dd.y) * (hz - 0.3)
                    let gy = ground(q.x, q.z)
                    out.add(Shapes.box(SIMD3(q.x - 0.12, gy - 0.3, q.z - 0.12), SIMD3(q.x + 0.12, floorY, q.z + 0.12)), m.metal, at: key)
                }
                // Deck off the downhill side at floor level with a thin rail.
                if rng.chance(0.6) {
                    let dc = world + SIMD3(dd.x, 0, dd.y) * (hz + 1.4)
                    out.add(Shapes.orientedBox(size: SIMD3(size.x * 0.8, 0.18, 2.8), center: dc + SIMD3(0, floorY - 0.09, 0), yaw: yaw), m.deck, at: key)
                    out.add(Shapes.orientedBox(size: SIMD3(size.x * 0.8, 0.05, 0.05),
                                               center: dc + SIMD3(dd.x, 0, dd.y) * 1.38 + SIMD3(0, floorY + 1.05, 0), yaw: yaw), m.metal, at: key)
                    for u in [Float(-0.8), 0.8] {
                        let q = dc + ax * (u * hx * 0.8) + SIMD3(dd.x, 0, dd.y) * 1.2
                        let gy = ground(q.x, q.z)
                        out.add(Shapes.box(SIMD3(q.x - 0.08, gy - 0.3, q.z - 0.08), SIMD3(q.x + 0.08, floorY - 0.18, q.z + 0.08)), m.metal, at: key)
                    }
                }
            } else {
                var f = Shapes.orientedBox(size: SIMD3(size.x, floorY - gmin + 0.5, size.y),
                                           center: world + SIMD3(0, (floorY + gmin - 0.5) / 2, 0), yaw: yaw)
                f.setColor(SIMD4(tint * 0.85, 1))
                out.add(f, m.stucco, at: key)
            }
        }

        // Roof: flat with a gravel cap and slight overhang, or a low hipped tile roof.
        if rng.chance(0.62) {
            var r = Shapes.orientedBox(size: SIMD3(size.x + 0.8, 0.3, size.y + 0.8), center: world + SIMD3(0, top + 0.15, 0), yaw: yaw)
            r.setColor(SIMD4(tint, 1))
            out.add(r, m.stucco, at: key)
            out.add(Shapes.orientedBox(size: SIMD3(size.x + 0.4, 0.04, size.y + 0.4), center: world + SIMD3(0, top + 0.32, 0), yaw: yaw), m.roofGravel, at: key)
        } else {
            out.add(hipRoof(center: world + SIMD3(0, top, 0), ax: ax, az: az, hx: hx + 0.6, hz: hz + 0.6, rise: min(hx, hz) * 0.45), m.roofTile, at: key)
        }

        // A lit pool beside some downhill houses.
        if downhill, let dd = downhillDirection, rng.chance(0.18) {
            let pc = world + ax * (hx + 4.5) * (rng.chance(0.5) ? 1 : -1) + SIMD3(dd.x, 0, dd.y) * 1.5
            let gy = ground(pc.x, pc.z)
            let deckY = max(gy, floorY - 3.1) + 0.0
            var slab = Shapes.orientedBox(size: SIMD3(9, deckY - gy + 1.0, 6), center: pc + SIMD3(0, (deckY + gy - 1.0) / 2, 0), yaw: yaw)
            slab.setColor(SIMD4(SIMD3(repeating: 0.55), 1))
            out.add(slab, m.stucco, at: key)
            let water = MeshBuilder.quad(center: pc + SIMD3(0, deckY + 0.01, 0), u: ax, v: -az, halfU: 3.6, halfV: 1.9)
            out.add(water, m.pool, at: key)
            // The pool's upward glow for the emission map: ~10 nits over ~27 m².
            result.emissionOnlyLights.append(DistantLight(position: pc + SIMD3(0, deckY, 0), color: SIMD3(0.25, 0.85, 1.0), intensity: 270, size: 3))
        }

        // Porch / garden light.
        if rng.chance(0.5) {
            let side: Float = rng.chance(0.5) ? 1 : -1
            let pp = world + az * (hz + 0.3) * side + ax * rng.range(-hx, hx) + SIMD3(0, floorY + 2.2, 0)
            result.distantLights.append(DistantLight(position: pp, color: era == .led && rng.chance(0.3) ? Photometry.warm3000 : Photometry.incandescent2700,
                                                     intensity: rng.range(35, 80), size: 0.12, flickerSeed: rng.unit()))
        }
        // The lit windows' total, for the emission map: ~8 nits over ~12 % of the facade area
        // (a quarter of the windows lit, glass about half of each cell).
        let facade = 2 * (size.x + size.y) * height
        result.emissionOnlyLights.append(DistantLight(position: world + SIMD3(0, floorY + 1.5, 0), color: Photometry.incandescent2700,
                                                      intensity: 8 * facade * 0.25 * 0.5, size: 5))

        // A garden tree.
        if rng.chance(0.7) {
            let kind: Vegetation.Kind = rng.pick([.palm, .palm, .pine, .cypress, .eucalyptus])
            let tp = world + ax * (hx + rng.range(1.5, 4)) * (rng.chance(0.5) ? 1 : -1) + az * rng.range(-hz, hz)
            let gy = ground(tp.x, tp.z)
            let h: Float = kind == .palm ? rng.range(14, 24) : (kind == .cypress ? rng.range(8, 13) : rng.range(8, 15))
            var batch = MeshBatch()
            Vegetation.tree(kind, at: SIMD3(tp.x, gy - 0.2, tp.z), height: h, rng: &rng, into: &batch, materials: veg,
                            detail: simd_length(c) < 400)
            for mat in batch.order { out.add(batch.parts[mat]!, mat, at: key) }
        }
    }

    /// Flips faces whose normal points towards `center` (for hand-built boxes).
    static func fixOutward(_ g: inout MeshGeometry, center: SIMD3<Float>) {
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let p0 = g.vertices[Int(g.indices[t])].position
            let p1 = g.vertices[Int(g.indices[t + 1])].position
            let p2 = g.vertices[Int(g.indices[t + 2])].position
            let n = simd_cross(p1 - p0, p2 - p0)
            if simd_dot(n, (p0 + p1 + p2) / 3 - center) < 0 { g.indices.swapAt(t + 1, t + 2) }
        }
        for i in g.vertices.indices {
            let v = g.vertices[i]
            let toV = v.position - center
            if simd_dot(v.normal, SIMD3(toV.x, 0, toV.z)) < 0 { g.vertices[i].normal = -v.normal }
        }
    }

    /// A hipped roof: four sloping faces up to a ridge along the longer axis.
    static func hipRoof(center: SIMD3<Float>, ax: SIMD3<Float>, az: SIMD3<Float>, hx: Float, hz: Float, rise: Float) -> MeshGeometry {
        let longX = hx >= hz
        let ridgeHalf = longX ? hx - hz : hz - hx
        let r0 = center + (longX ? ax : az) * -ridgeHalf + SIMD3(0, rise, 0)
        let r1 = center + (longX ? ax : az) * ridgeHalf + SIMD3(0, rise, 0)
        let c0 = center + ax * -hx + az * -hz, c1 = center + ax * hx + az * -hz
        let c2 = center + ax * hx + az * hz, c3 = center + ax * -hx + az * hz
        var g = MeshGeometry()
        func face(_ pts: [SIMD3<Float>]) {
            let n = simd_normalize(simd_cross(pts[1] - pts[0], pts[2] - pts[0]))
            g.append(Shapes.convexPolygon(pts, normal: n.y < 0 ? -n : n))
        }
        if longX {
            face([c0, c1, r1, r0]); face([c2, c3, r0, r1]); face([c1, c2, r1]); face([c3, c0, r0])
        } else {
            face([c1, c2, r1, r0]); face([c3, c0, r0, r1]); face([c0, c1, r0]); face([c2, c3, r1])
        }
        // Underside (eaves seen from below).
        g.append(Shapes.convexPolygon([c0, c1, c2, c3], normal: SIMD3(0, -1, 0)))
        return g
    }

    // MARK: Vegetation

    static func scatterVegetation(terrain: TerrainModel, index: RoadIndex, ground: (Float, Float) -> Float,
                                  houses: [HouseFootprint], veg: Vegetation.Materials, rng: inout ContentRNG, out: inout Batches) {
        // House lookup grid.
        var houseGrid: [Int: [Int]] = [:]
        let hc: Float = 40
        func hkey(_ x: Float, _ z: Float) -> Int { Int(floor(z / hc) + 1000) * 4001 + Int(floor(x / hc) + 1000) }
        for (k, h) in houses.enumerated() { houseGrid[hkey(h.center.x, h.center.y), default: []].append(k) }
        func nearHouse(_ p: SIMD2<Float>) -> Bool {
            for dz in -1...1 {
                for dx in -1...1 {
                    for k in houseGrid[hkey(p.x + Float(dx) * hc, p.y + Float(dz) * hc)] ?? [] where simd_distance(houses[k].center, p) < houses[k].radius + 1 { return true }
                }
            }
            return false
        }
        let padLo = TerrainModel.padMin - 1.5, padHi = TerrainModel.padMax + 1.5
        // Rings of decreasing density: (inner radius, outer radius, cell size).
        let rings: [(Float, Float, Float)] = [(0, 140, 4.0), (140, 500, 7), (500, 1500, 15)]
        for (r0, r1, cell) in rings {
            let n = Int(ceil(r1 / cell))
            for j in -n...n {
                for i in -n...n {
                    let base = SIMD2(Float(i), Float(j)) * cell
                    let p = base + SIMD2(Hash.unit(i, j, Int(cell)), Hash.unit(j, i, Int(cell) + 7)) * cell
                    let r = simd_length(p)
                    guard r >= r0, r < r1 else { continue }
                    if p.x > padLo.x && p.x < padHi.x && p.y > padLo.y && p.y < padHi.y { continue }
                    guard terrain.hillMask(p.x, p.y) > 0.5 else { continue }
                    let patch = Noise.fbm(p.x / 70, p.y / 70, octaves: 3, seed: 51) * 0.5 + 0.5
                    let roll = Hash.unit(i, j, Int(cell) + 13)
                    let density: Float = r < 140 ? 0.66 : (r < 500 ? 0.5 : 0.34)
                    guard roll < density * (0.45 + 0.9 * patch) else { continue }
                    if let road = index.nearest(p.x, p.y), road.edgeDistance < 1.2 { continue }
                    if nearHouse(p) { continue }
                    let nrm = terrain.normal(p.x, p.y, step: 2)
                    guard nrm.y > 0.4 else { continue }           // bare rock only on the steepest faces
                    let y = ground(p.x, p.y) - 0.15
                    let pos = SIMD3(p.x, y, p.y)
                    var b = MeshBatch()
                    let treeRoll = Hash.unit(i, j, Int(cell) + 29)
                    if r > 500 {
                        // Distant: canopy masses (live oak / sycamore in the canyons, pine on the spurs).
                        let size = rng.range(4, 8)
                        b.add(Vegetation.blob(center: pos + SIMD3(0, size * 0.5, 0), radius: size, squash: 0.7, roughness: 0.4,
                                              seed: UInt32(truncatingIfNeeded: rng.next())), patch > 0.55 ? veg.foliage : veg.foliageDry)
                    } else if treeRoll < (r < 140 ? 0.07 : 0.12) {
                        let kind: Vegetation.Kind = rng.pick([.pine, .pine, .eucalyptus, .palm, .cypress])
                        let h: Float = kind == .palm ? rng.range(12, 22) : rng.range(6, 13)
                        Vegetation.tree(kind, at: pos, height: h, rng: &rng, into: &b, materials: veg, detail: r < 150)
                    } else {
                        Vegetation.shrub(at: pos, size: rng.range(1.2, r < 140 ? 2.6 : 3.4), rng: &rng, into: &b, materials: veg, detail: r < 45)
                    }
                    for mat in b.order { out.add(b.parts[mat]!, mat, at: p) }
                }
            }
        }
    }

    /// Hand-placed trees around the site that frame the views: a stone pine and eucalyptus
    /// down the west slope, Aleppo pines and palms on the slope below the living room.
    static func addForegroundTrees(ground: (Float, Float) -> Float, veg: Vegetation.Materials, rng: inout ContentRNG, out: inout Batches) {
        // The first two rise above the terrace edge and frame the terrace and pool views on the west;
        // both stay outside Shulman's frame (bearings 142°–208° from his camera), which has no trees.
        let trees: [(SIMD2<Float>, Vegetation.Kind, Float)] = [
            (SIMD2(-23, 29), .pine, 18), (SIMD2(-29, 3), .eucalyptus, 21),
            (SIMD2(-30, 24), .pine, 13), (SIMD2(-38, 6), .eucalyptus, 16), (SIMD2(-26, 40), .pine, 11),
            (SIMD2(14, 34), .pine, 10), (SIMD2(22, 58), .palm, 19), (SIMD2(-12, 70), .palm, 21),
            (SIMD2(-44, 52), .palm, 17), (SIMD2(30, 18), .cypress, 10), (SIMD2(-20, 95), .pine, 12),
            (SIMD2(8, 120), .palm, 22), (SIMD2(40, 80), .eucalyptus, 15),
        ]
        for (p, kind, h) in trees {
            var b = MeshBatch()
            Vegetation.tree(kind, at: SIMD3(p.x, ground(p.x, p.y) - 0.2, p.y), height: h, rng: &rng, into: &b, materials: veg, detail: true)
            for mat in b.order { out.add(b.parts[mat]!, mat, at: p) }
        }
        // Agaves on the slope just past the south and west pad edges: their spiky rosettes
        // break the line of the terrace edge against the city in the terrace and pool views.
        let plo = TerrainModel.padMin, phi = TerrainModel.padMax
        var edge: [SIMD2<Float>] = []
        for x in stride(from: plo.x - 1, through: phi.x - 2, by: 3.4) { edge.append(SIMD2(x, phi.y + 1.6)) }
        for z in stride(from: plo.y + 4, through: phi.y, by: 3.4) { edge.append(SIMD2(plo.x - 1.6, z)) }
        for q0 in edge where rng.chance(0.55) {
            let q = q0 + SIMD2(rng.range(-0.9, 0.9), rng.range(-0.5, 0.7))
            var b = MeshBatch()
            Vegetation.agave(at: SIMD3(q.x, ground(q.x, q.y) - 0.1, q.y), size: rng.range(0.7, 1.25), rng: &rng, into: &b, materials: veg)
            for mat in b.order { out.add(b.parts[mat]!, mat, at: q) }
        }
        // The narrow terraced gardens stepping down the south and west slopes below the pad
        // (reference 2.6): rows of shrubs 3, 7 and 12 m out from the pad edge.
        let lo = TerrainModel.padMin, hi = TerrainModel.padMax
        for offset: Float in [3, 7, 12] {
            var rowPoints: [SIMD2<Float>] = []
            for x in stride(from: lo.x - offset, through: hi.x + offset * 0.5, by: 2.6) { rowPoints.append(SIMD2(x, hi.y + offset)) }
            for z in stride(from: lo.y + 2, through: hi.y + offset, by: 2.6) { rowPoints.append(SIMD2(lo.x - offset, z)) }
            for p in rowPoints where rng.chance(0.8) {
                let q = p + SIMD2(rng.range(-0.8, 0.8), rng.range(-0.8, 0.8))
                var b = MeshBatch()
                Vegetation.shrub(at: SIMD3(q.x, ground(q.x, q.y) - 0.2, q.y), size: rng.range(1.3, 2.4), rng: &rng, into: &b,
                                 materials: veg, detail: true)
                for mat in b.order { out.add(b.parts[mat]!, mat, at: q) }
            }
        }
    }
}
