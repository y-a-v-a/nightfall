import DemoKit
import simd

/// The rotunda on foot: the ground floor, and the ramp from its foot to the top.
///
/// The ramp winds over itself, so the map has storeys (`WalkWorld.storeys`):
/// under a plan point lie the rotunda floor or the entrance, and up to six
/// turns of the ramp. A walker stays on the turn they are on and gets from
/// one to the next only by walking round. Parapets and the outer wall are the
/// edges of the ground; web walls, the lift core and the works that stand on
/// the floor are obstacles.
enum GuggenheimWalk {
    /// Kept between the body's middle and the walls that bound the ground.
    static let margin: Float = 0.34
    /// The tubes on the bays' back walls stand off the wall.
    static let wallClearance: Float = 0.46

    /// Every standing surface under a plan point, lowest first.
    static func surfaces(at p: SIMD2<Float>) -> [Float] {
        let R = Rotunda.self
        let r = simd_length(p), theta = R.angle(of: p)
        let edge = R.voidEdge(theta)
        var out: [Float] = []
        // The rotunda floor inside the parapet band, and the entrance under the high end of the first turn.
        let inEntrance = theta > R.entranceStart + (margin + 0.3) / max(r, 1)
        if r < edge - margin || (inEntrance && r < R.wallRadiusAtGround - margin) { out.append(0) }
        if r > edge + R.parapetThickness + margin {
            for turn in 0..<R.turns {
                let y = R.rampY(Float(turn) * 2 * .pi + theta)
                if r < R.wallRadius(y) - wallClearance { out.append(y) }
            }
        }
        return out
    }

    static func world(exhibition: FlavinBuilder) -> WalkWorld {
        let R = Rotunda.self
        var obstacles: [WalkWorld.Obstacle] = []
        func plan(_ r: Float, _ theta: Float) -> SIMD2<Float> { SIMD2(r * cos(theta), -r * sin(theta)) }

        for w in RotundaBuilder.webPositions() {
            let y0 = R.rampY(w.total), y1 = R.ceilingY(over: w.total)
            obstacles.append(.wall(from: plan(R.webInnerRadius(y0), w.total), to: plan(R.wallRadius(y1) + 0.3, w.total),
                                   thickness: R.webThickness, bottom: y0 - 0.06, top: y1))
        }
        // The lift core, through every turn.
        obstacles.append(.rect(min: SIMD2(-R.wallRadius(R.ceilingY) - 0.5, -R.coreHalfWidth), max: SIMD2(-R.coreFaceRadius, R.coreHalfWidth)))
        // The parapet across the top of the ramp.
        let endY = R.rampY(R.totalEnd)
        obstacles.append(.rect(min: SIMD2(R.voidRadius, 0), max: SIMD2(R.wallRadius(endY) + 0.5, R.parapetThickness),
                               bottom: endY - R.slab, top: endY + R.parapetHeight))
        // The column and the barrier.
        obstacles.append(.circle(SIMD2(0, 0), radius: 0.28))
        for b in exhibition.barriers {
            obstacles.append(.wall(from: b.a, to: b.b, thickness: 0.16, bottom: b.bottom, top: b.top))
        }

        var body = WalkWorld.Body()
        body.radius = 0.28
        let start = plan(10.6, 335 * .pi / 180)
        let toCentre = -simd_normalize(start)
        var world = WalkWorld(ground: { surfaces(at: $0).first }, obstacles: obstacles, body: body, start: start,
                              startYaw: atan2(-toCentre.x, -toCentre.y))
        world.storeys = { p, y in surfaces(at: p).last { $0 <= y } }
        return world
    }
}
