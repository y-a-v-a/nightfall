import DemoKit
import Foundation
import Nightfall
import simd

/// PLACEHOLDER content: a small test scene that exercises every scene feature
/// the renderer supports. It will be replaced by the real Stahl House and Los
/// Angeles content (another `SceneProvider`).
///
/// Contents: a textured ground plane, boxes and spheres with varied materials
/// (one emissive, one metallic, one normal-mapped, one with procedural
/// windows), one rotating box (moving instance), area lights of every shape
/// and several colours, a few thousand distant lights on a far plane, a pool
/// of water, and a dim moon.
struct DemoScene: SceneProvider {
    let name = "Placeholder scene"
    let defaultCamera = "default"

    /// Name of the rotating box, found again in `update`.
    private static let spinnerName = "spinner"

    var cameras: [String: Camera] {
        func camera(eye: SIMD3<Float>, target: SIMD3<Float>, focal: Float = 24) -> Camera {
            var c = Camera.lookingAt(eye: eye, target: target)
            c.focalLength = focal
            c.aperture = 2.0
            c.shutter = 1.0 / 30.0
            c.iso = 3200          // EV100 ≈ 1.9
            c.focusDistance = simd_length(target - eye)
            return c
        }
        return [
            "default": camera(eye: SIMD3(0, 2.2, 13), target: SIMD3(0, 1.0, 0)),
            "overview": camera(eye: SIMD3(14, 11, 16), target: SIMD3(0, 0, 0), focal: 20),
            "close": camera(eye: SIMD3(-2.5, 1.2, 4.0), target: SIMD3(-1.0, 0.8, 0), focal: 35),
            "low": camera(eye: SIMD3(6, 0.4, 7), target: SIMD3(-2, 1.5, -2), focal: 18),
        ]
    }

    func makeScene() throws -> Scene {
        let scene = Scene()

        // Textures (procedural, so the texture table is exercised by raster and ray tracing).
        let checker = scene.add(Self.checkerTexture(size: 256, a: SIMD3(0.42, 0.40, 0.37), b: SIMD3(0.22, 0.21, 0.20)))
        let tiles = scene.add(Self.tileNormalMap(size: 256, tiles: 4))

        // Materials.
        var ground = Material(name: "ground", baseColor: SIMD3(1, 1, 1), roughness: 0.85)
        ground.baseColorTexture = checker
        let groundID = scene.add(ground)
        let plaster = scene.add(Material(name: "plaster", baseColor: SIMD3(0.75, 0.73, 0.70), roughness: 0.7))
        let redPaint = scene.add(Material(name: "red paint", baseColor: SIMD3(0.55, 0.06, 0.04), roughness: 0.35))
        let chrome = scene.add(Material(name: "chrome", baseColor: SIMD3(0.95, 0.93, 0.88), metallic: 1, roughness: 0.12))
        let gold = scene.add(Material(name: "brushed gold", baseColor: SIMD3(1.0, 0.78, 0.34), metallic: 1, roughness: 0.4))
        var tiled = Material(name: "tiled", baseColor: SIMD3(0.2, 0.35, 0.55), roughness: 0.3)
        tiled.normalTexture = tiles
        let tiledID = scene.add(tiled)
        let warmPanel = scene.add(Material.emissive(name: "warm panel", color: ColorMath.blackbody(kelvin: 2700), nits: 400))
        var tower = Material(name: "tower facade", baseColor: SIMD3(0.18, 0.19, 0.21), roughness: 0.6)
        var windows = ProceduralWindows()
        windows.cellsPerMetre = SIMD2(0.7, 0.33)
        windows.litFraction = 0.35
        windows.luminance = 60
        windows.seed = 3
        tower.proceduralWindows = windows
        let towerID = scene.add(tower)
        let darkSteel = scene.add(Material(name: "dark steel", baseColor: SIMD3(0.04, 0.04, 0.045), metallic: 1, roughness: 0.5))

        // Geometry.
        let groundMesh = scene.add(MeshBuilder.plane(size: SIMD2(80, 80), segments: SIMD2(8, 8)).mesh(name: "ground", material: groundID))
        scene.addInstance(of: groundMesh, name: "ground")

        let unitBox = MeshBuilder.box(size: SIMD3(1, 1, 1))
        let boxPlaster = scene.add(unitBox.mesh(name: "box", material: plaster))
        // A long low block (a stand-in for the house), a pillar and a cube.
        scene.addInstance(of: boxPlaster, transform: simd_float4x4(translation: SIMD3(-1, 0.4, -3), scale: SIMD3(8, 0.8, 3)), name: "block")
        scene.addInstance(of: boxPlaster, transform: simd_float4x4(translation: SIMD3(3.5, 1.5, -2), scale: SIMD3(0.6, 3, 0.6)), name: "pillar")
        scene.addInstance(of: boxPlaster, transform: simd_float4x4(translation: SIMD3(-4.5, 0.5, 1.5),
                                                                  rotation: simd_quatf(angle: 0.5, axis: SIMD3(0, 1, 0)), scale: SIMD3(1, 1, 1)),
                          name: "cube")

        let tiledBox = scene.add(MeshBuilder.box(size: SIMD3(1.6, 1.6, 1.6)).mesh(name: "tiled box", material: tiledID))
        scene.addInstance(of: tiledBox, transform: simd_float4x4(translation: SIMD3(-2.6, 0.8, 0.6),
                                                                rotation: simd_quatf(angle: -0.4, axis: SIMD3(0, 1, 0))), name: "tiled box")

        let spinnerMesh = scene.add(MeshBuilder.box(size: SIMD3(1.2, 1.2, 1.2)).mesh(name: "spinner", material: redPaint))
        scene.addInstance(of: spinnerMesh, transform: simd_float4x4(translation: SIMD3(2.0, 0.9, 1.5)), flags: .dynamic, name: Self.spinnerName)

        let sphere = MeshBuilder.sphere(radius: 0.7)
        let chromeSphere = scene.add(sphere.mesh(name: "chrome sphere", material: chrome))
        scene.addInstance(of: chromeSphere, transform: simd_float4x4(translation: SIMD3(0, 0.7, 1.2)), name: "chrome sphere")
        let goldSphere = scene.add(sphere.mesh(name: "gold sphere", material: gold))
        scene.addInstance(of: goldSphere, transform: simd_float4x4(translation: SIMD3(-0.9, 0.5, 3.0), scale: SIMD3(repeating: 0.7)), name: "gold sphere")
        let redSphere = scene.add(sphere.mesh(name: "red sphere", material: redPaint))
        scene.addInstance(of: redSphere, transform: simd_float4x4(translation: SIMD3(1.2, 0.45, 3.4), scale: SIMD3(repeating: 0.65)), name: "red sphere")

        let panel = scene.add(MeshBuilder.box(size: SIMD3(1.8, 0.9, 0.08)).mesh(name: "panel", material: warmPanel))
        scene.addInstance(of: panel, transform: simd_float4x4(translation: SIMD3(-1.5, 1.3, -1.45)), name: "emissive panel")

        let towerMesh = scene.add(MeshBuilder.box(size: SIMD3(6, 24, 6)).mesh(name: "tower", material: towerID))
        scene.addInstance(of: towerMesh, transform: simd_float4x4(translation: SIMD3(9, 12, -14)), name: "tower")

        // An extruded I-beam (tests concave extrusion).
        let beamProfile: [SIMD2<Float>] = [
            SIMD2(-0.15, -0.2), SIMD2(0.15, -0.2), SIMD2(0.15, -0.17), SIMD2(0.02, -0.17),
            SIMD2(0.02, 0.17), SIMD2(0.15, 0.17), SIMD2(0.15, 0.2), SIMD2(-0.15, 0.2),
            SIMD2(-0.15, 0.17), SIMD2(-0.02, 0.17), SIMD2(-0.02, -0.17), SIMD2(-0.15, -0.17),
        ]
        let beam = scene.add(MeshBuilder.extrude(profile: beamProfile, depth: 8).mesh(name: "I-beam", material: darkSteel))
        scene.addInstance(of: beam, transform: simd_float4x4(translation: SIMD3(-1, 2.6, -3), rotation: simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0))),
                          name: "beam")
        let column = scene.add(MeshBuilder.cylinder(radius: 0.12, height: 2.4).mesh(name: "column", material: darkSteel))
        for x: Float in [-4.6, 2.6] {
            scene.addInstance(of: column, transform: simd_float4x4(translation: SIMD3(x, 0, -1.6)), name: "column")
        }

        // Area lights: every shape, several colours. Luminance in nits.
        func down(at p: SIMD3<Float>) -> simd_float4x4 {
            AreaLight.transform(at: p, facing: SIMD3(0, -1, 0))
        }
        scene.add(AreaLight(shape: .rect(width: 1.2, height: 0.4), transform: down(at: SIMD3(-1, 2.35, 0.2)),
                            color: ColorMath.blackbody(kelvin: 3000), luminance: 1500, range: 14, shadowMode: .cached))
        scene.add(AreaLight(shape: .disk(radius: 0.25), transform: down(at: SIMD3(2.4, 3.2, 3.0)),
                            color: SIMD3(0.35, 0.55, 1.0), luminance: 3000, range: 12))
        scene.add(AreaLight(shape: .tube(length: 1.5, radius: 0.03), transform: simd_float4x4(translation: SIMD3(-4.0, 1.8, -1.3)),
                            color: SIMD3(1.0, 0.3, 0.6), luminance: 6000, range: 10))
        scene.add(AreaLight(shape: .sphere(radius: 0.1), transform: simd_float4x4(translation: SIMD3(4.5, 0.6, 2.5)),
                            color: SIMD3(0.4, 1.0, 0.45), luminance: 8000, range: 9))
        // A spot aimed at the chrome sphere.
        let spotTransform = AreaLight.transform(at: SIMD3(0, 4.5, 4), facing: SIMD3(0, 0.7, 1.2) - SIMD3(0, 4.5, 4))
        scene.add(AreaLight(shape: .spot(radius: 0.05, innerAngle: 0.25, outerAngle: 0.45), transform: spotTransform,
                            color: ColorMath.blackbody(kelvin: 4500), luminance: 2.0e5, range: 18, shadowMode: .dynamic))

        // Distant lights: a few thousand on a plane far below and away (a stand-in city).
        var rng = SplitMix64(seed: 7)
        var city: [DistantLight] = []
        for _ in 0..<4000 {
            let x = Float.random(in: -1500...1500, using: &rng)
            let z = Float.random(in: -2500 ... -300, using: &rng)
            let warm = Float.random(in: 0...1, using: &rng)
            let color = warm < 0.7 ? ColorMath.blackbody(kelvin: 2200) : ColorMath.blackbody(kelvin: 5000)
            city.append(DistantLight(position: SIMD3(x, -120, z), color: color, intensity: Float.random(in: 200...3000, using: &rng),
                                     size: 0.3, flickerSeed: Float.random(in: 0..<1, using: &rng)))
        }
        scene.distantLights = city

        // A pool (invisible until WaterPass is implemented).
        scene.add(WaterSurface(geometry: .plane(center: SIMD3(4.5, 0.02, 6), size: SIMD2(4, 6))))

        // Night environment with a dim moon.
        scene.environment.moon.direction = simd_normalize(SIMD3(-0.4, 0.5, -0.75))
        scene.environment.moon.illuminance = 0.1
        scene.environment.ambient = SIMD3(0.003, 0.0035, 0.005)
        return scene
    }

    func update(scene: Scene, time: Double) {
        guard let i = scene.instances.firstIndex(where: { $0.name == Self.spinnerName }) else { return }
        let angle = Float(time) * 0.8
        scene.instances[i].transform = simd_float4x4(translation: SIMD3(2.0, 0.9, 1.5),
                                                     rotation: simd_quatf(angle: angle, axis: simd_normalize(SIMD3(0.2, 1, 0.1))))
    }

    // MARK: Procedural textures

    static func checkerTexture(size: Int, a: SIMD3<Float>, b: SIMD3<Float>) -> TextureAsset {
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let c = ((x / (size / 2)) + (y / (size / 2))) % 2 == 0 ? a : b
                let i = (y * size + x) * 4
                pixels[i] = UInt8(ColorMath.linearToSrgb(c.x) * 255)
                pixels[i + 1] = UInt8(ColorMath.linearToSrgb(c.y) * 255)
                pixels[i + 2] = UInt8(ColorMath.linearToSrgb(c.z) * 255)
            }
        }
        return TextureAsset(name: "checker", width: size, height: size, format: .rgba8Unorm_srgb, pixels: pixels)
    }

    /// Bevelled square tiles as a tangent-space normal map (rg = xy, b = z).
    static func tileNormalMap(size: Int, tiles: Int) -> TextureAsset {
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        let cell = Float(size) / Float(tiles)
        for y in 0..<size {
            for x in 0..<size {
                let fx = Float(x).truncatingRemainder(dividingBy: cell) / cell
                let fy = Float(y).truncatingRemainder(dividingBy: cell) / cell
                let bevel: Float = 0.12
                var n = SIMD3<Float>(0, 0, 1)
                if fx < bevel { n.x = -0.7 } else if fx > 1 - bevel { n.x = 0.7 }
                if fy < bevel { n.y = -0.7 } else if fy > 1 - bevel { n.y = 0.7 }
                n = simd_normalize(n)
                let i = (y * size + x) * 4
                pixels[i] = UInt8((n.x * 0.5 + 0.5) * 255)
                pixels[i + 1] = UInt8((n.y * 0.5 + 0.5) * 255)
                pixels[i + 2] = UInt8((n.z * 0.5 + 0.5) * 255)
            }
        }
        return TextureAsset(name: "tile normals", width: size, height: size, format: .rgba8Unorm, pixels: pixels)
    }
}

/// Small deterministic random generator so the scene is the same every run.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
