import Foundation
import simd

/// What a scene tells the window about walking in it: where a person can
/// stand, what they bump into, and how they move there (`SceneProvider.makeWalkWorld`).
///
/// The model is a plan view. `ground` gives the height of the surface under a
/// plan point (world X, Z), or nil where nobody can stand (water, beyond a
/// terrace edge, outside the scene). Obstacles are vertical prisms on top of
/// that: circles and rotated boxes in plan, each with a bottom and a top in
/// world Y, so a walker can pass under a roof or over a kerb.
///
/// Keep the map coarse and closed: a wall should be at least 0.1 m thick, and
/// a gap a person is meant to pass needs to be wider than `2 * radius`.
package struct WalkWorld {
    package enum Shape {
        /// Plan circle (a column, a rock, a tree trunk).
        case circle(center: SIMD2<Float>, radius: Float)
        /// Plan rectangle with half sizes along its own axes, turned by `angle`
        /// radians about +Y (0 = axes along world X and Z).
        case box(center: SIMD2<Float>, halfSize: SIMD2<Float>, angle: Float)
    }

    package struct Obstacle {
        package var shape: Shape
        /// World Y range the obstacle fills. A walker collides with it when
        /// their body, from `stepHeight` above the feet to the top of the head,
        /// overlaps this range.
        package var bottom: Float
        package var top: Float

        package init(_ shape: Shape, bottom: Float = -.infinity, top: Float = .infinity) {
            self.shape = shape
            self.bottom = bottom
            self.top = top
        }

        /// Axis-aligned box from two plan corners.
        package static func rect(min a: SIMD2<Float>, max b: SIMD2<Float>, bottom: Float = -.infinity,
                                 top: Float = .infinity) -> Obstacle {
            Obstacle(.box(center: (a + b) * 0.5, halfSize: simd_abs(b - a) * 0.5, angle: 0), bottom: bottom, top: top)
        }

        /// A wall from `a` to `b` in plan, `thickness` wide.
        package static func wall(from a: SIMD2<Float>, to b: SIMD2<Float>, thickness: Float, bottom: Float = -.infinity,
                                 top: Float = .infinity) -> Obstacle {
            let d = b - a
            return Obstacle(.box(center: (a + b) * 0.5, halfSize: SIMD2(simd_length(d) * 0.5, thickness * 0.5),
                                 angle: atan2(d.y, d.x)), bottom: bottom, top: top)
        }

        package static func circle(_ center: SIMD2<Float>, radius: Float, bottom: Float = -.infinity,
                                   top: Float = .infinity) -> Obstacle {
            Obstacle(.circle(center: center, radius: radius), bottom: bottom, top: top)
        }

        /// Radius of the circle around `center` that holds the whole shape.
        var boundingRadius: Float {
            switch shape {
            case .circle(_, let r): return r
            case .box(_, let h, _): return simd_length(h)
            }
        }

        var center: SIMD2<Float> {
            switch shape {
            case .circle(let c, _): return c
            case .box(let c, _, _): return c
            }
        }
    }

    /// How a person moves in this world.
    package struct Body {
        /// Eye above the feet (m).
        package var eyeHeight: Float = 1.62
        /// Top of the head above the feet (m).
        package var height: Float = 1.75
        /// Plan radius of the body (m).
        package var radius: Float = 0.28
        /// The highest ledge the walker steps onto without jumping (m).
        package var stepHeight: Float = 0.3
        package var walkSpeed: Float = 1.5
        package var runSpeed: Float = 4.5
        /// Upward speed at the start of a jump (m/s).
        package var jumpSpeed: Float = 2.8
        /// Gravity (m/s²).
        package var gravity: Float = 9.81
        /// How quickly the walker reaches the wanted speed on the ground and in the air (1/s).
        package var groundResponse: Float = 9
        package var airResponse: Float = 1

        package init() {}
    }

    /// Height of the standing surface under a plan point, or nil where nobody can stand.
    package var ground: (SIMD2<Float>) -> Float?
    /// For scenes with floors above one another (a ramp winding over itself):
    /// the highest standing surface under a plan point that is not above
    /// height `y`, or nil when there is none. When set, a walker asks this
    /// with the height of their feet plus a step, so they stay on their own
    /// floor; `ground` is then the lowest floor (the plan text, `--stand`).
    package var storeys: ((SIMD2<Float>, Float) -> Float?)?
    package private(set) var obstacles: [Obstacle]
    package var body: Body
    /// Where a walk starts when the camera is not above walkable ground: plan
    /// position and yaw (radians, as `Camera.setYawPitch`).
    package var start: SIMD2<Float>
    package var startYaw: Float

    private let cell: Float = 2
    private var grid: [SIMD2<Int32>: [Int32]] = [:]

    package init(ground: @escaping (SIMD2<Float>) -> Float?, obstacles: [Obstacle], body: Body = Body(),
                 start: SIMD2<Float>, startYaw: Float = 0) {
        self.ground = ground
        self.obstacles = obstacles
        self.body = body
        self.start = start
        self.startYaw = startYaw
        for (i, o) in obstacles.enumerated() {
            let r = o.boundingRadius
            let a = key(o.center - SIMD2(r, r)), b = key(o.center + SIMD2(r, r))
            for z in a.y...b.y {
                for x in a.x...b.x { grid[SIMD2(x, z), default: []].append(Int32(i)) }
            }
        }
    }

    /// The standing surface under `p` for someone whose feet could be as high as `y`.
    package func ground(_ p: SIMD2<Float>, below y: Float) -> Float? {
        if let storeys { return storeys(p, y) }
        return ground(p)
    }

    private func key(_ p: SIMD2<Float>) -> SIMD2<Int32> {
        SIMD2(Int32((p.x / cell).rounded(.down)), Int32((p.y / cell).rounded(.down)))
    }

    /// Moves a plan circle of the body's radius out of every obstacle that
    /// overlaps the body standing with its feet at `feetY`.
    package func pushOut(_ p: SIMD2<Float>, feetY: Float) -> SIMD2<Float> {
        var p = p
        let r = body.radius
        let low = feetY + body.stepHeight, high = feetY + body.height
        // A push out of one obstacle can move the circle into its neighbour: a few rounds settle a corner.
        for _ in 0..<4 {
            var moved = false
            let a = key(p - SIMD2(r, r)), b = key(p + SIMD2(r, r))
            for z in a.y...b.y {
                for x in a.x...b.x {
                    guard let list = grid[SIMD2(x, z)] else { continue }
                    for i in list {
                        let o = obstacles[Int(i)]
                        guard o.top > low, o.bottom < high else { continue }
                        if let q = Self.separate(p, radius: r, from: o.shape) {
                            p = q
                            moved = true
                        }
                    }
                }
            }
            if !moved { break }
        }
        return p
    }

    /// True if a body standing with its feet at `feetY` overlaps an obstacle at `p`.
    package func isBlocked(_ p: SIMD2<Float>, feetY: Float) -> Bool {
        simd_distance(pushOut(p, feetY: feetY), p) > 1e-4
    }

    /// The circle's centre moved just outside `shape`, or nil if they do not overlap.
    static func separate(_ p: SIMD2<Float>, radius r: Float, from shape: Shape) -> SIMD2<Float>? {
        switch shape {
        case .circle(let c, let cr):
            let d = p - c
            let dist = simd_length(d), need = r + cr
            guard dist < need else { return nil }
            // Standing exactly on the centre: any direction is as good as another.
            let n = dist > 1e-5 ? d / dist : SIMD2<Float>(1, 0)
            return c + n * need
        case .box(let c, let h, let angle):
            let ca = cos(angle), sa = sin(angle)
            let d = p - c
            // Into the box's own frame.
            let l = SIMD2(d.x * ca + d.y * sa, -d.x * sa + d.y * ca)
            let nearest = simd_clamp(l, -h, h)
            var out: SIMD2<Float>
            if nearest == l {
                // Centre inside the box: leave through the nearest face.
                let dx = h.x - abs(l.x), dz = h.y - abs(l.y)
                out = l
                if dx < dz {
                    out.x = (l.x < 0 ? -1 : 1) * (h.x + r)
                } else {
                    out.y = (l.y < 0 ? -1 : 1) * (h.y + r)
                }
            } else {
                let e = l - nearest
                let dist = simd_length(e)
                guard dist < r else { return nil }
                out = nearest + e / dist * r
            }
            return c + SIMD2(out.x * ca - out.y * sa, out.x * sa + out.y * ca)
        }
    }

    /// A plan of the world as text, one character per `cell` metres, north at
    /// the top: `.` walkable, `#` obstacle at standing height, space = no
    /// ground. For checking a map by eye (`swift test` prints it on a failure).
    package func plan(min a: SIMD2<Float>, max b: SIMD2<Float>, cell: Float = 0.5) -> String {
        var lines: [String] = []
        var z = a.y + cell * 0.5
        while z < b.y {
            var line = ""
            var x = a.x + cell * 0.5
            while x < b.x {
                let p = SIMD2(x, z)
                if let g = ground(p) {
                    line += isBlocked(p, feetY: g) ? "#" : "."
                } else {
                    line += " "
                }
                x += cell
            }
            lines.append(line)
            z += cell
        }
        return lines.joined(separator: "\n")
    }
}

/// A person walking in a `WalkWorld`: feet position, velocity, and one
/// `step` per frame that applies the keys, gravity and collisions.
package struct Walker {
    /// World position of the feet.
    package var feet: SIMD3<Float>
    /// Horizontal velocity (world X, Z) and vertical speed (m/s).
    package var velocity = SIMD2<Float>(0, 0)
    package var verticalSpeed: Float = 0
    package var onGround = true
    /// The eye lags a little behind a step up or down so the view does not jump.
    private var eyeOffset: Float = 0

    package init(feet: SIMD3<Float>) {
        self.feet = feet
    }

    /// A walker standing at a plan point; nil if there is no ground there or
    /// the point is inside an obstacle.
    package init?(at p: SIMD2<Float>, in world: WalkWorld) {
        guard let g = world.ground(p), !world.isBlocked(p, feetY: g) else { return nil }
        feet = SIMD3(p.x, g, p.y)
    }

    /// A walker under a camera: its feet go on the ground below the eye when
    /// that ground is a plausible place to stand for an eye at that height
    /// (between knee height and `reach` metres below it). A camera set up
    /// against something (a tripod at a strut, a lens at a visor) puts the
    /// walker beside it, up to a metre away. Otherwise nil.
    package init?(underEye eye: SIMD3<Float>, in world: WalkWorld, reach: Float = 4) {
        let under = SIMD2(eye.x, eye.z)
        guard let below = world.ground(under, below: eye.y - 0.4), eye.y > below + 0.4, eye.y < below + reach else { return nil }
        let p = world.pushOut(under, feetY: below)
        guard simd_distance(p, under) < 1, let g = world.ground(p, below: below + world.body.stepHeight),
              abs(g - below) < world.body.stepHeight,
              !world.isBlocked(p, feetY: g) else { return nil }
        feet = SIMD3(p.x, g, p.y)
        // Start from where the eye is and settle to standing height.
        eyeOffset = eye.y - (g + world.body.eyeHeight)
    }

    package var plan: SIMD2<Float> { SIMD2(feet.x, feet.z) }

    package func eye(in world: WalkWorld) -> SIMD3<Float> {
        feet + SIMD3(0, world.body.eyeHeight + eyeOffset, 0)
    }

    /// Advances the walker by `dt` seconds. `wish` is the direction the keys
    /// ask for in the plan (world X, Z; any length, zero for none).
    package mutating func step(in world: WalkWorld, dt: Float, wish: SIMD2<Float>, run: Bool = false, jump: Bool = false) {
        guard dt > 0 else { return }
        let body = world.body
        let speed = run ? body.runSpeed : body.walkSpeed
        let wishLength = simd_length(wish)
        let target = wishLength > 1e-5 ? wish / wishLength * speed : SIMD2<Float>(0, 0)

        // Short steps: never farther than half a body radius at a time, so a wall cannot be skipped.
        let fastest = max(simd_length(velocity), speed)
        let steps = max(1, Int((fastest * dt / (body.radius * 0.5)).rounded(.up)))
        let h = dt / Float(steps)
        for _ in 0..<min(steps, 64) {
            let response = onGround ? body.groundResponse : body.airResponse
            velocity += (target - velocity) * (1 - exp(-response * h))
            if onGround && jump {
                verticalSpeed = body.jumpSpeed
                onGround = false
            }
            moveHorizontally(in: world, by: velocity * h, dt: h)
            moveVertically(in: world, dt: h)
        }
        eyeOffset *= exp(-10 * dt)
        if abs(eyeOffset) < 1e-4 { eyeOffset = 0 }
    }

    /// True if the walker can be at plan point `p` coming from the current
    /// position: free of obstacles, with ground that is not a ledge above step height.
    private func canStand(at p: SIMD2<Float>, in world: WalkWorld) -> Bool {
        guard let g = world.ground(p, below: feet.y + world.body.stepHeight) else { return false }
        return g <= feet.y + world.body.stepHeight
    }

    private mutating func moveHorizontally(in world: WalkWorld, by d: SIMD2<Float>, dt: Float) {
        guard simd_length_squared(d) > 0 else { return }
        let from = plan
        // The whole move first; if the ground stops it (an edge, a ledge), slide along one axis.
        for delta in [d, SIMD2(d.x, 0), SIMD2(0, d.y)] where simd_length_squared(delta) > 0 {
            let p = world.pushOut(from + delta, feetY: feet.y)
            guard canStand(at: p, in: world) else { continue }
            feet.x = p.x
            feet.z = p.y
            // What a wall or an edge took out of the move comes out of the velocity too:
            // the walker slides along it and does not build up speed against it.
            let made = (p - from) / dt
            let limit = simd_length(velocity)
            let speed = simd_length(made)
            velocity = speed > limit && speed > 0 ? made * (limit / speed) : made
            return
        }
        velocity = SIMD2(0, 0)
    }

    private mutating func moveVertically(in world: WalkWorld, dt: Float) {
        // The ground cannot vanish under a walker (canStand kept them on it), but stay put if a map says so.
        guard let g = world.ground(plan, below: feet.y + world.body.stepHeight) else { return }
        if onGround {
            let drop = feet.y - g
            if drop > world.body.stepHeight {
                // Walked off a ledge.
                onGround = false
                verticalSpeed = 0
            } else {
                // A step or a slope: the feet follow, the eye catches up.
                eyeOffset += feet.y - g
                feet.y = g
                return
            }
        }
        // Exact for constant gravity, so a jump's height does not depend on the frame rate.
        feet.y += verticalSpeed * dt - 0.5 * world.body.gravity * dt * dt
        verticalSpeed -= world.body.gravity * dt
        if feet.y <= g {
            feet.y = g
            verticalSpeed = 0
            onGround = true
        }
    }
}
