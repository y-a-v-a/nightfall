import DemoKit
import Foundation
import Nightfall
import simd

/// One object as built: world-space geometry by material and its name. Objects are
/// merged into a few cluster meshes for drawing; the list is kept for tests (each
/// object must sit on the ground, clear of the lander).
struct ItemPiece {
    var name: String
    var batch: MeshBatch
    /// Exempt from the lander keep-out (the cable's hanging end at the MESA).
    var touchesLander = false
    /// Exempt from the on-the-ground check (nothing at present; kept for clarity).
    var floating = false
    /// Scales `ItemWeather`'s dust on this piece (0 for pieces that lay their own dust in).
    var weather: Float = 1
}

/// A group of objects drawn as one mesh (one draw per material).
struct ItemCluster {
    var name: String
    var pieces: [ItemPiece] = []

    init(name: String) { self.name = name }

    mutating func add(_ name: String, _ batch: MeshBatch, touchesLander: Bool = false, weather: Float = 1) {
        pieces.append(ItemPiece(name: name, batch: batch, touchesLander: touchesLander, weather: weather))
    }

    var merged: MeshBatch {
        var b = MeshBatch()
        for p in pieces { b.add(p.batch) }
        return b
    }
}

/// Geometry helpers for the items: resting things on the terrain, soft-goods wrinkles,
/// crumpled foil, welded normals.
enum IG {
    // MARK: Vertex colour and frames

    static func tint(_ g: MeshGeometry, _ c: SIMD3<Float>) -> MeshGeometry {
        var out = g
        out.setColor(SIMD4(c, 1))
        return out
    }

    /// Rotation with local +X along compass `heading` (projected perpendicular to `up`),
    /// +Y along `up`, +Z to the right of +X (heading + 90° on level ground).
    static func basis(heading: Float, up: SIMD3<Float> = SIMD3(0, 1, 0)) -> simd_float4x4 {
        let u = simd_normalize(up)
        var x = Site.direction(bearing: heading)
        x = simd_normalize(x - u * simd_dot(x, u))
        let z = simd_cross(x, u)
        return simd_float4x4(columns: (SIMD4(x, 0), SIMD4(u, 0), SIMD4(z, 0), SIMD4(0, 0, 0, 1)))
    }

    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 { simd_float4x4(translation: t) }

    static func rotation(_ angle: Float, _ axis: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(simd_quatf(angle: angle, axis: simd_normalize(axis)))
    }

    static func deg(_ d: Float) -> Float { d * .pi / 180 }

    // MARK: Terrain

    /// The terrain normal averaged over a footprint of radius `r` (a rigid base bridges small bumps).
    static func groundNormal(_ terrain: LunarTerrain, _ p: SIMD2<Float>, radius r: Float) -> SIMD3<Float> {
        let r = max(r, 0.05)
        let dx = terrain.height(x: p.x + r, z: p.y) - terrain.height(x: p.x - r, z: p.y)
        let dz = terrain.height(x: p.x, z: p.y + r) - terrain.height(x: p.x, z: p.y - r)
        return simd_normalize(SIMD3(-dx, 2 * r, -dz))
    }

    /// Frame on the ground at `p`: origin on the surface, +Y along the (footprint-averaged)
    /// normal blended with vertical by `align` (0 = upright, 1 = follows the slope).
    static func groundFrame(_ terrain: LunarTerrain, _ p: SIMD2<Float>, heading: Float, align: Float = 1, footprint: Float = 0.3) -> simd_float4x4 {
        let n = groundNormal(terrain, p, radius: footprint)
        let up = simd_normalize(simd_mix(SIMD3<Float>(0, 1, 0), n, SIMD3(repeating: align)))
        return translation(terrain.point(x: p.x, z: p.y)) * basis(heading: heading, up: up)
    }

    /// Lowest and highest clearance of the geometry above the terrain under each vertex.
    static func clearance(_ b: MeshBatch, _ terrain: LunarTerrain) -> (min: Float, max: Float) {
        var lo = Float.infinity, hi = -Float.infinity
        for g in b.parts.values {
            for v in g.vertices {
                let c = v.position.y - terrain.height(x: v.position.x, z: v.position.z)
                lo = min(lo, c)
                hi = max(hi, c)
            }
        }
        return (lo, hi)
    }

    /// Places a local-space batch with `transform`, then moves it vertically so its lowest
    /// point is `sink` metres into the soil (feet and edges bed in a centimetre or two).
    static func settle(_ local: MeshBatch, _ transform: simd_float4x4, sink: Float, _ terrain: LunarTerrain) -> MeshBatch {
        var placed = MeshBatch()
        placed.add(local, transform: transform)
        let c = clearance(placed, terrain)
        guard c.min.isFinite else { return placed }
        var out = MeshBatch()
        out.add(placed, transform: translation(SIMD3(0, -c.min - sink, 0)))
        return out
    }

    /// The transform `settle` would apply (placement plus the vertical shift).
    static func settleTransform(_ local: MeshBatch, _ transform: simd_float4x4, sink: Float, _ terrain: LunarTerrain) -> simd_float4x4 {
        var placed = MeshBatch()
        placed.add(local, transform: transform)
        let c = clearance(placed, terrain)
        guard c.min.isFinite else { return transform }
        return translation(SIMD3(0, -c.min - sink, 0)) * transform
    }

    /// Rests a rigid object on the soil as it would come to lie: placed with `transform`, tipped up to
    /// `tilt` degrees about the two horizontal axes through its middle to the pose in which its middle
    /// sits lowest once its lowest point touches the ground (it rolls off a bump onto its other edges,
    /// so it rests on three points instead of balancing on one with the rest of it in the air), then
    /// lowered `sink` m into the loose soil. Returns the final transform (local → world).
    ///
    /// A part held clear of the soil by a gap of a few centimetres (a shaft propped up on a T grip
    /// stood on end) is the worst case for the sun's screen-space contact shadows: every pixel of
    /// soil between the part and its real shadow marches into it and darkens, a grey stippled band
    /// the width of the gap's shadow.
    static func restTransform(_ local: MeshBatch, _ transform: simd_float4x4, sink: Float, tilt: Float = 12,
                              _ terrain: LunarTerrain) -> simd_float4x4 {
        var placed = MeshBatch()
        placed.add(local, transform: transform)
        var pts: [SIMD3<Float>] = []
        for k in placed.order { pts += placed.parts[k]!.vertices.map(\.position) }
        guard !pts.isEmpty else { return transform }
        let stride = max(1, pts.count / 1500)
        pts = Swift.stride(from: 0, to: pts.count, by: stride).map { pts[$0] }
        let pivot = pts.reduce(SIMD3<Float>.zero, +) / Float(pts.count)
        // Heights under the untipped points: a few degrees moves them sideways by millimetres.
        let ground = pts.map { terrain.height(x: $0.x, z: $0.z) }
        func lowest(_ r: simd_float3x3) -> Float {
            var lo = Float.infinity
            for i in pts.indices { lo = min(lo, pivot.y + (r * (pts[i] - pivot)).y - ground[i]) }
            return lo
        }
        func rot(_ a: SIMD2<Float>) -> simd_float3x3 {
            simd_float3x3(simd_quatf(angle: deg(a.x), axis: SIMD3(1, 0, 0)) * simd_quatf(angle: deg(a.y), axis: SIMD3(0, 0, 1)))
        }
        // The pivot keeps its height under a rotation about it, so the pose whose lowest point is
        // highest above the ground is the one whose middle ends lowest. Coarse grid, then finer.
        var best = SIMD2<Float>.zero, bestLow = lowest(rot(best))
        for step in [Float(3), 0.75, 0.2] {
            let centre = best
            for i in -4...4 {
                for j in -4...4 {
                    let a = centre + SIMD2(Float(i), Float(j)) * step
                    guard abs(a.x) <= tilt && abs(a.y) <= tilt else { continue }
                    let l = lowest(rot(a))
                    if l > bestLow + 1e-6 { bestLow = l; best = a }
                }
            }
        }
        let r = rot(best)
        let tip = translation(pivot) * simd_float4x4(simd_quatf(r)) * translation(-pivot)
        return settleTransform(local, tip * transform, sink: sink, terrain)
    }

    /// `restTransform` applied: the object in world space.
    static func rest(_ local: MeshBatch, _ transform: simd_float4x4, sink: Float, tilt: Float = 12, _ terrain: LunarTerrain) -> MeshBatch {
        var out = MeshBatch()
        out.add(local, transform: restTransform(local, transform, sink: sink, tilt: tilt, terrain))
        return out
    }

    /// A flat strap (webbing) swept along a 3D path: `width` across, `thickness` through,
    /// lying flat relative to `up` where it can. Smooth normals; uvs in metres.
    /// `roll` (radians per path point, optional) turns the strap about its length.
    static func strap(_ path: [SIMD3<Float>], width: Float, thickness: Float, up: SIMD3<Float> = SIMD3(0, 1, 0), roll: [Float]? = nil) -> MeshGeometry {
        var g = MeshGeometry()
        guard path.count >= 2 else { return g }
        var length: Float = 0
        var lastSide = SIMD3<Float>(1, 0, 0)
        for i in path.indices {
            let a = path[max(0, i - 1)], b = path[min(path.count - 1, i + 1)]
            let t = simd_normalize(b - a)
            if i > 0 { length += simd_distance(path[i], path[i - 1]) }
            var side = simd_cross(up, t)
            side = simd_length_squared(side) > 1e-6 ? simd_normalize(side) : lastSide
            if simd_dot(side, lastSide) < 0 && i > 0 { side = -side }
            lastSide = side
            var n = simd_cross(t, side)
            if let roll, i < roll.count {
                let c = cos(roll[i]), s = sin(roll[i])
                (side, n) = (side * c + n * s, n * c - side * s)
            }
            let hw = width / 2, ht = thickness / 2
            // Four corners: +n side then −n side; each with its face normal.
            let corners: [(SIMD3<Float>, SIMD3<Float>, Float)] = [
                (path[i] + side * hw + n * ht, n, 0), (path[i] - side * hw + n * ht, n, width),
                (path[i] - side * hw - n * ht, -n, 0), (path[i] + side * hw - n * ht, -n, width),
                (path[i] + side * hw + n * ht, side, 0), (path[i] + side * hw - n * ht, side, thickness),
                (path[i] - side * hw + n * ht, -side, 0), (path[i] - side * hw - n * ht, -side, thickness),
            ]
            for (p, nn, u) in corners {
                g.vertices.append(Vertex(position: p, normal: nn, tangent: SIMD4(t, 1), uv0: SIMD2(u, length)))
            }
        }
        for i in 0..<UInt32(path.count - 1) {
            let a = i * 8, b = (i + 1) * 8
            for (p, q) in [(UInt32(0), UInt32(1)), (2, 3), (4, 5), (6, 7)] {
                let v0 = a + p, v1 = a + q, v2 = b + q, v3 = b + p
                let pa = g.vertices[Int(v0)].position, pb = g.vertices[Int(v1)].position, pc = g.vertices[Int(v2)].position
                let fn = simd_cross(pb - pa, pc - pa)
                if simd_dot(fn, g.vertices[Int(v0)].normal) >= 0 { g.indices += [v0, v1, v2, v0, v2, v3] } else { g.indices += [v0, v2, v1, v0, v3, v2] }
            }
        }
        return g
    }

    /// A closed tube through dense points (no corner rounding, so no extra rings).
    static func ring(_ path: [SIMD3<Float>], radius: Float, sides: Int = 6) -> MeshGeometry {
        guard path.count >= 3 else { return MeshGeometry() }
        return Soft.tube(path + [path[0]], radius: radius, sides: sides, caps: false)
    }

    /// A convoluted hose: a round tube along `path` whose radius ripples by `depth` (a fraction
    /// of `radius`) once every `pitch` metres. The path is resampled so every rib is drawn.
    static func ribbedTube(_ path: [SIMD3<Float>], radius: Float, pitch: Float, depth: Float, sides: Int) -> MeshGeometry {
        guard path.count >= 2 else { return MeshGeometry() }
        let step = pitch / 3
        var pts: [SIMD3<Float>] = [path[0]]
        var carry: Float = 0
        for i in 1..<path.count {
            let a = path[i - 1], b = path[i]
            let l = simd_distance(a, b)
            guard l > 1e-6 else { continue }
            var s = step - carry
            while s < l {
                pts.append(a + (b - a) * (s / l))
                s += step
            }
            carry = l - (s - step)
        }
        if simd_distance(pts.last!, path.last!) > step * 0.3 { pts.append(path.last!) }
        var g = Soft.tube(pts, radius: radius, sides: sides, caps: false)
        // Soft.tube lays `sides + 1` vertices per path point, in order.
        var length: Float = 0
        for i in pts.indices {
            if i > 0 { length += simd_distance(pts[i], pts[i - 1]) }
            let k = 1 + depth * sin(2 * .pi * length / pitch)
            for s in 0...sides {
                let vi = i * (sides + 1) + s
                g.vertices[vi].position = pts[i] + (g.vertices[vi].position - pts[i]) * k
            }
        }
        recomputeNormals(&g)
        return g
    }

    /// A path lying on the terrain: plan points to world points `lift` above the soil.
    static func onGround(_ plan: [SIMD2<Float>], lift: Float, _ terrain: LunarTerrain) -> [SIMD3<Float>] {
        plan.map { SIMD3($0.x, terrain.height(x: $0.x, z: $0.y) + lift, $0.y) }
    }

    /// A smooth wandering plan path of `length` from `start` along `heading`, curving by
    /// seeded noise (`bend` radians per metre at most).
    static func wander(from start: SIMD2<Float>, heading: Float, length: Float, step: Float = 0.02, bend: Float, seed: UInt32) -> [SIMD2<Float>] {
        var pts = [start]
        var a = IG.deg(heading)
        var s: Float = 0
        while s < length {
            a += bend * step * Noise.perlin(s * 1.7, Float(seed % 101) * 0.37, seed: seed) * 2
            pts.append(pts.last! + SIMD2(sin(a), -cos(a)) * step)
            s += step
        }
        return pts
    }

    /// A rigid straight rod lying on the terrain from `a` to `b` (plan): it rests on the two
    /// highest points of the ground profile that straddle its middle (the upper convex hull),
    /// its axis `radius − sink` above them. Returns the 3D ends of the axis.
    static func restRod(_ a: SIMD2<Float>, _ b: SIMD2<Float>, radius: Float, sink: Float, _ terrain: LunarTerrain) -> (SIMD3<Float>, SIMD3<Float>) {
        let n = 40
        let len = simd_distance(a, b)
        var pts: [SIMD2<Float>] = []   // (s, h)
        for i in 0...n {
            let t = Float(i) / Float(n)
            let p = a + (b - a) * t
            pts.append(SIMD2(t * len, terrain.height(x: p.x, z: p.y)))
        }
        // Upper hull (monotone chain).
        var hull: [SIMD2<Float>] = []
        for p in pts {
            while hull.count >= 2 {
                let o = hull[hull.count - 2], q = hull[hull.count - 1]
                if (q.x - o.x) * (p.y - o.y) - (q.y - o.y) * (p.x - o.x) >= 0 { hull.removeLast() } else { break }
            }
            hull.append(p)
        }
        // The hull edge under the middle carries the rod (centre of mass at len/2).
        var h0 = hull.first!, h1 = hull.last!
        for k in 1..<hull.count where hull[k - 1].x <= len / 2 && hull[k].x >= len / 2 {
            h0 = hull[k - 1]; h1 = hull[k]
        }
        let slope = (h1.x - h0.x) > 1e-5 ? (h1.y - h0.y) / (h1.x - h0.x) : 0
        // The rod is a line; extend that hull edge across the full length. Make sure no
        // ground point pokes above it (the hull guarantees it for the edge's span only).
        var lift: Float = 0
        for p in pts { lift = max(lift, p.y - (h0.y + slope * (p.x - h0.x))) }
        let ya = h0.y + slope * (0 - h0.x) + lift + radius - sink
        let yb = h0.y + slope * (len - h0.x) + lift + radius - sink
        return (SIMD3(a.x, ya, a.y), SIMD3(b.x, yb, b.y))
    }

    // MARK: Normals and deformation

    /// Smooth normals averaged over every vertex sharing a position (welds the separate
    /// face grids of `Soft.box`), then tangents.
    static func recomputeNormals(_ g: inout MeshGeometry, weld: Float = 1e-4) {
        func key(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3<Int32>((p / weld).rounded(.toNearestOrEven)) }
        var acc: [SIMD3<Int32>: SIMD3<Float>] = [:]
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let i0 = Int(g.indices[t]), i1 = Int(g.indices[t + 1]), i2 = Int(g.indices[t + 2])
            let p0 = g.vertices[i0].position, p1 = g.vertices[i1].position, p2 = g.vertices[i2].position
            let fn = simd_cross(p1 - p0, p2 - p0)   // area weighted
            for i in [i0, i1, i2] { acc[key(g.vertices[i].position), default: .zero] += fn }
        }
        for i in g.vertices.indices {
            let n = acc[key(g.vertices[i].position)] ?? g.vertices[i].normal
            if simd_length_squared(n) > 1e-20 { g.vertices[i].normal = simd_normalize(n) }
        }
        g.generateTangents()
    }

    /// Fabric wrinkles: random crease planes through the object; each vertex moves along its
    /// normal by a sharp valley (or ridge) profile of its distance to each plane, fading
    /// towards the edges of the crease. `amount` is the crease depth in metres.
    static func wrinkle(_ g: inout MeshGeometry, rng: inout ContentRNG, count: Int, amount: Float, width: Float,
                        centre: SIMD3<Float>, extent: SIMD3<Float>) {
        struct Crease { var p: SIMD3<Float>; var n: SIMD3<Float>; var a: Float; var w: Float; var along: SIMD3<Float>; var len: Float }
        var creases: [Crease] = []
        for _ in 0..<count {
            let p = centre + SIMD3(rng.range(-1, 1), rng.range(-1, 1), rng.range(-1, 1)) * extent * 0.8
            let n = simd_normalize(SIMD3(rng.range(-1, 1), rng.range(-1, 1), rng.range(-1, 1)) + SIMD3(0.001, 0, 0))
            let along = simd_normalize(simd_cross(n, SIMD3(rng.range(-1, 1), rng.range(-1, 1), rng.range(-1, 1)) + SIMD3(0, 0.001, 0)))
            creases.append(Crease(p: p, n: n, a: amount * rng.range(0.4, 1) * (rng.chance(0.75) ? -1 : 1),
                                  w: width * rng.range(0.6, 1.4), along: along, len: simd_length(extent) * rng.range(0.4, 0.9)))
        }
        for i in g.vertices.indices {
            let v = g.vertices[i]
            var d: Float = 0
            for c in creases {
                let s = simd_dot(v.position - c.p, c.n)
                let t = simd_dot(v.position - c.p, c.along) / c.len
                guard abs(t) < 1 else { continue }
                let fade = (1 - t * t)
                d += c.a * exp(-(s * s) / (c.w * c.w)) * fade * fade
            }
            g.vertices[i].position += v.normal * d
        }
        recomputeNormals(&g)
    }

    /// Lumpy stuffing: low-frequency noise displacement along the normals.
    static func lumpy(_ g: inout MeshGeometry, seed: UInt32, amount: Float, scale: Float) {
        for i in g.vertices.indices {
            let p = g.vertices[i].position
            let n = Noise.perlin(p.x * scale + p.y * 0.7 * scale, p.z * scale - p.y * 0.4 * scale, seed: seed)
                + 0.5 * Noise.perlin(p.y * scale * 2.1, p.x * scale * 2.1 + p.z, seed: seed &+ 7)
            g.vertices[i].position += g.vertices[i].normal * (n * amount)
        }
        recomputeNormals(&g)
    }

    /// Scales uvs (fabric textures are authored for `ItemTextures.fabricUVScale`).
    static func scaleUV(_ g: MeshGeometry, _ s: Float) -> MeshGeometry {
        var out = g
        for i in out.vertices.indices { out.vertices[i].uv0 *= s }
        return out
    }

    /// A surface over a grid of `nu` × `nv` cells: `point(u, v)` with u, v in [0, 1]. Cells for which
    /// `keep(iu, iv)` is false are left out (a hole). Each quad is wound so its face points along
    /// `outward` at its first corner; normals are smooth (welded); uvs are (u, v) × `uvScale`.
    static func gridSurface(nu: Int, nv: Int, uvScale: SIMD2<Float>, keep: (Int, Int) -> Bool = { _, _ in true },
                            outward: (SIMD3<Float>) -> SIMD3<Float>, _ point: (Float, Float) -> SIMD3<Float>) -> MeshGeometry {
        var g = MeshGeometry()
        for iv in 0...nv {
            for iu in 0...nu {
                let u = Float(iu) / Float(nu), v = Float(iv) / Float(nv)
                g.vertices.append(Vertex(position: point(u, v), normal: SIMD3(0, 1, 0), uv0: SIMD2(u, v) * uvScale))
            }
        }
        let row = UInt32(nu + 1)
        for iv in 0..<nv {
            for iu in 0..<nu where keep(iu, iv) {
                let a = UInt32(iv) * row + UInt32(iu), b = a + 1, c = a + row, d = c + 1
                let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pd = g.vertices[Int(d)].position
                let fn = simd_cross(pb - pa, pd - pa)
                if simd_dot(fn, outward(pa)) >= 0 { g.indices += [a, b, d, a, d, c] } else { g.indices += [a, d, b, a, c, d] }
            }
        }
        recomputeNormals(&g)
        return g
    }

    /// Soft goods settle into their contact: every vertex less than `band` above the ground
    /// (world space) is pressed down towards it, so a curved underside meets the soil in a
    /// flattened patch instead of a line. Vertices already below the surface stay.
    static func slumpOnGround(_ b: MeshBatch, band: Float, _ terrain: LunarTerrain) -> MeshBatch {
        var out = MeshBatch()
        for k in b.order {
            var g = b.parts[k]!
            for i in g.vertices.indices {
                let p = g.vertices[i].position
                let c = p.y - terrain.height(x: p.x, z: p.z)
                guard c > 0 && c < band else { continue }
                let t = c / band
                g.vertices[i].position.y -= c * (1 - t) * (1 - t)   // c → c·t(2 − t): flat at the soil, unchanged at `band`
            }
            out.add(g, k)
        }
        return out
    }

    /// The soil a heavy thing pushed aside as it came down and settled: a low, lumpy rim heaped
    /// against it all round where it meets the ground (world space, for a regolith material). The
    /// outline is found from the placed batch's vertices within `contact` of the soil, as a radius
    /// per bearing round their middle (so a shoe gets a shoe-shaped rim, not a circle); the rim
    /// stands `height` against the object, runs `width` out and sinks 2 mm under the ground at its
    /// foot so it merges with the soil. Its inside edge tucks a centimetre under the object. uvs are
    /// world x, z in metres; vertex colour a slight mottle round `shade` (`ItemWeather.depositShade`: at
    /// 0.93 the rim drew a pale ring round the shoe).
    static func soilBerm(around placed: MeshBatch, height: Float, width: Float, contact: Float = 0.012,
                         shade: Float = ItemWeather.depositShade,
                         seed: UInt32, _ terrain: LunarTerrain) -> MeshGeometry {
        var pts: [SIMD2<Float>] = []
        var all: [(SIMD2<Float>, Float)] = []
        for k in placed.order {
            for v in placed.parts[k]!.vertices {
                let c = v.position.y - terrain.height(x: v.position.x, z: v.position.z)
                all.append((SIMD2(v.position.x, v.position.z), c))
                if c < contact { pts.append(SIMD2(v.position.x, v.position.z)) }
            }
        }
        if pts.count < 12 {
            // Nothing quite touches: take the lowest tenth.
            let sorted = all.sorted { $0.1 < $1.1 }
            pts = sorted.prefix(max(12, sorted.count / 10)).map(\.0)
        }
        guard pts.count >= 3 else { return MeshGeometry() }
        let centre = pts.reduce(SIMD2<Float>.zero, +) / Float(pts.count)
        let bins = 96
        var radius = [Float](repeating: -1, count: bins)
        for p in pts {
            let d = p - centre
            let a = atan2(d.y, d.x)
            let b = (Int(((a / (2 * .pi) + 1) * Float(bins)).rounded(.down)) % bins + bins) % bins
            radius[b] = max(radius[b], simd_length(d))
        }
        // Empty bins: the larger of their nearest filled neighbours; then smooth the outline.
        for i in 0..<bins where radius[i] < 0 {
            var l = i, r = i
            while radius[(l + bins) % bins] < 0 && i - l < bins { l -= 1 }
            while radius[r % bins] < 0 && r - i < bins { r += 1 }
            radius[i] = max(radius[(l + bins) % bins], radius[r % bins], 0.01)
        }
        for _ in 0..<3 {
            let r0 = radius
            for i in 0..<bins {
                radius[i] = max(r0[i], 0.25 * r0[(i + bins - 1) % bins] + 0.5 * r0[i] + 0.25 * r0[(i + 1) % bins])
            }
        }
        // Rows across the rim: from under the object's edge, up its face, over the crest and down
        // to below the ground.
        let rows: [Float] = [-0.012, -0.004, 0, 0.12, 0.25, 0.4, 0.55, 0.7, 0.85, 1.0]
        var g = MeshGeometry()
        for i in 0...bins {
            let k = i % bins
            let a = (Float(k) + 0.5) / Float(bins) * 2 * .pi
            let dir = SIMD2(cos(a), sin(a))
            // How much soil was pushed out on this side: lumpy, never nothing.
            let amount = 0.55 + 0.45 * Noise.perlin(cos(a) * 1.6 + 3, sin(a) * 1.6, seed: seed)
            for o in rows {
                let off = o < 0.05 ? o : o * width
                let p = centre + dir * (radius[k] + off)
                let s = ItemTextures.smooth01(max(o, 0))
                // Steep against the object, a rounded crest a fifth of the way out, a long tail.
                var h = height * amount * (o <= 0 ? 1 : (1 - s) * (1 - s) * (1 + 0.8 * s))
                h += height * 0.35 * Noise.perlin(p.x * 70 + 1.3, p.y * 70, seed: seed &+ 1) * (1 - s)
                h -= 0.002 * s
                let y = terrain.height(x: p.x, z: p.y) + max(h, -0.003) - (o < 0 ? 0.004 : 0)
                let mottle = shade + 0.04 * Noise.perlin(p.x * 40, p.y * 40 + 7, seed: seed &+ 2)
                g.vertices.append(Vertex(position: SIMD3(p.x, y, p.y), normal: SIMD3(0, 1, 0), uv0: p,
                                         color: ColorMath.packRGBA8(SIMD4(SIMD3(repeating: mottle), 1))))
            }
        }
        let row = UInt32(rows.count)
        for i in 0..<UInt32(bins) {
            for j in 0..<row - 1 {
                let a = i * row + j, b = a + 1, c = a + row, d = c + 1
                let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pc = g.vertices[Int(c)].position
                if simd_cross(pb - pa, pc - pa).y >= 0 { g.indices += [a, b, d, a, d, c] } else { g.indices += [a, d, b, a, c, d] }
            }
        }
        recomputeNormals(&g)
        return g
    }

    // MARK: Crumpled foil

    /// A crumpled sheet roughly `size` across in local XZ, relief in +Y (y ≥ 0), with torn
    /// edges. Built by folding a flat grid along random lines, wrinkling it and squashing it
    /// flat as it would land. Returns the top surface; `underside` makes the matching back face.
    /// `edgeSink` presses the torn outline that far into the soil (foil that has lain for decades).
    /// `tear` scales how ragged the outline is (1: a lightly torn rectangle); `creaseWidth`
    /// scales the creases' width (below 1: sharper, steeper folds for the same relief).
    static func crumpledSheet(size: Float, aspect: Float, folds: Int, relief: Float, seed: UInt64, res: Int = 14, faceted: Bool = true,
                              edgeSink: Float = 0, tear tearScale: Float = 1, creaseWidth: Float = 1) -> MeshGeometry {
        var rng = ContentRNG(seed: seed)
        let w = size, d = size * aspect
        var g = MeshGeometry()
        // Flat grid with a torn outline: each vertex pulled towards the centre by edge noise.
        for j in 0...res {
            for i in 0...res {
                let u = Float(i) / Float(res) - 0.5, v = Float(j) / Float(res) - 0.5
                var p = SIMD3<Float>(u * w, 0, v * d)
                let ang = atan2(v, u)
                let edge = max(abs(u), abs(v)) * 2   // 0 centre → 1 edge
                let tear = tearScale * (0.22 * Noise.perlin(cos(ang) * 2.3 + Float(seed % 97), sin(ang) * 2.3, seed: UInt32(truncatingIfNeeded: seed))
                    + 0.1 * Noise.perlin(ang * 5, Float(seed % 31), seed: UInt32(truncatingIfNeeded: seed >> 8)))
                p.x *= 1 + tear * edge * edge
                p.z *= 1 + tear * edge * edge
                // Jitter interior vertices so the facets do not read as a regular grid.
                if i > 0 && i < res && j > 0 && j < res {
                    p.x += rng.range(-0.3, 0.3) * w / Float(res)
                    p.z += rng.range(-0.3, 0.3) * d / Float(res)
                }
                g.vertices.append(Vertex(position: p, normal: SIMD3(0, 1, 0), uv0: SIMD2(p.x, -p.z) / 0.3))
            }
        }
        let row = UInt32(res + 1)
        for j in 0..<UInt32(res) {
            for i in 0..<UInt32(res) {
                let a = j * row + i, b = a + 1, c = a + row, e = c + 1
                g.indices += [a, c, e, a, e, b]
            }
        }
        // Creases: straight ridges and valleys across the sheet (tent profiles along random
        // lines), as crumpled and re-flattened foil shows; a few big ones, many small ones.
        struct Crease { var c: SIMD2<Float>; var n: SIMD2<Float>; var a: Float; var w: Float; var len: Float; var along: SIMD2<Float> }
        var creases: [Crease] = []
        for k in 0..<(folds * 3) {
            let big = k < folds
            let ang = rng.range(0, .pi)
            let along = SIMD2<Float>(cos(ang), sin(ang))
            creases.append(Crease(c: SIMD2(rng.range(-0.45, 0.45) * w, rng.range(-0.45, 0.45) * d), n: SIMD2(-along.y, along.x),
                                  a: relief * (big ? rng.range(0.25, 0.5) : rng.range(0.06, 0.2)) * (rng.chance(0.6) ? 1 : -1),
                                  w: size * creaseWidth * (big ? rng.range(0.12, 0.3) : rng.range(0.03, 0.09)),
                                  len: size * (big ? rng.range(0.6, 1.2) : rng.range(0.2, 0.5)), along: along))
        }
        let s1 = UInt32(truncatingIfNeeded: seed &* 31)
        var heights = [Float](repeating: 0, count: g.vertices.count)
        for i in g.vertices.indices {
            let p = SIMD2(g.vertices[i].position.x, g.vertices[i].position.z)
            var hgt: Float = 0
            for c in creases {
                let dd = abs(simd_dot(p - c.c, c.n))
                let t = abs(simd_dot(p - c.c, c.along)) / c.len
                guard dd < c.w && t < 1 else { continue }
                hgt += c.a * (1 - dd / c.w) * (1 - t * t)
            }
            // Fine crinkle.
            let u = p.x / size, v = p.y / size
            hgt += relief * 0.05 * (1 - abs(Noise.perlin(u * 7, v * 7, seed: s1) * 1.4))
            // Loose edges curl up a little.
            let r = simd_length(SIMD2(p.x / (w * 0.5), p.y / (d * 0.5)))
            hgt += relief * 0.35 * max(0, r - 0.75) * (0.5 + 0.5 * Noise.perlin(atan2(p.y, p.x) * 2, 1.7, seed: s1 &+ 5))
            heights[i] = hgt
        }
        // Rest it on the soil: the lowest point touches, nothing below.
        let lo = heights.min() ?? 0
        for i in g.vertices.indices {
            g.vertices[i].position.y = heights[i] - lo
            if edgeSink > 0 {
                let gu = Float(i % (res + 1)) / Float(res) - 0.5, gv = Float(i / (res + 1)) / Float(res) - 0.5
                let ge = max(abs(gu), abs(gv)) * 2
                let t = min(max((ge - 0.7) / 0.3, 0), 1)
                let wob = 0.6 + 0.4 * Noise.perlin(gu * 9, gv * 9, seed: s1 &+ 11)
                g.vertices[i].position.y -= edgeSink * t * t * (3 - 2 * t) * wob
            }
        }
        recomputeNormals(&g)
        Shapes.fixWindingUp(&g)
        return faceted ? facet(g) : g
    }

    /// Unshares vertices so every triangle is flat shaded (crumpled foil: sharp facets that
    /// each catch the sun or the black sky).
    static func facet(_ g: MeshGeometry) -> MeshGeometry {
        var out = MeshGeometry()
        out.vertices.reserveCapacity(g.indices.count)
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let v0 = g.vertices[Int(g.indices[t])], v1 = g.vertices[Int(g.indices[t + 1])], v2 = g.vertices[Int(g.indices[t + 2])]
            var n = simd_cross(v1.position - v0.position, v2.position - v0.position)
            guard simd_length_squared(n) > 1e-16 else { continue }
            n = simd_normalize(n)
            // Blend a little of the smooth normal back so facets do not alias at a distance.
            let base = UInt32(out.vertices.count)
            for var v in [v0, v1, v2] {
                v.normal = simd_normalize(n * 0.75 + v.normal * 0.25)
                out.vertices.append(v)
            }
            out.indices += [base, base + 1, base + 2]
        }
        out.generateTangents()
        return out
    }

    /// The back face of a sheet: offset `thickness` along −normal, reversed winding.
    static func underside(_ g: MeshGeometry, thickness: Float) -> MeshGeometry {
        var b = g
        for i in b.vertices.indices {
            b.vertices[i].position -= b.vertices[i].normal * thickness
            b.vertices[i].normal = -b.vertices[i].normal
            b.vertices[i].tangent.w = -b.vertices[i].tangent.w
        }
        for t in stride(from: 0, to: b.indices.count - 2, by: 3) { b.indices.swapAt(t + 1, t + 2) }
        return b
    }

    /// Drapes local geometry on the terrain: world y = terrain(x, z) + local y + `lift`,
    /// after transforming x/z by `transform` (which should have no tilt).
    static func drape(_ g: MeshGeometry, _ transform: simd_float4x4, lift: Float, _ terrain: LunarTerrain, faceted: Bool = true) -> MeshGeometry {
        var out = g.transformed(by: transform)
        let base = transform.columns.3.y
        for i in out.vertices.indices {
            var p = out.vertices[i].position
            p.y = terrain.height(x: p.x, z: p.z) + (p.y - base) + lift
            out.vertices[i].position = p
        }
        // The slope tilts the normals: recompute from the draped shape (flat facets for foil).
        if faceted { return facet(out) }
        recomputeNormals(&out, weld: 1e-5)
        return out
    }
}
