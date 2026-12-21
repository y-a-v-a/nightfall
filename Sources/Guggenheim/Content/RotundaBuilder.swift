import DemoKit
import Nightfall
import simd

/// The building: the ramp with its parapet, the leaning outer wall, the web
/// walls between the bays, the lift core, the ground floor and the glass dome.
enum RotundaBuilder {
    struct Materials {
        var plaster: MaterialID
        var terrazzo: MaterialID
        var glass: MaterialID
        var bronze: MaterialID
    }

    static func makeMaterials(scene: Scene) -> Materials {
        var plaster = Material(name: "plaster", baseColor: SIMD3(0.80, 0.79, 0.76), roughness: 0.92)
        plaster.doubleSided = false
        var terrazzo = Material(name: "terrazzo", baseColor: SIMD3(1, 1, 1), roughness: 0.32)
        terrazzo.baseColorTexture = scene.add(terrazzoTexture())
        // The dome at night: black glass that mirrors the room below.
        let glass = Material(name: "dome glass", baseColor: SIMD3(0.012, 0.014, 0.018), roughness: 0.05)
        let bronze = Material(name: "bronze", baseColor: SIMD3(0.30, 0.22, 0.13), metallic: 1, roughness: 0.38)
        return Materials(plaster: scene.add(plaster), terrazzo: scene.add(terrazzo), glass: scene.add(glass), bronze: scene.add(bronze))
    }

    /// Terrazzo scale: texture repeats per metre.
    static let terrazzoScale: Float = 1 / 1.6

    static func build(scene: Scene, materials m: Materials) {
        var batch = MeshBatch()
        ramp(&batch, m)
        webs(&batch, m)
        core(&batch, m)
        groundFloor(&batch, m)
        roof(&batch, m)
        batch.addInstance(to: scene, name: "rotunda")
    }

    private static let up = SIMD3<Float>(0, 1, 0)
    private static func inward(_ p: SIMD3<Float>) -> SIMD3<Float> { -SIMD3(p.x, 0, p.z) }
    private static func outward(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3(p.x, 0, p.z) }

    // MARK: Ramp

    private static func ramp(_ batch: inout MeshBatch, _ m: Materials) {
        let R = Rotunda.self
        let all = Sweep.stations(from: 0, to: R.totalEnd)
        let inner: (Float) -> Float = { R.voidEdge($0) }

        // Floor.
        batch.add(Sweep.strip(all, facing: { _ in up }, planarUV: terrazzoScale) { t in
            let y = R.rampY(t)
            return (R.point(r: inner(t) + R.parapetThickness, theta: t, y: y), R.point(r: R.wallRadius(y), theta: t, y: y))
        }, m.terrazzo)

        // Underside: the ceiling of the turn below. Under the first turn it starts at the entrance.
        let under = Sweep.stations(from: R.entranceStart, to: R.totalEnd)
        batch.add(Sweep.strip(under, facing: { _ in -up }) { t in
            let y = R.rampY(t) - R.slab
            return (R.point(r: inner(t), theta: t, y: y), R.point(r: R.wallRadius(y), theta: t, y: y))
        }, m.plaster)

        // The band the void sees: slab edge and parapet in one face. Round the
        // solid part of the first turn it comes down to the floor.
        func bandBottom(_ t: Float) -> Float { t < R.entranceStart ? 0 : R.rampY(t) - R.slab }
        // Split where the bottom jumps, so the two parts do not share a slanted quad.
        for part in [Sweep.stations(from: 0, to: R.entranceStart), under] {
            let solid = part.last! <= R.entranceStart + 1e-4
            batch.add(Sweep.strip(part, facing: inward) { t in
                (R.point(r: inner(t), theta: t, y: solid ? 0 : bandBottom(t)), R.point(r: inner(t), theta: t, y: R.rampY(t) + R.parapetHeight))
            }, m.plaster)
        }
        // Parapet top and the face towards the ramp.
        batch.add(Sweep.strip(all, facing: { _ in up }) { t in
            let y = R.rampY(t) + R.parapetHeight
            return (R.point(r: inner(t), theta: t, y: y), R.point(r: inner(t) + R.parapetThickness, theta: t, y: y))
        }, m.plaster)
        batch.add(Sweep.strip(all, facing: outward) { t in
            let r = inner(t) + R.parapetThickness
            return (R.point(r: r, theta: t, y: R.rampY(t)), R.point(r: r, theta: t, y: R.rampY(t) + R.parapetHeight))
        }, m.plaster)

        // Outer wall, floor to ceiling. The top turn's goes up to the flat ceiling.
        let lastTurn = R.totalEnd - 2 * .pi
        for part in [Sweep.stations(from: 0, to: lastTurn), Sweep.stations(from: lastTurn, to: R.totalEnd)] {
            let top: (Float) -> Float = part.first! >= lastTurn - 1e-4 ? { _ in R.ceilingY } : { R.rampY($0) + R.pitch - R.slab }
            batch.add(Sweep.strip(part, facing: inward) { t in
                let y0 = R.rampY(t), y1 = top(t)
                return (R.point(r: R.wallRadius(y0), theta: t, y: y0), R.point(r: R.wallRadius(y1), theta: t, y: y1))
            }, m.plaster)
        }

        // The top of the ramp: the slab's end and a parapet across it.
        let endY = R.rampY(R.totalEnd)
        batch.add(Sweep.radialBox(theta: 0, r0: R.voidRadius, r1: R.wallRadius(endY + R.parapetHeight) + 0.2, y0: endY - R.slab,
                                  y1: endY + R.parapetHeight, thickness: R.parapetThickness, offset: -R.parapetThickness / 2), m.plaster)
        // The wall that closes the solid part under the first turn, at the entrance.
        let closeY = R.rampY(R.entranceStart) - R.slab
        batch.add(Sweep.radialBox(theta: R.entranceStart, r0: R.voidRadius, r1: R.wallRadius(closeY) + 0.2, y0: 0, y1: closeY + 0.05,
                                  thickness: 0.3, offset: -0.15), m.plaster)
    }

    // MARK: Web walls and core

    /// Where the web walls stand: every bay boundary on every turn but the one the lift core takes.
    static func webPositions() -> [(turn: Int, bay: Int, total: Float)] {
        var out: [(Int, Int, Float)] = []
        for turn in 0..<Rotunda.turns {
            for bay in 0..<Rotunda.bays where bay != Rotunda.coreBay {
                out.append((turn, bay, Float(turn) * 2 * .pi + Float(bay) * Rotunda.bayAngle))
            }
        }
        return out
    }

    private static func webs(_ batch: inout MeshBatch, _ m: Materials) {
        let R = Rotunda.self
        for w in webPositions() {
            let y0 = R.rampY(w.total), y1 = R.ceilingY(over: w.total)
            batch.add(Sweep.radialBox(theta: w.total, r0: R.webInnerRadius(y0), r1: R.wallRadius(y1) + 0.3, y0: y0 - 0.06, y1: y1 + 0.05,
                                      thickness: R.webThickness), m.plaster)
        }
    }

    private static func core(_ batch: inout MeshBatch, _ m: Materials) {
        let R = Rotunda.self
        batch.add(Sweep.radialBox(theta: R.coreAngle, r0: R.coreFaceRadius, r1: R.wallRadius(R.ceilingY) + 0.5, y0: 0, y1: R.ceilingY,
                                  thickness: R.coreHalfWidth * 2), m.plaster)
        // Lift doors on every turn.
        for turn in 0..<R.turns {
            let y = R.rampY(Float(turn) * 2 * .pi + R.coreAngle)
            for side: Float in [-1, 1] {
                batch.add(Sweep.radialBox(theta: R.coreAngle, r0: R.coreFaceRadius - 0.015, r1: R.coreFaceRadius + 0.01, y0: y + 0.02, y1: y + 2.15,
                                          thickness: 1.1, offset: side * 0.95), m.bronze)
            }
        }
    }

    // MARK: Ground floor

    private static func groundFloor(_ batch: inout MeshBatch, _ m: Materials) {
        let R = Rotunda.self
        // The rotunda floor, out to the foot of the parapet band.
        batch.add(Sweep.strip(Sweep.stations(from: 0, to: 2 * .pi), facing: { _ in up }, planarUV: terrazzoScale) { t in
            (SIMD3(0, 0, 0), R.point(r: R.voidEdge(t) + 0.02, theta: t, y: 0))
        }, m.terrazzo)
        // The entrance, under the high end of the first turn.
        let entrance = Sweep.stations(from: R.entranceStart, to: 2 * .pi)
        batch.add(Sweep.strip(entrance, facing: { _ in up }, planarUV: terrazzoScale) { t in
            (R.point(r: R.voidEdge(t), theta: t, y: 0), R.point(r: R.wallRadiusAtGround, theta: t, y: 0))
        }, m.terrazzo)
        batch.add(Sweep.strip(entrance, facing: inward) { t in
            let top = R.rampY(t) - R.slab
            return (R.point(r: R.wallRadiusAtGround, theta: t, y: 0), R.point(r: R.wallRadius(top), theta: t, y: top))
        }, m.plaster)
        // The doors to the street: dark at night.
        let doorAngle = (R.entranceStart + 2 * .pi) / 2
        batch.add(Sweep.radialBox(theta: doorAngle, r0: R.wallRadiusAtGround - 0.02, r1: R.wallRadiusAtGround + 0.4, y0: 0.02, y1: 2.25,
                                  thickness: 3.6), m.glass)
    }

    // MARK: Ceiling and dome

    static let domeSpringY: Float = Rotunda.ceilingY + 0.9
    static let domeRise: Float = 3.2

    /// Height of the dome's glass at a plan radius.
    static func domeY(_ r: Float) -> Float {
        let a = Rotunda.voidRadius, h = domeRise
        let big = (a * a + h * h) / (2 * h)
        return domeSpringY + h - big + (big * big - r * r).squareRoot()
    }

    private static func roof(_ batch: inout MeshBatch, _ m: Materials) {
        let R = Rotunda.self
        let round = Sweep.stations(from: 0, to: 2 * .pi)
        // Flat ceiling over the top turn.
        batch.add(Sweep.strip(round, facing: { _ in -up }) { t in
            (R.point(r: R.voidRadius, theta: t, y: R.ceilingY), R.point(r: R.wallRadius(R.ceilingY), theta: t, y: R.ceilingY))
        }, m.plaster)
        // The drum the dome stands on.
        batch.add(Sweep.strip(round, facing: inward) { t in
            (R.point(r: R.voidRadius, theta: t, y: R.ceilingY), R.point(r: R.voidRadius, theta: t, y: domeSpringY))
        }, m.plaster)

        // Glass in flat rings, twelve to a round, like panes.
        let rings: [Float] = [R.voidRadius, 7.0, 5.2, 3.5, 1.9, 0]
        let panes = Sweep.stations(from: 0, to: 2 * .pi, step: R.bayAngle / 2)
        for i in 0..<(rings.count - 1) {
            batch.add(Sweep.strip(panes, facing: { _ in -up }) { t in
                (R.point(r: rings[i], theta: t, y: domeY(rings[i])), R.point(r: max(rings[i + 1], 0.001), theta: t, y: domeY(rings[i + 1])))
            }, m.glass)
        }
        // Ribs under the glass: twelve from the drum to the eye, and a ring at every pane edge.
        let rib = Shapes.rectProfile(width: 0.16, height: 0.34)
        let mullion = Shapes.rectProfile(width: 0.07, height: 0.12)
        func under(_ r: Float, _ theta: Float, _ drop: Float) -> SIMD3<Float> { R.point(r: r, theta: theta, y: domeY(r) - drop) }
        for k in 0..<R.bays {
            let theta = Float(k) * R.bayAngle
            let steps = 10
            for s in 0..<steps {
                let r0 = R.voidRadius + (rings[4] - R.voidRadius) * Float(s) / Float(steps)
                let r1 = R.voidRadius + (rings[4] - R.voidRadius) * Float(s + 1) / Float(steps)
                batch.add(Shapes.extrude(profile: rib, from: under(r0, theta, 0.17), to: under(r1, theta, 0.17)), m.plaster)
            }
            // A thinner bar halfway between the ribs, in the outer rings only.
            let half = theta + R.bayAngle / 2
            for (r0, r1) in [(rings[0], rings[1]), (rings[1], rings[2])] {
                batch.add(Shapes.extrude(profile: mullion, from: under(r0, half, 0.06), to: under(r1, half, 0.06)), m.plaster)
            }
        }
        for r in rings[1...4] {
            let n = r > 4 ? 48 : 24
            for s in 0..<n {
                let a = Float(s) / Float(n) * 2 * .pi, b = Float(s + 1) / Float(n) * 2 * .pi
                batch.add(Shapes.extrude(profile: r == rings[4] ? rib : mullion, from: under(r, a, r == rings[4] ? 0.17 : 0.06),
                                         to: under(r, b, r == rings[4] ? 0.17 : 0.06)), m.plaster)
            }
        }
    }

    // MARK: Terrazzo

    /// Speckled terrazzo, tileable: marble chips in a warm grey binder.
    static func terrazzoTexture() -> TextureAsset {
        let cells = 72
        let chipColors: [SIMD3<Float>] = [
            SIMD3(0.78, 0.76, 0.70), SIMD3(0.70, 0.66, 0.58), SIMD3(0.30, 0.29, 0.28), SIMD3(0.55, 0.47, 0.36),
            SIMD3(0.84, 0.82, 0.78), SIMD3(0.46, 0.44, 0.42),
        ]
        return TextureGen.color(name: "terrazzo", width: 1024) { u, v in
            let x = u * Float(cells), y = v * Float(cells)
            let cx = Int(x.rounded(.down)), cy = Int(y.rounded(.down))
            var best: Float = 9, pick = 0, size: Float = 0
            for dy in -1...1 {
                for dx in -1...1 {
                    let ix = (cx + dx + cells) % cells, iy = (cy + dy + cells) % cells
                    let px = Float(cx + dx) + Hash.unit(ix, iy, 1), py = Float(cy + dy) + Hash.unit(ix, iy, 2)
                    // Chips are angular: measure with a turned box distance.
                    let a = Hash.unit(ix, iy, 3) * .pi
                    let ex = (x - px) * cos(a) + (y - py) * sin(a), ey = -(x - px) * sin(a) + (y - py) * cos(a)
                    let d = max(abs(ex), abs(ey) * (1 + Hash.unit(ix, iy, 6)))
                    if d < best { best = d; pick = Int(Hash.unit(ix, iy, 4) * 5.999); size = 0.12 + 0.34 * Hash.unit(ix, iy, 5) }
                }
            }
            let fine = Noise.tileableFBM(u * 64, v * 64, period: 64, octaves: 3, seed: 7)
            var c = SIMD3<Float>(0.60, 0.58, 0.54) * (0.94 + 0.12 * fine)
            if best < size { c = chipColors[pick] * (0.96 + 0.08 * fine) }
            return SIMD4(c, 1)
        }
    }
}
