import DemoKit
import Foundation
import Nightfall
import simd

/// What the terrain generator returns.
struct TerrainResult {
    var distantLights: [DistantLight] = []
    var emissionOnlyLights: [DistantLight] = []
}

/// The ground from the house to the horizon, as one polar mesh centred on the
/// house: rings spaced geometrically, so every triangle covers about the same
/// angle seen from the terrace (0.15 m cells at the pad edge, ~18 m at 1.5 km,
/// ~1 km on the horizon). Split into sectors and distance bands so culling works.
/// None of it is in the ray-tracing scene: rays see a coarse proxy of the near
/// zone (< 1.5 km, about 36 k triangles) instead, see `buildRayTracingProxy`.
enum TerrainBuilder {
    /// Centre of the polar mesh (world XZ), the middle of the house pad.
    static let center = SIMD2<Float>(-6, 9)
    static let nearRadius: Float = 1500
    static let farRadius: Float = 95_000
    static let sectors = 8
    static let segmentsPerSector = 64

    static func build(scene: Scene, config: StahlConfig, terrain: TerrainModel, rng: ContentRNG) -> TerrainResult {
        let materials = TerrainMaterials(scene: scene)
        let roads = timed("  hill streets") { HillRoads.generate(terrain: terrain, seed: config.seed) }
        let index = RoadIndex(roads: roads)
        timed("  ground mesh") { buildGround(scene: scene, terrain: terrain, roads: index, materials: materials) }
        timed("  ray-tracing ground") { buildRayTracingProxy(scene: scene, terrain: terrain, roads: index, materials: materials) }
        let result = timed("  neighbourhood") {
            Neighbourhood.build(scene: scene, config: config, terrain: terrain, roads: roads, index: index, rng: rng.fork("hills"))
        }
        // The ocean surface (drawn by WaterPass). The sea floor below it is dark geometry,
        // so the sea reads as a black band even without the water pass.
        var ocean = WaterSurface(geometry: .plane(center: SIMD3(-12000, 0, 45000), size: SIMD2(150_000, 110_000)))
        ocean.waves.amplitude = 0.6
        ocean.waves.wavelength = 40
        ocean.waves.choppiness = 0.3
        ocean.waves.speed = 1
        ocean.waves.direction = SIMD2(0.3, -1)   // swell from the south-south-west
        ocean.waves.spread = 0.4
        ocean.absorption = SIMD3(0.35, 0.09, 0.07)
        ocean.scattering = SIMD3(0.004, 0.008, 0.009)
        ocean.roughness = 0.08
        scene.add(ocean)
        if let path = config.debugPath("hills-plan.png") {
            TerrainDebug.writePlan(terrain: terrain, roads: roads, lights: result.distantLights, to: path)
        }
        return result
    }

    // MARK: Ground mesh

    /// Ring radii from the centre outwards.
    static func ringRadii() -> [Float] {
        var r: [Float] = [0, 0.8, 1.6]
        var x: Float = 2.4
        while x < farRadius {
            r.append(x)
            // Square cells near the house; beyond 1.5 km the bands have 3× the segments, so the radial
            // step grows to match them (~2 % at 1.5–12 km, 3.5 % beyond, where only the horizon matters).
            let k: Float = x < nearRadius ? 1.0125 : (x < 12_000 ? 1.02 : 1.035)
            x = max(x * k, x + 0.12)
        }
        r.append(farRadius)
        // Snap the ring nearest to nearRadius onto it so the bands share a ring exactly.
        if let i = r.firstIndex(where: { $0 >= nearRadius }) { r[i] = nearRadius }
        return r
    }

    private static func buildGround(scene: Scene, terrain: TerrainModel, roads: RoadIndex, materials: TerrainMaterials) {
        let radii = ringRadii()
        let segments = sectors * segmentsPerSector
        // Bands: [ring index range, material, flags].
        let nearEnd = radii.firstIndex(of: nearRadius) ?? radii.count - 1
        let midR: Float = 12_000
        let midEnd = radii.firstIndex(where: { $0 >= midR }) ?? radii.count - 1
        let innerEnd = radii.firstIndex(where: { $0 >= 320 }) ?? nearEnd
        // Bands: ring index range, segments around, material, flags, and whether the band's inner
        // edge needs a skirt (the segment count changes there, leaving hairline T-junction gaps).
        let bands: [(Range<Int>, Int, MaterialID, InstanceFlags, Bool, String)] = [
            // Rasterised only: the ray-tracing scene uses the coarse proxy (buildRayTracingProxy).
            (0..<innerEnd, segments, materials.groundNear, .rasterOnly, false, "inner"),
            (innerEnd..<nearEnd, segments, materials.groundNear, .rasterOnly, false, "near"),
            (nearEnd..<midEnd, segments * 3, materials.groundFar, .rasterOnly, true, "mid"),
            (midEnd..<(radii.count - 1), segments * 3, materials.groundFar, [.isStatic, .visible], false, "far"),
        ]
        for (bandRange, bandSegments, material, flags, skirt, bandName) in bands where !bandRange.isEmpty {
            // A band whose segment count differs from the one inside it starts one ring early, tucked
            // 1.5 m under the inner band, so the two overlap instead of leaving hairline gaps.
            let range = skirt ? (bandRange.lowerBound - 1)..<bandRange.upperBound : bandRange
            let tuckedRing = skirt ? range.lowerBound : -1
            // Heights for this band's rings (plus one ring either side for normals), in parallel by ring.
            let j0 = max(0, range.lowerBound - 1), j1 = min(radii.count - 1, range.upperBound + 1)
            let ringCount = j1 - j0 + 1
            var positions = [SIMD3<Float>](repeating: .zero, count: ringCount * bandSegments)
            positions.withUnsafeMutableBufferPointer { buf in
                let base = buf.baseAddress!
                DispatchQueue.concurrentPerform(iterations: ringCount) { k in
                    let r = radii[j0 + k]
                    for s in 0..<bandSegments {
                        let a = Float(s) / Float(bandSegments) * 2 * .pi
                        let x = center.x + r * cos(a), z = center.y + r * sin(a)
                        var h = terrain.height(x, z)
                        if r < nearRadius + 100 { h = roads.adjust(x, z, h) }
                        if j0 + k == tuckedRing { h -= 1.5 }
                        base[k * bandSegments + s] = SIMD3(x, h, z)
                    }
                }
            }
            func pos(_ j: Int, _ s: Int) -> SIMD3<Float> { positions[(j - j0) * bandSegments + (s % bandSegments)] }
            let perSector = bandSegments / sectors
            let textured = material == materials.groundNear

            for sector in 0..<sectors {
                let s0 = sector * perSector, s1 = s0 + perSector
                var g = MeshGeometry()
                let cols = s1 - s0 + 1
                func vertex(_ p: SIMD3<Float>, _ n: SIMD3<Float>) -> Vertex {
                    let color = groundColor(p, normal: n, terrain: terrain)
                    let uv = textured ? SIMD2(p.x, p.z) * 0.25 : SIMD2<Float>(0, 0)
                    return Vertex(position: p, normal: n, tangent: SIMD4(1, 0, 0, 1), uv0: uv, color: ColorMath.packRGBA8(SIMD4(color, 1)))
                }
                for j in range.lowerBound...range.upperBound {
                    for s in s0...s1 {
                        let p = pos(j, s)
                        // Normal from neighbouring ring/segment positions (central differences on the polar grid).
                        let dr = pos(min(j1, j + 1), s) - pos(max(j0, j - 1), s)
                        let da = pos(j, s + 1) - pos(j, s + bandSegments - 1)
                        var n = simd_cross(da, dr)
                        if j == 0 || simd_length_squared(n) < 1e-12 { n = terrain.normal(p.x, p.z, step: 0.5) }
                        n = simd_normalize(n)
                        if n.y < 0 { n = -n }
                        g.vertices.append(vertex(p, n))
                    }
                }
                let rows = range.upperBound - range.lowerBound
                for j in 0..<rows {
                    for s in 0..<(cols - 1) {
                        let a = UInt32(j * cols + s), b = a + 1, c = a + UInt32(cols), d = c + 1
                        g.indices += [a, c, d, a, d, b]
                    }
                }
                Shapes.fixWindingUp(&g)
                if textured { g.generateTangents() }
                let id = scene.add(g.mesh(name: "terrain.\(bandName).\(sector)", material: material))
                scene.addInstance(of: id, flags: flags, name: "terrain.\(bandName).\(sector)")
            }
        }
    }

    /// The ground rays see, instead of the render mesh (1.6 M triangles of hillside
    /// and terrain cost GI and reflections about a third of their time): one polar
    /// mesh to `nearRadius`, 1 m rings near the house growing 6 % per ring, 192
    /// segments around (about 36 k triangles; 0.3 m cells at 10 m, 50 m at 1 km).
    /// Each vertex takes the lowest ground height around it, minus a small margin,
    /// so the coarse surface stays under the render surface instead of poking
    /// through it. Same albedo (vertex colours) as the render ground.
    private static func buildRayTracingProxy(scene: Scene, terrain: TerrainModel, roads: RoadIndex, materials: TerrainMaterials) {
        var radii: [Float] = [0]
        while radii.last! < nearRadius { radii.append(min(nearRadius, radii.last! + max(1, radii.last! * 0.06))) }
        let segments = 192
        func ground(_ x: Float, _ z: Float) -> Float { roads.adjust(x, z, terrain.height(x, z)) }
        var g = MeshGeometry()
        for (j, r) in radii.enumerated() {
            let dr = 0.5 * (radii[min(j + 1, radii.count - 1)] - radii[max(j - 1, 0)])
            let arc = 2 * .pi * max(r, 1) / Float(segments)
            for s in 0..<segments {
                let a = Float(s) / Float(segments) * 2 * .pi
                let radial = SIMD2(cos(a), sin(a)), tangent = SIMD2(-sin(a), cos(a))
                let p = center + radial * r
                var h = ground(p.x, p.y)
                for (u, v) in [(Float(0.5), Float(0)), (-0.5, 0), (0, 0.5), (0, -0.5), (0.5, 0.5), (-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5)] {
                    let q = p + radial * (u * dr) + tangent * (v * arc)
                    h = min(h, ground(q.x, q.y))
                }
                h -= 0.05 + 0.02 * max(dr, arc)
                let n = terrain.normal(p.x, p.y, step: max(0.5, 0.5 * dr))
                let pos = SIMD3(p.x, h, p.y)
                let color = groundColor(pos, normal: n, terrain: terrain)
                g.vertices.append(Vertex(position: pos, normal: n, tangent: SIMD4(1, 0, 0, 1), uv0: .zero,
                                         color: ColorMath.packRGBA8(SIMD4(color, 1))))
            }
        }
        for j in 0..<(radii.count - 1) {
            for s in 0..<segments {
                let a = UInt32(j * segments + s), b = UInt32(j * segments + (s + 1) % segments)
                let c = a + UInt32(segments), d = b + UInt32(segments)
                g.indices += [a, c, d, a, d, b]
            }
        }
        Shapes.fixWindingUp(&g)
        let id = scene.add(g.mesh(name: "terrain.rayTracing", material: materials.groundFar))
        scene.addInstance(of: id, flags: .rayTracingOnly, name: "terrain.rayTracing")
    }

    /// Linear ground albedo: chaparral on the hills, bare rock on steep faces,
    /// pale sand at the shore, dull urban grey on the flats, dark sea floor.
    static func groundColor(_ p: SIMD3<Float>, normal: SIMD3<Float>, terrain: TerrainModel) -> SIMD3<Float> {
        if p.y < 0.5 { return SIMD3(0.025, 0.03, 0.035) }
        let coast = terrain.coastDistance(p.x, p.z)
        let hill = terrain.hillMask(p.x, p.z)
        let slope = 1 - normal.y
        let n1 = Noise.fbm(p.x / 40, p.z / 40, octaves: 3, seed: 31) * 0.5 + 0.5
        let n2 = Noise.fbm(p.x / 7, p.z / 7, octaves: 2, seed: 32) * 0.5 + 0.5
        let chaparral = SIMD3<Float>(0.055, 0.062, 0.040) * (0.75 + 0.5 * n2)
        let dryGrass = SIMD3<Float>(0.20, 0.17, 0.11)
        let rock = SIMD3<Float>(0.12, 0.105, 0.085)   // weathered shale under scrub, dark at night
        let urban = SIMD3<Float>(0.10, 0.10, 0.095) * (0.85 + 0.3 * n1)
        var hillColor = chaparral + (dryGrass - chaparral) * smoothstep(0.6, 0.9, n1) * 0.35
        hillColor = hillColor + (rock - hillColor) * smoothstep(0.35, 0.7, slope)
        var c = urban + (hillColor - urban) * hill
        let sand = SIMD3<Float>(0.42, 0.38, 0.30)
        if coast < 120 && hill < 0.5 { c = sand + (c - sand) * smoothstep(20, 120, coast) }
        return c
    }
}

/// Ground materials (one for the textured near zone, one untextured for the far zone).
struct TerrainMaterials {
    let groundNear: MaterialID
    let groundFar: MaterialID

    init(scene: Scene) {
        // Tiling detail for the near ground: soil, pebbles and dry leaf litter (4 m repeat, uv × 0.25).
        let detail = TextureGen.color(name: "terrain.detail", width: 512) { u, v in
            let n = Noise.tileableFBM(u * 16, v * 16, period: 16, octaves: 5, seed: 41)
            let m = Noise.tileableFBM(u * 64, v * 64, period: 64, octaves: 3, seed: 42)
            let k = 0.70 + 0.45 * n + 0.25 * (m - 0.5)
            return SIMD4(k, k * 0.98, k * 0.94, 1)
        }
        let detailNormal = TextureGen.normalMap(name: "terrain.detail.normal", width: 512, texelSize: 4.0 / 512, strength: 1) { u, v in
            Noise.tileableFBM(u * 32, v * 32, period: 32, octaves: 4, seed: 43) * 0.02
        }
        let detailID = scene.add(detail)
        let normalID = scene.add(detailNormal)
        var near = Material(name: "terrain.ground.near", baseColor: SIMD3(1, 1, 1), roughness: 0.92)
        near.baseColorTexture = detailID
        near.normalTexture = normalID
        groundNear = scene.add(near)
        groundFar = scene.add(Material(name: "terrain.ground.far", baseColor: SIMD3(1, 1, 1), roughness: 0.95))
    }
}
