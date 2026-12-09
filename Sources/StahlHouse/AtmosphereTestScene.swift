import DemoKit
import Foundation
import Nightfall
import simd

/// Test scene for the atmosphere group (`--scene atmosphere`): a high
/// viewpoint (240 m) over a large dark basin whose ground carries a synthetic
/// city emission map (a bright street grid, a dense core off to the right, a
/// second smaller centre, a dark coast and dark hills), so that the sky glow,
/// the haze glow, clouds lit from below, the moon and the stars can be judged.
/// Three realistic lamps behind slatted casters stand on the basin floor,
/// inside the marine layer, to show light shafts (camera `shafts`).
///
/// World y is altitude above sea level (worldOriginAltitude = 0). The camera
/// looks south (−Z). The basin floor is at y = 60.
struct AtmosphereTestScene: SceneProvider {
    let name = "Atmosphere test"
    let defaultCamera = "default"

    static let boundsMin = SIMD2<Float>(-30_000, -55_000)
    static let boundsMax = SIMD2<Float>(30_000, 5_000)
    static let floorY: Float = 60
    static let deckY: Float = 236

    var cameras: [String: Camera] {
        func camera(eye: SIMD3<Float>, target: SIMD3<Float>, focal: Float = 24, compensation: Float = 0) -> Camera {
            var c = Camera.lookingAt(eye: eye, target: target)
            c.focalLength = focal
            c.aperture = 1.4
            c.shutter = 1.0 / 8.0
            c.iso = 3200            // EV100 ≈ -1
            c.exposureCompensation = compensation
            c.focusDistance = 1000
            c.nearPlane = 0.1
            return c
        }
        let eye = SIMD3<Float>(0, 240, 0)
        return [
            "default": camera(eye: eye, target: SIMD3(0, 225, -200)),
            "bright": camera(eye: eye, target: SIMD3(0, 225, -200), compensation: 4),
            "sky": camera(eye: eye, target: SIMD3(-70, 330, -170), focal: 20),
            "sky-bright": camera(eye: eye, target: SIMD3(-70, 330, -170), focal: 20, compensation: 4),
            "core": camera(eye: eye, target: SIMD3(90, 232, -160), focal: 35),
            "horizon": camera(eye: eye, target: SIMD3(0, 236.5, -1000), focal: 85),
            "horizon-bright": camera(eye: eye, target: SIMD3(0, 236.5, -1000), focal: 85, compensation: 3),
            "shafts": camera(eye: Self.rigCentre + SIMD3(9, 1.7, 12), target: Self.rigCentre + SIMD3(-2, 3.5, -3), focal: 24),
            // Looking along the pergola slats, so the sheets of light between them are seen edge-on.
            "shafts-pergola": camera(eye: Self.rigCentre + SIMD3(-3, 1.8, 10), target: Self.rigCentre + SIMD3(-3, 4.5, 0), focal: 24),
            // The street lamp and the shadow wedge its caster cuts into the haze.
            "shafts-street": camera(eye: Self.rigCentre + SIMD3(2, 1.7, -4), target: Self.rigCentre + SIMD3(-9, 3.5, -10), focal: 24),
            "moon": camera(eye: eye, target: eye + Self.moonDirection * 100, focal: 400),
            "north": camera(eye: eye, target: SIMD3(0, 250, 200)),
        ]
    }

    static let moonDirection = simd_normalize(SIMD3<Float>(-0.42, 0.27, -0.87))
    /// Where the light-shaft rig stands, on the basin floor below the viewpoint.
    static let rigCentre = SIMD3<Float>(-60, floorY, -700)

    func makeScene() throws -> Scene {
        let scene = Scene()

        // City emission map, also used as the ground's emissive texture so the
        // ground shows the same city the sky and fog are lit by.
        let mapSize = 1024
        let map = scene.add(Self.cityEmissionMap(size: mapSize))

        var groundMat = Material(name: "basin", baseColor: SIMD3(0.035, 0.035, 0.04), roughness: 0.9)
        groundMat.emissiveTexture = map
        groundMat.emissiveColor = SIMD3(1, 1, 1)
        groundMat.emissiveLuminance = 1
        let groundID = scene.add(groundMat)
        var plane = MeshBuilder.plane(size: Self.boundsMax - Self.boundsMin, segments: SIMD2(16, 16),
                                      center: SIMD3((Self.boundsMin.x + Self.boundsMax.x) / 2, Self.floorY,
                                                    (Self.boundsMin.y + Self.boundsMax.y) / 2))
        for i in plane.vertices.indices {
            let p = plane.vertices[i].position
            plane.vertices[i].uv0 = (SIMD2(p.x, p.z) - Self.boundsMin) / (Self.boundsMax - Self.boundsMin)
        }
        scene.addInstance(of: scene.add(plane.mesh(name: "basin", material: groundID)), name: "basin")

        // The hillside the viewpoint stands on: a dark slope falling south.
        let hillMat = scene.add(Material(name: "hill", baseColor: SIMD3(0.05, 0.045, 0.04), roughness: 0.95))
        let hill = MeshBuilder.box(size: SIMD3(400, 200, 300))
        scene.addInstance(of: scene.add(hill.mesh(name: "hill", material: hillMat)),
                          transform: simd_float4x4(translation: SIMD3(0, Self.deckY - 100.5, 140)), name: "hill")

        // Deck under the camera.
        let concrete = scene.add(Material(name: "deck", baseColor: SIMD3(0.35, 0.34, 0.32), roughness: 0.8))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(30, 1, 30)).mesh(name: "deck", material: concrete)),
                          transform: simd_float4x4(translation: SIMD3(0, Self.deckY - 0.5, -6)), name: "deck")

        // A dim warm lamp on the deck (500 cd), so the haze around the viewer glows a little.
        scene.add(AreaLight(shape: .sphere(radius: 0.08), transform: simd_float4x4(translation: SIMD3(-4, Self.deckY + 2.2, -14)),
                            color: ColorMath.blackbody(kelvin: 2700), luminance: 500 / (.pi * 0.0064), range: 30))

        // The shaft rig, down on the basin floor inside the marine layer, where
        // the haze is thick enough for shafts. Realistic lamps (a few thousand cd).
        let steel = scene.add(Material(name: "steel", baseColor: SIMD3(0.05, 0.05, 0.055), metallic: 1, roughness: 0.5))
        let slat = scene.add(MeshBuilder.box(size: SIMD3(0.12, 0.12, 5)).mesh(name: "slat", material: steel))
        let post = scene.add(MeshBuilder.box(size: SIMD3(0.15, 1, 0.15)).mesh(name: "post", material: steel))
        let rig = Self.rigCentre

        // 1. A bare lamp (3000 cd) under a slatted pergola roof: shafts fan upwards.
        let lampPos = rig + SIMD3<Float>(-3, 2.6, 0)
        scene.add(AreaLight(shape: .sphere(radius: 0.12), transform: simd_float4x4(translation: lampPos),
                            color: ColorMath.blackbody(kelvin: 2700), luminance: 3000 / (.pi * 0.0144), range: 40, shadowMode: .cached))
        for i in -6...6 {
            scene.addInstance(of: slat, transform: simd_float4x4(translation: lampPos + SIMD3(Float(i) * 0.45, 1.0, 0)), name: "slat")
        }
        for (dx, dz) in [(-2.8, -2.4), (2.8, -2.4), (-2.8, 2.4), (2.8, 2.4)] as [(Float, Float)] {
            scene.addInstance(of: post, transform: simd_float4x4(translation: SIMD3(lampPos.x + dx, rig.y + 1.8, lampPos.z + dz),
                                                                 rotation: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)),
                                                                 scale: SIMD3(1, 3.6, 1)), name: "post")
        }

        // 2. A spot (8000 cd) shining down through a louvred canopy.
        let spotPos = rig + SIMD3<Float>(6, 7, -4)
        scene.add(AreaLight(shape: .spot(radius: 0.08, innerAngle: 0.35, outerAngle: 0.6),
                            transform: AreaLight.transform(at: spotPos, facing: SIMD3(-0.15, -1, 0.1)),
                            color: ColorMath.blackbody(kelvin: 4200), luminance: 8000 / (.pi * 0.0064), range: 40, shadowMode: .dynamic))
        for i in -5...5 {
            scene.addInstance(of: slat, transform: simd_float4x4(translation: spotPos + SIMD3(Float(i) * 0.35, -1.6, 0),
                                                                 rotation: simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0))),
                              name: "louvre")
        }

        // 3. A street lamp (3000 cd) with a thick post in front of it, seen from the shafts camera.
        let streetPos = rig + SIMD3<Float>(-9, 6, -10)
        scene.add(AreaLight(shape: .disk(radius: 0.25), transform: AreaLight.transform(at: streetPos, facing: SIMD3(0, -1, 0)),
                            color: ColorMath.blackbody(kelvin: 3500), luminance: 3000 / (.pi * 0.0625), range: 30, shadowMode: .cached))
        scene.addInstance(of: post, transform: simd_float4x4(translation: streetPos + SIMD3(0, -3.1, 0), rotation: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)),
                                                             scale: SIMD3(1.2, 6, 1.2)), name: "lamp post")
        scene.addInstance(of: post, transform: simd_float4x4(translation: streetPos + SIMD3(0.9, -1.0, 1.2), rotation: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)),
                                                             scale: SIMD3(2.5, 2, 2.5)), name: "caster")

        // Environment.
        var env = scene.environment
        env.atmosphere.worldOriginAltitude = 0
        env.moon.direction = Self.moonDirection
        env.moon.illuminance = 0.12
        env.moon.phase = 0.8
        env.sunDirection = simd_normalize(SIMD3(0.3, -0.6, 0.7))
        env.stars.luminance = 0.5
        env.stars.density = 0.5
        env.clouds.coverage = 0.4
        env.clouds.baseAltitude = 1800
        env.clouds.thickness = 500
        env.clouds.density = 0.5
        env.clouds.type = 0.25
        env.clouds.featureSize = 3500
        env.fog.density = 0.00012
        env.fog.heightFalloff = 0.005
        env.fog.baseHeight = Self.floorY
        env.fog.anisotropy = 0.5
        env.fog.marineLayerDensity = 0.0001
        env.fog.marineLayerTop = Self.floorY + 90
        env.fog.marineLayerFade = 60
        env.fog.noiseAmount = 0.6
        env.fog.noiseScale = 25
        env.fog.maxDistance = 45_000
        env.wind.direction = simd_normalize(SIMD2(1, -0.3))
        env.wind.speed = 4
        env.ambient = SIMD3(0.002, 0.0022, 0.003)
        env.cityEmissionMap = map
        env.cityEmissionBoundsMin = Self.boundsMin
        env.cityEmissionBoundsMax = Self.boundsMax
        env.cityEmissionScale = 1
        env.cityEmissionHeight = Self.floorY
        scene.environment = env
        return scene
    }

    // MARK: - Synthetic city

    /// Upward luminance (nits) of the synthetic city at world XZ.
    static func cityEmission(x: Float, z: Float, rand: Float) -> SIMD3<Float> {
        func gauss(_ cx: Float, _ cz: Float, _ s: Float) -> Float {
            let dx = x - cx, dz = z - cz
            return exp(-(dx * dx + dz * dz) / (2 * s * s))
        }
        // Where the city is: the basin south of the hills, east of the coast, west of the mountains.
        let hills = simd_smoothstep(-1500, -4500, z)                    // 0 near the camera's hills
        let coast = simd_smoothstep(-24_000 + (z + 30_000) * 0.25, -21_000 + (z + 30_000) * 0.25, x)
        let mountains = 1 - simd_smoothstep(19_000, 24_000, x + (z + 30_000) * 0.1)
        let far = 1 - simd_smoothstep(-48_000, -53_000, z)
        let basin = hills * coast * mountains * far
        let core = gauss(9_000, -16_000, 3_500)
        let second = gauss(-8_000, -9_500, 2_000)
        var density = 0.35 + 1.4 * core + 0.6 * second
        density *= basin
        // Hillside streets near the camera: a few faint winding lights.
        density += (1 - hills) * 0.04 * (rand > 0.9 ? 1 : 0)

        func line(_ v: Float, spacing: Float, width: Float) -> Float {
            let d = abs((v / spacing - (v / spacing).rounded()) * spacing)
            return max(0, 1 - d / width)
        }
        let major = max(line(x, spacing: 1600, width: 45), line(z, spacing: 1600, width: 45))
        let minor = max(line(x + 200, spacing: 400, width: 25), line(z + 200, spacing: 400, width: 25))
        // Two freeways crossing the basin diagonally.
        let fw1 = line(x - z * 0.55 - 4_000, spacing: 1e6, width: 60)
        let fw2 = line(x + z * 0.8 + 18_000, spacing: 1e6, width: 60)
        let streets = 0.1 + 1.6 * major + 0.45 * minor + 2.5 * max(fw1, fw2) * basin
        let speckle = 0.55 + 0.9 * rand
        let nits = 1.6 * density * streets * speckle
        let sodium = SIMD3<Float>(1.0, 0.52, 0.2)
        let led = SIMD3<Float>(1.0, 0.9, 0.78)
        let mixLED = simd_clamp(core * 1.2 + 0.15, 0, 0.8)
        var c = sodium + (led - sodium) * mixLED
        c /= simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722))
        return c * nits
    }

    static func cityEmissionMap(size: Int) -> TextureAsset {
        var halves = [Float16](repeating: 0, count: size * size * 4)
        var rng = SplitMix64(seed: 42)
        for j in 0..<size {
            for i in 0..<size {
                let u = (Float(i) + 0.5) / Float(size), v = (Float(j) + 0.5) / Float(size)
                let x = boundsMin.x + u * (boundsMax.x - boundsMin.x)
                let z = boundsMin.y + v * (boundsMax.y - boundsMin.y)
                let r = Float(rng.next() % 10_000) / 10_000
                let c = cityEmission(x: x, z: z, rand: r)
                let k = (j * size + i) * 4
                halves[k] = Float16(c.x)
                halves[k + 1] = Float16(c.y)
                halves[k + 2] = Float16(c.z)
                halves[k + 3] = 1
            }
        }
        let bytes = halves.withUnsafeBytes { Array($0) }
        return TextureAsset(name: "city emission", width: size, height: size, format: .rgba16Float, pixels: bytes)
    }
}
