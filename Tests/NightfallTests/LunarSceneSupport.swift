import Foundation
import simd
@testable import Nightfall

/// Tranquility Base, built from engine primitives: regolith terrain with craters out to a
/// horizon 2.5 km away, a lander stand-in (gold-foil descent stage on four legs, grey ascent
/// stage), a flag, a mirror-like retroreflector panel and a 1.8 m figure beside the camera.
/// Day: the sun 14 degrees up in the east, 128 000 lux. Night: earthlight from a full Earth.
enum LunarScene {
    static let moonRadius: Float = 1_737_400
    /// East is +X, north is -Z.
    static let sunAzimuthDegrees: Float = 90
    /// Earth from Mare Tranquillitatis (0.67 N, 23.47 E): about 66 degrees up in the west.
    static let earthDirection = simd_normalize(SIMD3<Float>(-cos(66 * Float.pi / 180), sin(66 * Float.pi / 180), -0.02))

    static func sunDirection(elevationDegrees e: Float) -> SIMD3<Float> {
        let el = e * .pi / 180, az = sunAzimuthDegrees * .pi / 180
        return simd_normalize(SIMD3(cos(el) * sin(az), sin(el), -cos(el) * cos(az)))
    }

    static func earth() -> Environment.Planet {
        var p = Environment.Planet(direction: earthDirection, angularRadius: 0.0166)
        // Mean disc albedo of a Lambert sphere that gives Earth's geometric albedo (0.367 = 2/3 A),
        // tinted by oceans and clouds.
        p.color = SIMD3(0.50, 0.55, 0.64)
        p.poleAxis = SIMD3(0, 0.4, -1)
        p.limbGlow = SIMD3(0.02, 0.04, 0.09)
        return p
    }

    /// Daylight: the sun `elevation` degrees up in the east, Earth in the west.
    static func dayEnvironment(elevation: Float = 14) -> Environment {
        var env = Environment.airless(planetRadius: moonRadius)
        env.sunDirection = sunDirection(elevationDegrees: elevation)
        env.sunIlluminance = 128_000
        env.stars.luminance = 0.5
        env.planet = earth()
        return env
    }

    /// Lunar night: the sun below the horizon on the far side, so Earth is full and lights the
    /// ground (earthlight) through the moon slot, its disc drawn as the planet.
    static func nightEnvironment() -> Environment {
        var env = Environment.airless(planetRadius: moonRadius)
        env.sunDirection = -earthDirection        // behind the Moon: a full Earth
        env.sunIlluminance = 128_000
        env.stars.luminance = 0.5
        env.planet = earth()
        env.usePlanetAsNightLight()
        return env
    }

    static func settings(film: Bool, context: RenderContext) -> RenderSettings {
        var s = film ? RenderSettings.recommended(for: context.capabilities, quality: .film) : RenderSettings.high
        s.dynamicResolution.enabled = false
        s.upscaling.renderScale = 1
        // Centimetres at the feet to a horizon 2.5 km away.
        s.shadows.maxDistance = 2500
        s.shadows.splitLambda = 0.97
        s.shadows.directionalContactShadows = true
        s.post.autoExposure = false
        // Under a black sky the cache's ringing would light open ground from above.
        s.gi.exactSkyAboveScene = true
        return s
    }

    /// Terrain height (m) at (x, z): gentle undulation, a field of craters with raised rims, and
    /// small-scale roughness; flat (0) under the lander.
    static func height(_ x: Float, _ z: Float) -> Float {
        var h: Float = 0.35 * sin(x * 0.021 + 1.3) * sin(z * 0.017 + 0.4) + 0.6 * sin(x * 0.0041 - z * 0.0033)
        // Small-scale roughness, faded out where the grid becomes too coarse to hold it.
        let fine = simd_clamp(1 - simd_length(SIMD2(x, z)) / 30, 0, 1)
        h += 0.04 * fine * sin(x * 1.7 + z * 0.9) * sin(z * 1.3 - x * 0.4)
        for c in craters {
            let d = simd_length(SIMD2(x, z) - c.center) / c.radius
            if d < 1.6 {
                // Bowl inside, a rim at d = 1 falling off outside.
                let bowl = d < 1 ? (d * d - 1) * c.depth : 0
                let rim = c.depth * 0.35 * exp(-pow((d - 1) / 0.25, 2))
                h += bowl + rim
            }
        }
        // Flatten a pad for the lander and the camera area.
        let r = simd_length(SIMD2(x, z))
        let flat = simd_clamp((r - 6) / 6, 0, 1)
        return h * flat
    }

    static let craters: [(center: SIMD2<Float>, radius: Float, depth: Float)] = {
        var out: [(SIMD2<Float>, Float, Float)] = [
            (SIMD2(-28, -34), 11, 2.2), (SIMD2(40, -60), 18, 3.0), (SIMD2(-70, 25), 9, 1.6),
            (SIMD2(18, 22), 4, 0.8), (SIMD2(-14, 12), 2.5, 0.45), (SIMD2(65, 30), 7, 1.3),
            (SIMD2(-120, -150), 45, 7), (SIMD2(260, -80), 60, 9), (SIMD2(-300, 140), 80, 10),
        ]
        // Small craters scattered around (a fixed pseudo-random pattern).
        var s: UInt32 = 12345
        func rnd() -> Float { s = s &* 1664525 &+ 1013904223; return Float(s >> 8) / Float(1 << 24) }
        for _ in 0..<70 {
            let a = rnd() * 2 * .pi, d = 9 + pow(rnd(), 1.5) * 160
            let r = 0.4 + pow(rnd(), 3) * 5
            out.append((SIMD2(cos(a) * d, sin(a) * d), r, r * 0.22))
        }
        return out
    }()

    /// Terrain mesh: a grid whose spacing grows away from the origin (10 cm at the lander,
    /// 1.7 m at 100 m, about 100 m at the 2.5 km horizon).
    static func terrain() -> MeshGeometry {
        let n = 768
        let a: Float = 2500 / (exp(6) - 1)
        func coord(_ i: Int) -> Float {
            let t = Float(i) / Float(n) * 2 - 1
            return (t < 0 ? -1 : 1) * a * (exp(6 * abs(t)) - 1)
        }
        var g = MeshGeometry()
        g.vertices.reserveCapacity((n + 1) * (n + 1))
        for j in 0...n {
            for i in 0...n {
                let x = coord(i), z = coord(j)
                let e: Float = 0.05
                let hx = (height(x + e, z) - height(x - e, z)) / (2 * e)
                let hz = (height(x, z + e) - height(x, z - e)) / (2 * e)
                let normal = simd_normalize(SIMD3(-hx, 1, -hz))
                let tangent = simd_normalize(SIMD3(1, hx, 0))
                g.vertices.append(Vertex(position: SIMD3(x, height(x, z), z), normal: normal,
                                         tangent: SIMD4(tangent, 1), uv0: SIMD2(x, -z)))
            }
        }
        let row = UInt32(n + 1)
        for j in 0..<UInt32(n) {
            for i in 0..<UInt32(n) {
                let p = j * row + i, q = p + 1, c = p + row, d = c + 1
                g.indices += [p, c, d, p, d, q]
            }
        }
        return g
    }

    /// The whole scene. `figure`: the 1.8 m stand-in for the photographer, just up-sun of
    /// `figureAt` so its shadow runs past the camera towards the antisolar point.
    static func make(environment: Environment, figureAt: SIMD3<Float>? = nil) -> Scene {
        let scene = Scene()
        scene.environment = environment
        var soilM = Material(name: "regolith", baseColor: SIMD3(0.115, 0.108, 0.100), roughness: 1)
        soilM.shadingModel = .regolith
        let soil = scene.add(soilM)
        scene.addInstance(of: scene.add(terrain().mesh(name: "terrain", material: soil)))

        // Lander stand-in at the origin.
        let gold = scene.add(Material(name: "goldFoil", baseColor: SIMD3(1.0, 0.77, 0.34), metallic: 1, roughness: 0.32))
        let grey = scene.add(Material(name: "ascentStage", baseColor: SIMD3(0.55, 0.55, 0.53), metallic: 0, roughness: 0.55))
        let dark = scene.add(Material(name: "struts", baseColor: SIMD3(0.18, 0.18, 0.18), metallic: 0.3, roughness: 0.5))
        var lander = MeshGeometry()
        let descent = MeshBuilder.cylinder(radius: 2.1, height: 1.6, segments: 8, center: SIMD3(0, 1.5, 0))
        scene.addInstance(of: scene.add(descent.mesh(name: "descentStage", material: gold)))
        lander.append(MeshBuilder.box(size: SIMD3(3.2, 2.4, 2.8), center: SIMD3(0, 4.3, 0)))
        lander.append(MeshBuilder.cylinder(radius: 0.9, height: 0.9, segments: 16, center: SIMD3(0, 5.5, 0)))
        scene.addInstance(of: scene.add(lander.mesh(name: "ascentStage", material: grey)))
        var legs = MeshGeometry()
        for k in 0..<4 {
            let a = Float(k) * .pi / 2 + .pi / 4
            let foot = SIMD3(cos(a) * 4.1, 0.1, sin(a) * 4.1)
            let top = SIMD3(cos(a) * 1.9, 2.6, sin(a) * 1.9)
            let mid = (foot + top) * 0.5
            let len = simd_length(top - foot)
            let dir = simd_normalize(top - foot)
            let rot = simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: dir))
            legs.append(MeshBuilder.cylinder(radius: 0.09, height: len, segments: 10, center: SIMD3(0, -len / 2, 0)),
                        transform: simd_float4x4(translation: mid) * rot)
            legs.append(MeshBuilder.cylinder(radius: 0.45, height: 0.1, segments: 16, center: foot - SIMD3(0, 0.08, 0)))
        }
        scene.addInstance(of: scene.add(legs.mesh(name: "legs", material: dark)))

        // Flag (pole and cloth) and the retroreflector panel (a mirror-smooth metal plate).
        let pole = scene.add(Material(name: "pole", baseColor: SIMD3(0.8, 0.8, 0.78), metallic: 1, roughness: 0.3))
        var poles = MeshGeometry()
        poles.append(MeshBuilder.cylinder(radius: 0.02, height: 2.4, segments: 8, center: SIMD3(-6, 0, 3)))
        poles.append(MeshBuilder.box(size: SIMD3(1.2, 0.03, 0.03), center: SIMD3(-5.4, 2.38, 3)))
        scene.addInstance(of: scene.add(poles.mesh(name: "flagPole", material: pole)))
        var clothM = Material(name: "flag", baseColor: SIMD3(0.7, 0.68, 0.66), roughness: 0.8)
        clothM.doubleSided = true
        let cloth = scene.add(clothM)
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(1.2, 0.8, 0.01), center: SIMD3(-5.4, 1.96, 3))
            .mesh(name: "flagCloth", material: cloth)))
        let mirror = scene.add(Material(name: "retroreflector", baseColor: SIMD3(0.95, 0.95, 0.96), metallic: 1, roughness: 0.04))
        let panel = MeshBuilder.box(size: SIMD3(0.6, 0.04, 0.5), center: .zero)
            .transformed(by: simd_float4x4(translation: SIMD3(5.5, 0.35, 4)) * simd_float4x4(simd_quatf(angle: -0.35, axis: SIMD3(0, 0, 1))))
        scene.addInstance(of: scene.add(panel.mesh(name: "retroreflector", material: mirror)))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(0.3, 0.3, 0.3), center: SIMD3(5.5, 0.15, 4))
            .mesh(name: "retroreflectorBase", material: dark)))
        let suitM = scene.add(Material(name: "suit", baseColor: SIMD3(0.85, 0.85, 0.83), roughness: 0.7))
        // A box on its own, for the end-to-end test's shadow.
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1), center: SIMD3(12, LunarScene.height(12, -10) + 0.5, -10)).mesh(name: "box", material: suitM)))
        if let f = figureAt {
            var body = MeshGeometry()
            body.append(MeshBuilder.cylinder(radius: 0.3, height: 1.5, segments: 16, center: SIMD3(f.x, height(f.x, f.z), f.z)))
            body.append(MeshBuilder.sphere(radius: 0.22, segments: 16, rings: 8, center: SIMD3(f.x, height(f.x, f.z) + 1.68, f.z)))
            scene.addInstance(of: scene.add(body.mesh(name: "figure", material: suitM)))
        }
        return scene
    }
}
