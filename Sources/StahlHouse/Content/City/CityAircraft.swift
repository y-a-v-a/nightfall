import DemoKit
import Foundation
import Nightfall
import simd

/// Aircraft over the basin (reference 4.7): the evening arrival stream into LAX
/// from the east on the extended runway centrelines (3° glide path), one
/// departure climbing west over the ocean, and two helicopters.
///
/// Each aircraft is three small dynamic instances: the landing-light pair
/// (scaled each frame so its intensity follows the angle to the house), the
/// steady navigation lights (red left, green right, white tail), and the red
/// anti-collision beacon, which flashes by toggling visibility. The lights are
/// spheres of a few metres: sub-pixel at 15–30 km, so the temporal resolve
/// averages them to the right brightness (intensity = luminance × πr²).
final class CityAircraft: ContentRuntime {
    struct Craft {
        enum Kind { case arrival, departure, helicopter }
        var kind: Kind
        var landing: Int        // instance indices
        var nav: Int
        var beacon: Int
        /// Arrival: runway index and initial distance along the approach (m). Helicopter: orbit centre/radius.
        var lane: Int
        var phase: Float
        var center: SIMD2<Float> = .zero
        var radius: Float = 0
        var altitude: Float = 0
    }

    private var crafts: [Craft] = []
    /// Reference intensity of the landing-light mesh at scale 1 (cd).
    private let landingBaseCd: Float = 20_000
    static let approachSpeed: Float = 72        // m/s (~140 kn)
    static let approachLength: Float = 34_000   // m of visible approach
    static let glide: Float = 3 * .pi / 180

    /// Builds the aircraft meshes and instances.
    static func build(scene: Scene, config: StahlConfig) -> CityAircraft {
        let rt = CityAircraft()
        // Landing lights: 2 lamps of radius 1.6 m; luminance so that the pair gives 20,000 cd at scale 1.
        let r: Float = 1.6
        let landingNits = rt.landingBaseCd / (2 * .pi * r * r)
        let white = scene.add(Material.emissive(name: "aircraft.landing", color: ColorMath.blackbody(kelvin: 4800), nits: landingNits))
        // Navigation lights: ~40 cd each (FAR 25.1391 minimum ~40 cd forward), radius 0.8 m.
        let navR: Float = 0.8
        let navNits: Float = 60 / (.pi * navR * navR)
        let red = scene.add(Material.emissive(name: "aircraft.nav.red", color: SIMD3(1, 0.05, 0.03), nits: navNits))
        let green = scene.add(Material.emissive(name: "aircraft.nav.green", color: SIMD3(0.1, 1, 0.35), nits: navNits))
        let tailW = scene.add(Material.emissive(name: "aircraft.nav.white", color: ColorMath.blackbody(kelvin: 5000), nits: navNits * 0.6))
        // Anti-collision beacon: red flashing, ~400 cd peak (radius 1 m).
        let beaconNits: Float = 400 / (.pi * 1.0)
        let beaconM = scene.add(Material.emissive(name: "aircraft.beacon", color: SIMD3(1, 0.06, 0.03), nits: beaconNits))

        let landingMesh = scene.add(Mesh(name: "aircraft.landing", parts: [
            (MeshBuilder.sphere(radius: r, segments: 8, rings: 4, center: SIMD3(-2.5, 0, 0)), white),
            (MeshBuilder.sphere(radius: r, segments: 8, rings: 4, center: SIMD3(2.5, 0, 0)), white),
        ]))
        // Local frame: −Z forward (nose), +X right wing.
        let navMesh = scene.add(Mesh(name: "aircraft.nav", parts: [
            (MeshBuilder.sphere(radius: navR, segments: 8, rings: 4, center: SIMD3(-17, 0, 2)), red),
            (MeshBuilder.sphere(radius: navR, segments: 8, rings: 4, center: SIMD3(17, 0, 2)), green),
            (MeshBuilder.sphere(radius: navR, segments: 8, rings: 4, center: SIMD3(0, 3, 18)), tailW),
        ]))
        let beaconMesh = scene.add(MeshBuilder.sphere(radius: 1.0, segments: 8, rings: 4, center: SIMD3(0, -2, 0)).mesh(name: "aircraft.beacon", material: beaconM))
        let flags: InstanceFlags = [.visible]   // dynamic, no shadows, not ray traced (tiny, far)

        func add(_ kind: Craft.Kind, lane: Int, phase: Float) -> Craft {
            let l = scene.addInstance(of: landingMesh, flags: flags, name: "aircraft.landing").index
            let n = scene.addInstance(of: navMesh, flags: flags, name: "aircraft.nav").index
            let b = scene.addInstance(of: beaconMesh, flags: flags, name: "aircraft.beacon").index
            return Craft(kind: kind, landing: l, nav: n, beacon: b, lane: lane, phase: phase)
        }
        // Arrivals: two streams (north and south runway complexes), ~6–9 km apart, as in westerly operations.
        let count = config.era == .shulman1960 ? 3 : 8
        for i in 0..<count {
            let lane = i % 2 == 0 ? 2 : 1
            rt.crafts.append(add(.arrival, lane: lane, phase: Float(i) * (approachLength / Float(count)) + Float(i % 2) * 1500))
        }
        if config.era != .shulman1960 {
            rt.crafts.append(add(.departure, lane: 0, phase: 0))
            var h1 = add(.helicopter, lane: 0, phase: 0)
            h1.center = SIMD2(4300, 900); h1.radius = 700; h1.altitude = 320           // over Hollywood
            rt.crafts.append(h1)
            var h2 = add(.helicopter, lane: 0, phase: 2.0)
            h2.center = SIMD2(9800, 5900); h2.radius = 1100; h2.altitude = 450         // over Downtown
            rt.crafts.append(h2)
        }
        rt.update(scene: scene, time: 0)
        return rt
    }

    /// Runway touchdown point and inbound direction (towards 263°) for approach lane `i`.
    private static func runway(_ i: Int) -> (SIMD2<Float>, SIMD2<Float>) {
        let c = CityGeo.lax.center
        let rw = CityGeo.laxRunways[min(i, CityGeo.laxRunways.count - 1)]
        let hdg = CityGeo.lax.heading * .pi / 180
        let east = SIMD2<Float>(sin(hdg), -cos(hdg))
        let touchdown = c + SIMD2(150, rw.offset) + east * (rw.length * 0.5 - 300)
        return (touchdown, east)
    }

    func update(scene: Scene, time: Double) {
        let t = Float(time)
        let viewer = SIMD3<Float>(0, 241.6, 0)
        for c in crafts {
            var pos: SIMD3<Float>
            var fwd: SIMD3<Float>
            switch c.kind {
            case .arrival:
                let (td, east) = Self.runway(c.lane)
                var s = (c.phase - t * Self.approachSpeed).truncatingRemainder(dividingBy: Self.approachLength)
                if s < 0 { s += Self.approachLength }
                s += 600   // never quite at the threshold
                let p = td + east * s
                pos = SIMD3(p.x, 38 + s * tan(Self.glide), p.y)
                fwd = simd_normalize(SIMD3(-east.x, -tan(Self.glide), -east.y))
            case .departure:
                // Climb out westbound over the bay at ~7°, 80 m/s, repeating every 6 minutes.
                let (td, east) = Self.runway(1)
                let start = td - east * 3000
                let s = (t * 80).truncatingRemainder(dividingBy: 28_000)
                let p = start - east * s
                pos = SIMD3(p.x, 40 + s * tan(7 * .pi / 180), p.y)
                fwd = simd_normalize(SIMD3(-east.x, tan(7 * .pi / 180), -east.y))
            case .helicopter:
                let w: Float = 0.022 * (c.phase > 1 ? -1 : 1)
                let a = c.phase + t * w
                let p = c.center + SIMD2(cos(a), sin(a)) * c.radius
                pos = SIMD3(p.x, c.altitude, p.y)
                let tangent = SIMD2(-sin(a), cos(a)) * (w > 0 ? 1 : -1)
                fwd = SIMD3(tangent.x, 0, tangent.y)
            }
            // Orientation: local −Z along fwd.
            let z = -simd_normalize(fwd)
            var x = simd_cross(SIMD3<Float>(0, 1, 0), z)
            if simd_length_squared(x) < 1e-6 { x = SIMD3(1, 0, 0) }
            x = simd_normalize(x)
            let y = simd_cross(z, x)
            let rot = simd_float4x4(columns: (SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(0, 0, 0, 1)))
            let base = simd_float4x4(translation: pos) * rot
            // Landing lights: brightest when the aircraft points at the house (a PAR-64 beam seen off-axis).
            let toViewer = simd_normalize(viewer - pos)
            let cosA = max(0, simd_dot(simd_normalize(fwd), toViewer))
            var cd: Float = c.kind == .helicopter ? 3_000 : 1_500 + 60_000 * pow(cosA, 4)
            if c.kind == .departure { cd = 800 }   // landing lights off after climb-out; strobes and nav only
            let scale = sqrt(cd / landingBaseCd)
            scene.instances[c.landing].transform = base * simd_float4x4(scale: SIMD3(repeating: scale))
            scene.instances[c.nav].transform = base
            scene.instances[c.beacon].transform = base
            // Beacon: a 0.15 s flash every 1.2 s (helicopters 1.0 s).
            let period: Float = c.kind == .helicopter ? 1.0 : 1.2
            let ph = (t + c.phase * 0.37).truncatingRemainder(dividingBy: period)
            let on = ph < 0.15
            if on { scene.instances[c.beacon].flags.insert(.visible) } else { scene.instances[c.beacon].flags.remove(.visible) }
        }
    }
}
