import DemoKit
import Nightfall
import simd

/// The colours Flavin's lamps came in: what the lamp makers sold.
enum Lamp: CaseIterable {
    case pink, red, yellow, green, blue, daylight, coolWhite

    /// Linear Rec.709, normalised.
    var color: SIMD3<Float> {
        switch self {
        case .pink: return SIMD3(1.0, 0.20, 0.46)
        case .red: return SIMD3(1.0, 0.035, 0.02)
        case .yellow: return SIMD3(1.0, 0.72, 0.05)
        case .green: return SIMD3(0.10, 1.0, 0.22)
        case .blue: return SIMD3(0.09, 0.24, 1.0)
        case .daylight: return SIMD3(0.78, 0.90, 1.0)
        case .coolWhite: return SIMD3(1.0, 0.93, 0.80)
        }
    }

    /// Luminance of the tube's surface (nits). Green and the whites are the
    /// efficient phosphors; blue and above all red give much less light.
    var nits: Float {
        switch self {
        case .pink: return 6500
        case .red: return 2600
        case .yellow: return 7500
        case .green: return 9000
        case .blue: return 4200
        case .daylight: return 8500
        case .coolWhite: return 9000
        }
    }
}

/// Fluorescent fixtures and the works made of them.
///
/// A fixture is the commercial strip light: a white enamelled steel pan with a
/// lamp holder at each end and one T12 tube (38 mm) in front of it. Every work
/// gets area lights for the light it gives (far fewer than it has tubes) and
/// emissive tubes for what the eye sees.
struct FlavinBuilder {
    static let tubeRadius: Float = 0.019
    static let panWidth: Float = 0.105
    static let panDepth: Float = 0.045
    /// From the surface a fixture is mounted on to the tube's axis.
    static let standoff: Float = panDepth + 0.012 + tubeRadius
    /// Nominal lengths: 2, 4, 6 and 8 feet.
    static func length(feet: Int) -> Float { Float(feet) * 0.305 }

    private(set) var fixtures = MeshGeometry()
    private(set) var tubes: [Lamp: MeshGeometry] = [:]
    private(set) var lights: [AreaLight] = []
    /// Plan footprints of the works that stand on the floor, for the walk map:
    /// segment ends, the height they reach and the floor they stand on.
    private(set) var barriers: [(a: SIMD2<Float>, b: SIMD2<Float>, bottom: Float, top: Float)] = []

    /// One fixture with its tube along a→b, the tube on the `out` side of the pan.
    mutating func fixture(from a: SIMD3<Float>, to b: SIMD3<Float>, out: SIMD3<Float>, lamp: Lamp) {
        let u = simd_normalize(b - a)
        let o = simd_normalize(out - u * simd_dot(out, u))
        let w = simd_cross(u, o)
        let len = simd_length(b - a)
        func box(_ size: SIMD3<Float>, _ centre: SIMD3<Float>) -> MeshGeometry {
            let m = simd_float4x4(columns: (SIMD4(u, 0), SIMD4(o, 0), SIMD4(w, 0), SIMD4(centre, 1)))
            return MeshBuilder.box(size: size).transformed(by: m)
        }
        let mid = (a + b) * 0.5
        fixtures.append(box(SIMD3(len, Self.panDepth, Self.panWidth), mid - o * (Self.tubeRadius + 0.012 + Self.panDepth / 2)))
        for end in [a + u * 0.018, b - u * 0.018] {
            fixtures.append(box(SIMD3(0.036, 0.05, 0.046), end - o * 0.012))
        }
        tubes[lamp, default: MeshGeometry()].append(Shapes.cylinder(from: a + u * 0.036, to: b - u * 0.036, radius: Self.tubeRadius, segments: 12))
    }

    /// The light of `tubeLength` metres of `lamp` tube, given off by one tube light along a→b.
    mutating func light(from a: SIMD3<Float>, to b: SIMD3<Float>, lamp: Lamp, tubeLength: Float, radius: Float = FlavinBuilder.tubeRadius,
                        range: Float) {
        let x = simd_normalize(b - a)
        var y = simd_cross(SIMD3(0, 1, 0), x)
        if simd_length_squared(y) < 1e-6 { y = simd_cross(SIMD3(0, 0, 1), x) }
        y = simd_normalize(y)
        let z = simd_cross(x, y)
        let len = simd_length(b - a)
        let transform = simd_float4x4(columns: (SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4((a + b) * 0.5, 1)))
        // Same flux from a different cylinder: luminance scales with the ratio of the emitting areas.
        let scale = (tubeLength * Self.tubeRadius) / (len * radius)
        lights.append(AreaLight(shape: .tube(length: len, radius: radius), transform: transform, color: lamp.color,
                                luminance: lamp.nits * scale, range: range, shadowMode: .cached, volumetric: false))
    }

    // MARK: Works

    /// The work in every bay of the ramp: four eight-foot tubes of one colour,
    /// upright side by side on the back wall, from the floor.
    mutating func bayRow(turn: Int, bay: Int, lamp: Lamp) {
        let R = Rotunda.self
        let theta = R.bayCentre(bay)
        let total = Float(turn) * 2 * .pi + theta
        let y0 = R.rampY(total) + 0.06
        let up = R.wallUp(theta), n = R.wallNormal(theta), side = R.tangent(theta)
        let foot = R.point(r: R.wallRadius(y0), theta: theta, y: y0) + n * Self.standoff
        let len = Self.length(feet: 8)
        let count = 4
        for i in 0..<count {
            let a = foot + side * ((Float(i) - Float(count - 1) / 2) * 0.13)
            fixture(from: a, to: a + up * len, out: n, lamp: lamp)
        }
        light(from: foot + n * 0.02 + up * 0.04, to: foot + n * 0.02 + up * (len - 0.04), lamp: lamp, tubeLength: Float(count) * (len - 0.08),
              radius: 0.06, range: 10)
    }

    /// The column in the middle of the void, floor to dome: tiers of four
    /// pink eight-foot tubes round a steel post.
    mutating func column(tiers: Int, lamp: Lamp = .pink) {
        let len = Self.length(feet: 8)
        let post: Float = 0.07
        for tier in 0..<tiers {
            let y0 = 0.05 + Float(tier) * len
            for k in 0..<4 {
                let a = Float(k) * .pi / 2 + .pi / 4
                let o = SIMD3<Float>(cos(a), 0, sin(a))
                let base = o * (post + Self.standoff) + SIMD3(0, y0, 0)
                fixture(from: base, to: base + SIMD3(0, len, 0), out: o, lamp: lamp)
            }
        }
        // One light for every two tiers: the column is far from everything it lights.
        for pair in 0..<((tiers + 1) / 2) {
            let n = min(2, tiers - pair * 2)
            let y0 = 0.05 + Float(pair * 2) * len
            light(from: SIMD3(0, y0 + 0.04, 0), to: SIMD3(0, y0 + Float(n) * len - 0.04, 0), lamp: lamp, tubeLength: Float(4 * n) * (len - 0.08),
                  radius: 0.17, range: 34)
        }
        let h = Float(tiers) * len + 0.05
        fixtures.append(MeshBuilder.box(size: SIMD3(post * 2, h, post * 2), center: SIMD3(0, h / 2, 0)))
        fixtures.append(MeshBuilder.box(size: SIMD3(0.5, 0.03, 0.5), center: SIMD3(0, 0.015, 0)))
    }

    /// After "monument" for V. Tatlin: seven cool white tubes side by side,
    /// stepping down from an eight-foot one in the middle. On the wall round the rotunda floor.
    mutating func monument(theta: Float) {
        let R = Rotunda.self
        let n = -R.radial(theta), side = R.tangent(theta)
        let wall = R.point(r: R.voidEdge(theta), theta: theta, y: 0.12) + n * Self.standoff
        let feet = [2, 4, 6, 8, 6, 4, 2]
        var total: Float = 0
        for (i, f) in feet.enumerated() {
            let a = wall + side * (Float(i - 3) * 0.118)
            fixture(from: a, to: a + SIMD3(0, Self.length(feet: f), 0), out: n, lamp: .coolWhite)
            total += Self.length(feet: f) - 0.08
        }
        light(from: wall + n * 0.03 + SIMD3(0, 0.1, 0), to: wall + n * 0.03 + SIMD3(0, 1.9, 0), lamp: .coolWhite, tubeLength: total, radius: 0.12, range: 16)
    }

    /// After "the diagonal of May 25, 1963": one yellow eight-foot tube at 45° on the wall.
    mutating func diagonal(theta: Float) {
        let R = Rotunda.self
        let len = Self.length(feet: 8)
        let half = len * 0.5 * 0.7071
        let dTheta = half / R.voidEdge(theta)
        func onWall(_ t: Float, _ y: Float) -> SIMD3<Float> { R.point(r: R.voidEdge(t), theta: t, y: y) - R.radial(t) * Self.standoff }
        let a = onWall(theta - dTheta, 0.55), b = onWall(theta + dTheta, 0.55 + 2 * half)
        fixture(from: a, to: b, out: -R.radial(theta), lamp: .yellow)
        let u = simd_normalize(b - a)
        light(from: a + u * 0.04, to: b - u * 0.04, lamp: .yellow, tubeLength: len - 0.08, range: 14)
    }

    /// After the green barriers: square frames of four-foot tubes standing in a row across the floor.
    mutating func barrier(from start: SIMD3<Float>, to end: SIMD3<Float>, lamp: Lamp = .green) {
        let module = Self.length(feet: 4)
        let dir = simd_normalize(end - start)
        let count = max(1, Int((simd_length(end - start) / module).rounded()))
        let side = simd_cross(SIMD3(0, 1, 0), dir)
        let low: Float = 0.07, high = low + module
        var tubeTotal: Float = 0
        for i in 0...count {
            let p = start + dir * (Float(i) * module)
            fixture(from: p + SIMD3(0, low, 0), to: p + SIMD3(0, high, 0), out: i % 2 == 0 ? side : -side, lamp: lamp)
            tubeTotal += module - 0.08
            guard i < count else { continue }
            let q = p + dir * module
            fixture(from: p + SIMD3(0, low, 0) + dir * 0.06, to: q + SIMD3(0, low, 0) - dir * 0.06, out: SIMD3(0, 1, 0), lamp: lamp)
            fixture(from: p + SIMD3(0, high, 0) + dir * 0.06, to: q + SIMD3(0, high, 0) - dir * 0.06, out: i % 2 == 0 ? -side : side, lamp: lamp)
            tubeTotal += 2 * (module - 0.2)
        }
        let stop = start + dir * (Float(count) * module)
        // Two lights, one for each half of the row, at mid height.
        let mid = (start + stop) * 0.5, lift = SIMD3<Float>(0, (low + high) / 2, 0)
        light(from: start + lift + dir * 0.1, to: mid + lift - dir * 0.05, lamp: lamp, tubeLength: tubeTotal / 2, radius: 0.1, range: 16)
        light(from: mid + lift + dir * 0.05, to: stop + lift - dir * 0.1, lamp: lamp, tubeLength: tubeTotal / 2, radius: 0.1, range: 16)
        barriers.append((SIMD2(start.x, start.z), SIMD2(stop.x, stop.z), start.y, start.y + high + 0.05))
    }

    // MARK: Into the scene

    func add(to scene: Scene) {
        var enamel = Material(name: "fixture enamel", baseColor: SIMD3(0.86, 0.86, 0.84), roughness: 0.45)
        enamel.doubleSided = false
        let enamelID = scene.add(enamel)
        // Fixtures and tubes cast no shadows: each work's light sits inside its
        // own tubes, and a pan a few centimetres away would black out the wall.
        let flags: InstanceFlags = [.rayTraced, .isStatic, .visible]
        let pans = scene.add(fixtures.mesh(name: "fixtures", material: enamelID))
        scene.addInstance(of: pans, flags: flags, name: "fixtures")
        for lamp in Lamp.allCases {
            guard let g = tubes[lamp] else { continue }
            let id = scene.add(Material.emissive(name: "tube \(lamp)", color: lamp.color, nits: lamp.nits))
            scene.addInstance(of: scene.add(g.mesh(name: "tubes \(lamp)", material: id)), flags: flags, name: "tubes \(lamp)")
        }
        for l in lights { scene.add(l) }
    }
}

/// What hangs where.
enum Exhibition {
    /// The four colours that go round the ramp, one to a bay, shifting by one bay on every turn.
    static let rampColours: [Lamp] = [.pink, .yellow, .green, .blue]

    static func lamp(turn: Int, bay: Int) -> Lamp { rampColours[(bay + turn) % rampColours.count] }

    static let monumentAngle: Float = 268 * .pi / 180
    static let diagonalAngle: Float = 236 * .pi / 180
    static let columnTiers = 10
    /// The barrier crosses the east side of the rotunda floor.
    static let barrierStart = Rotunda.point(r: 5.6, theta: 22 * .pi / 180, y: 0)
    static let barrierEnd = Rotunda.point(r: 5.6, theta: 98 * .pi / 180, y: 0)

    static func build() -> FlavinBuilder {
        var f = FlavinBuilder()
        for turn in 0..<Rotunda.turns {
            for bay in 0..<Rotunda.bays { f.bayRow(turn: turn, bay: bay, lamp: lamp(turn: turn, bay: bay)) }
        }
        f.column(tiers: columnTiers)
        f.monument(theta: monumentAngle)
        f.diagonal(theta: diagonalAngle)
        f.barrier(from: barrierStart, to: barrierEnd)
        return f
    }
}
