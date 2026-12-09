import DemoKit
import Foundation
import Nightfall
import simd

/// Where the visitors and their things are (world x, z on the ground; bearings in
/// compass degrees). Everything stays outside the trampled 1969 areas
/// (reference 5.9) and at least 2 m from every item of the object table (8).
enum VisitorLayout {
    /// The photographer: the hero camera stands here, looking along `photographerBearing`.
    /// Our modern bootprints come in from the east-south-east and stop on this spot.
    static let photographer = SIMD2<Float>(9, 12)
    static let photographerBearing: Float = 323
    /// The photographer's camera, held at the chest (m above the ground).
    static let photographerCameraHeight: Float = 1.32

    /// The companion: in the right of the hero frame, 5.5 m from the photographer,
    /// looking at the descent stage.
    static let companion = SIMD2<Float>(6.85, 6.94)
    static var companionBearing: Float { bearing(from: companion, to: .zero) }

    /// Portable work lights on tripods, south-east and north-east of the descent stage, aimed at it.
    static let workLights: [SIMD2<Float>] = [SIMD2(3.3, 16.2), SIMD2(7.66, -6.43)]
    /// Height of the panel centre above the ground, and the point on the stage the panels aim at.
    static let panelHeight: Float = 1.55
    static let aimPoint = SIMD3<Float>(0, 1.9, 0)

    /// A camera case set down a couple of steps in front of the photographer.
    static let cameraCase = SIMD2<Float>(6.3, 12.95)
    static let cameraCaseBearing: Float = 75
    /// A survey stake with a pennant and a reflector marking how far we go, a step
    /// ahead of the companion, just outside the trampled ground round the lander.
    static let stake = SIMD2<Float>(5.9, 5.6)

    /// Compass bearing from a to b.
    static func bearing(from a: SIMD2<Float>, to b: SIMD2<Float>) -> Float {
        let d = b - a
        var deg = atan2(d.x, -d.y) * 180 / .pi
        if deg < 0 { deg += 360 }
        return deg
    }
}

/// Us: the visitors who have walked up to the site, at a respectful distance.
///
///   - A companion in a modern surface suit, standing a few metres off and
///     looking at the descent stage (`SuitFigure`, posed from `SuitPose.looking`).
///   - The photographer, never drawn: a coarse figure of the same build under the
///     hero camera that only casts its shadow, as in the Apollo down-Sun pictures.
///   - Two tripod work lights (lit at night), the companion's helmet lamps
///     (lit at night), a camera case and a survey stake (`VisitorGear`).
///
/// The photographer's flags are `[.castsShadow, .isStatic]`: no `.visible`, so the
/// rasteriser never draws it; no `.rayTraced`, so its TLAS entry gets instance
/// mask 0 (`SceneGPU.instanceDescriptor`) and no GI, reflection or ray-traced
/// shadow query ever hits it. ShadowPass draws it into the sun's cascades
/// (shadows follow `.castsShadow` alone), and ray hits that a shadow map covers
/// look their light visibility up in those maps (`HitLighting.h`), so the
/// shadow it casts also shows in reflections and bounce light. It is not in the
/// depth buffer, so the screen-space contact shadows do not see it.
///
/// Night photometry (`config.time == .night`):
///   - Work lights: an LED panel of 0.30 × 0.20 m, 6,000 lm, 5,000 K, as a
///     Lambertian rect area light: L = Φ / (π A) = 31,800 nits, 1,910 cd on axis.
///     On the stage (the aim point 1.9 m up the descent stage): 19 lux from the
///     north-east light at 10.0 m, 7 lux from the south-east one at 16.5 m, next to
///     about 13 lux of earthlight from the west. Cached shadows, range 45 m.
///   - Helmet lamps: 300 lm each from a 13.5 mm-radius lens into a 12°–22° cone:
///     L = Φ / (A π sin² 17°) ≈ 1.95 M nits, 1,120 cd on axis (11 lux at 10 m).
enum VisitorsBuilder {
    static let panelSize = SIMD2<Float>(0.30, 0.20)
    static let panelLumens: Float = 6_000
    static var panelNits: Float { Photometry.panelLuminance(lumens: panelLumens, area: panelSize.x * panelSize.y) }
    static let panelRange: Float = 45

    static let lampRadius: Float = 0.0135
    static let lampLumens: Float = 300
    static let lampInner: Float = 12 * .pi / 180
    static let lampOuter: Float = 22 * .pi / 180
    static var lampNits: Float {
        let mid = 0.5 * (lampInner + lampOuter)
        return lampLumens / (.pi * lampRadius * lampRadius * .pi * sin(mid) * sin(mid))
    }
    static let lampRange: Float = 25

    /// The pose and build of both figures.
    static let body = SuitBody.standard

    /// The companion's posed skeleton in his figure frame, and that frame in the world.
    static func companionSkeleton(terrain: LunarTerrain = .shared) -> (SuitSkeleton, simd_float4x4) {
        let place = placement(at: VisitorLayout.companion, bearing: VisitorLayout.companionBearing, terrain: terrain)
        return (skeleton(pose: .looking, placement: place, terrain: terrain), place)
    }

    /// World centre of the companion's helmet.
    static var companionHelmet: SIMD3<Float> {
        let (sk, place) = companionSkeleton()
        return place.transformPoint(sk.helmetCentre)
    }

    static func build(scene: Scene, config: TranquilityConfig, terrain: LunarTerrain, rng: ContentRNG) {
        let m = VisitorMaterials(scene: scene, config: config, lampNits: lampNits, panelNits: panelNits)
        let seed = UInt32(truncatingIfNeeded: config.seed & 0xFFFF)

        // The companion.
        let (sk, companion) = companionSkeleton(terrain: terrain)
        let figure = SuitFigure.build(sk, detail: .full, m: m, seed: seed)
        figure.batch.addInstance(to: scene, name: "visitor companion", transform: companion)

        // The photographer: shadow only.
        let photographer = placement(at: VisitorLayout.photographer, bearing: VisitorLayout.photographerBearing, terrain: terrain)
        let psk = skeleton(pose: .photographing, placement: photographer, terrain: terrain)
        let stand = SuitFigure.build(psk, detail: .shadow, m: m)
        stand.batch.addInstance(to: scene, name: "visitor photographer (shadow only)", transform: photographer,
                                flags: photographerFlags)

        // Gear.
        var gear = MeshBatch()
        let lights = VisitorGear.workLights(into: &gear, m: m, terrain: terrain)
        VisitorGear.cameraCase(into: &gear, m: m, terrain: terrain, rng: rng.fork("case"))
        VisitorGear.stake(into: &gear, m: m, terrain: terrain)
        gear.addInstance(to: scene, name: "visitor gear")
        for (name, b) in [("companion", figure.batch), ("photographer", stand.batch), ("gear", gear)] {
            contentLog(String(format: "visitors:   %@ %.1f k triangles, %d draws", name, Double(b.triangleCount) / 1000, b.parts.count))
        }

        guard config.time == .night else { return }
        for panel in lights {
            scene.add(AreaLight(shape: .rect(width: panelSize.x, height: panelSize.y),
                                transform: AreaLight.transform(at: panel.position, facing: panel.direction),
                                color: Photometry.cool5000, luminance: panelNits, range: panelRange,
                                shadowMode: .cached, volumetric: false))
        }
        for lamp in figure.lamps {
            let p = companion.transformPoint(lamp.position) + companion.transformDirection(lamp.direction) * 0.002
            scene.add(AreaLight(shape: .spot(radius: lampRadius, innerAngle: lampInner, outerAngle: lampOuter),
                                transform: AreaLight.transform(at: p, facing: companion.transformDirection(lamp.direction)),
                                color: Photometry.cool5000, luminance: lampNits, range: lampRange,
                                shadowMode: .cached, volumetric: false))
        }
    }

    /// Never drawn, never hit by rays, casts into the shadow maps.
    static let photographerFlags: InstanceFlags = [.castsShadow, .isStatic]

    /// Figure frame → world: on the ground at `p`, facing `bearing`.
    static func placement(at p: SIMD2<Float>, bearing: Float, terrain: LunarTerrain) -> simd_float4x4 {
        let yaw = (180 - bearing) * .pi / 180
        return simd_float4x4(translation: terrain.point(x: p.x, z: p.y)) * simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
    }

    /// Solves a pose standing on the terrain under `placement`.
    static func skeleton(pose: SuitPose, placement: simd_float4x4, terrain: LunarTerrain) -> SuitSkeleton {
        let inv = placement.inverse
        let origin = placement.translation
        func world(_ x: Float, _ z: Float) -> SIMD3<Float> { placement.transformPoint(SIMD3(x, 0, z)) }
        return SuitSkeleton(body: body, pose: pose, sink: 0.015, ground: { x, z in
            let w = world(x, z)
            return terrain.height(x: w.x, z: w.z) - origin.y
        }, normal: { x, z in
            let w = world(x, z)
            return simd_normalize(inv.transformDirection(terrain.normal(x: w.x, z: w.z)))
        })
    }
}
