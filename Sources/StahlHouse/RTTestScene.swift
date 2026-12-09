import DemoKit
import Foundation
import Nightfall
import simd

/// Test scene for the ray-tracing passes (diffuse GI and reflections), built
/// so that their mistakes are easy to see:
///
/// - a closed room with one window opening in the left wall (moonlight comes in),
/// - a warm emissive panel on the back wall (lights the room only through GI rays),
/// - a red right wall (colour bleeding onto floor and ceiling) with a bright green
///   emissive panel just outside it (any green inside the room is a light leak),
/// - a tiny, very bright emissive sphere on a table (firefly test),
/// - three floor strips: polished (mirror-like), glossy and rough,
/// - a mirror on the back wall and coloured objects behind the default camera,
///   which must show up in the mirror and on the polished floor,
/// - one ceiling area light (direct light, so its bounce is GI), and a second one
///   that switches on at frame N when `NIGHTFALL_RT_SWITCH=N` is set (reactivity test).
struct RTTestScene: SceneProvider {
    let name = "Ray tracing test room"
    let defaultCamera = "default"

    /// Frame at which the switchable light turns on (`NIGHTFALL_RT_SWITCH`), or nil.
    private let switchFrame: Int? = ProcessInfo.processInfo.environment["NIGHTFALL_RT_SWITCH"].flatMap { Int($0) }
    private static let switchLightIndex = 1

    var cameras: [String: Camera] {
        func camera(eye: SIMD3<Float>, target: SIMD3<Float>, focal: Float = 20) -> Camera {
            var c = Camera.lookingAt(eye: eye, target: target)
            c.focalLength = focal
            c.aperture = 2.0
            c.shutter = 1.0 / 30.0
            c.iso = 400           // EV100 ≈ 4.9, a dim interior
            c.focusDistance = simd_length(target - eye)
            return c
        }
        return [
            "default": camera(eye: SIMD3(0, 1.6, 2.4), target: SIMD3(0, 1.0, -3), focal: 16),
            "mirror": camera(eye: SIMD3(0.2, 1.5, 0.2), target: SIMD3(1.8, 1.4, -4.9), focal: 24),
            "floor": camera(eye: SIMD3(-3.4, 0.6, 2.4), target: SIMD3(1.5, 0.1, -4), focal: 18),
            "redwall": camera(eye: SIMD3(-2.8, 1.3, 1.0), target: SIMD3(4, 0.9, -2), focal: 20),
            "table": camera(eye: SIMD3(-1.6, 1.3, 0.4), target: SIMD3(-0.5, 0.8, -1.0), focal: 28),
            "back": camera(eye: SIMD3(0, 1.6, -3.5), target: SIMD3(0, 1.0, 3), focal: 16),
            "outside": camera(eye: SIMD3(-9, 2.2, 4), target: SIMD3(-3, 1.2, -1.5), focal: 20),
        ]
    }

    func makeScene() throws -> Scene {
        let scene = Scene()

        // Materials.
        let plaster = scene.add(Material(name: "white plaster", baseColor: SIMD3(0.72, 0.71, 0.68), roughness: 0.85))
        let ceiling = scene.add(Material(name: "tan ceiling", baseColor: SIMD3(0.62, 0.50, 0.36), roughness: 0.85))
        let redPaint = scene.add(Material(name: "red paint", baseColor: SIMD3(0.70, 0.07, 0.05), roughness: 0.7))
        let polished = scene.add(Material(name: "polished stone", baseColor: SIMD3(0.10, 0.10, 0.11), roughness: 0.03))
        let glossy = scene.add(Material(name: "glossy tan floor", baseColor: SIMD3(0.45, 0.36, 0.26), roughness: 0.25))
        let concrete = scene.add(Material(name: "rough concrete", baseColor: SIMD3(0.42, 0.41, 0.39), roughness: 0.75))
        let mirror = scene.add(Material(name: "mirror", baseColor: SIMD3(0.95, 0.95, 0.95), metallic: 1, roughness: 0.0))
        let chrome = scene.add(Material(name: "chrome", baseColor: SIMD3(0.95, 0.93, 0.88), metallic: 1, roughness: 0.1))
        let white = scene.add(Material(name: "white", baseColor: SIMD3(0.8, 0.8, 0.8), roughness: 0.6))
        let blue = scene.add(Material(name: "blue", baseColor: SIMD3(0.05, 0.15, 0.6), roughness: 0.4))
        let yellow = scene.add(Material(name: "yellow", baseColor: SIMD3(0.8, 0.6, 0.05), roughness: 0.5))
        let wood = scene.add(Material(name: "wood", baseColor: SIMD3(0.35, 0.2, 0.1), roughness: 0.55))
        let grass = scene.add(Material(name: "ground", baseColor: SIMD3(0.10, 0.12, 0.08), roughness: 0.9))
        let warmPanel = scene.add(Material.emissive(name: "warm panel", color: ColorMath.blackbody(kelvin: 2700), nits: 400))
        let greenPanel = scene.add(Material.emissive(name: "green leak panel", color: SIMD3(0.1, 1.0, 0.15), nits: 1500))
        let hotSphere = scene.add(Material.emissive(name: "hot sphere", color: ColorMath.blackbody(kelvin: 3200), nits: 20000))

        let unitBox = MeshBuilder.box(size: SIMD3(1, 1, 1))
        func boxMesh(_ name: String, _ material: MaterialID) -> MeshID {
            scene.add(unitBox.mesh(name: name, material: material))
        }
        /// An axis-aligned box from `lo` to `hi`.
        func place(_ mesh: MeshID, _ lo: SIMD3<Float>, _ hi: SIMD3<Float>, _ name: String) {
            scene.addInstance(of: mesh, transform: simd_float4x4(translation: (lo + hi) * 0.5, scale: hi - lo), name: name)
        }

        let plasterBox = boxMesh("plaster box", plaster)
        let ceilingBox = boxMesh("ceiling box", ceiling)
        let redBox = boxMesh("red box", redPaint)

        // Room interior: x -4…4, z -5…3, y 0…3. Walls are 0.2 m thick.
        place(boxMesh("polished floor", polished), SIMD3(-4.2, -0.1, -5.2), SIMD3(-1.33, 0, 3.2), "floor polished")
        place(boxMesh("glossy floor", glossy), SIMD3(-1.33, -0.1, -5.2), SIMD3(1.33, 0, 3.2), "floor glossy")
        place(boxMesh("rough floor", concrete), SIMD3(1.33, -0.1, -5.2), SIMD3(4.2, 0, 3.2), "floor rough")
        place(ceilingBox, SIMD3(-4.2, 3, -5.2), SIMD3(4.2, 3.2, 3.2), "ceiling")
        place(plasterBox, SIMD3(-4.2, 0, -5.2), SIMD3(4.2, 3, -5.0), "back wall")
        place(plasterBox, SIMD3(-4.2, 0, 3.0), SIMD3(4.2, 3, 3.2), "front wall")
        place(redBox, SIMD3(4.0, 0, -5.0), SIMD3(4.2, 3, 3.0), "red wall")
        // Left wall with a window opening: z -3.5…0.5, y 0.8…2.2.
        place(plasterBox, SIMD3(-4.2, 0, -5.0), SIMD3(-4.0, 0.8, 3.0), "left wall sill")
        place(plasterBox, SIMD3(-4.2, 2.2, -5.0), SIMD3(-4.0, 3, 3.0), "left wall lintel")
        place(plasterBox, SIMD3(-4.2, 0.8, -5.0), SIMD3(-4.0, 2.2, -3.5), "left wall back")
        place(plasterBox, SIMD3(-4.2, 0.8, 0.5), SIMD3(-4.0, 2.2, 3.0), "left wall front")

        // Outside: ground, and the green panel facing the outer face of the red wall.
        let ground = scene.add(MeshBuilder.plane(size: SIMD2(80, 80), segments: SIMD2(4, 4), center: SIMD3(0, -0.05, 0))
            .mesh(name: "ground", material: grass))
        scene.addInstance(of: ground, name: "ground")
        place(boxMesh("green panel", greenPanel), SIMD3(4.5, 0.2, -3.5), SIMD3(4.55, 2.6, -0.5), "green panel")

        // Back wall: warm emissive panel and a mirror.
        place(boxMesh("warm panel", warmPanel), SIMD3(-2.8, 1.4, -5.0), SIMD3(-1.4, 2.1, -4.95), "warm panel")
        place(boxMesh("mirror", mirror), SIMD3(0.9, 0.6, -5.0), SIMD3(3.1, 2.4, -4.97), "mirror")

        // Objects in the room.
        place(boxMesh("white box", white), SIMD3(-2.0, 0, -3.2), SIMD3(-1.2, 0.8, -2.4), "white box")
        let cylinder = scene.add(MeshBuilder.cylinder(radius: 0.3, height: 1.2).mesh(name: "blue cylinder", material: blue))
        scene.addInstance(of: cylinder, transform: simd_float4x4(translation: SIMD3(0.6, 0, -3.3)), name: "blue cylinder")
        let sphere = MeshBuilder.sphere(radius: 1)
        let chromeSphere = scene.add(sphere.mesh(name: "chrome sphere", material: chrome))
        scene.addInstance(of: chromeSphere, transform: simd_float4x4(translation: SIMD3(2.6, 0.45, -1.8), scale: SIMD3(repeating: 0.45)),
                          name: "chrome sphere")
        // Table with the hot sphere on it.
        let woodBox = boxMesh("wood", wood)
        place(woodBox, SIMD3(-1.1, 0.72, -1.3), SIMD3(0.1, 0.77, -0.7), "table top")
        for (x, z) in [(-1.05, -1.25), (0.05, -1.25), (-1.05, -0.75), (0.05, -0.75)] as [(Float, Float)] {
            place(woodBox, SIMD3(x - 0.03, 0, z - 0.03), SIMD3(x + 0.03, 0.72, z + 0.03), "table leg")
        }
        let hot = scene.add(sphere.mesh(name: "hot sphere", material: hotSphere))
        scene.addInstance(of: hot, transform: simd_float4x4(translation: SIMD3(-0.5, 0.81, -1.0), scale: SIMD3(repeating: 0.04)),
                          name: "hot sphere")
        // Behind the default camera (seen in the mirror and on the polished floor).
        place(boxMesh("yellow box", yellow), SIMD3(-1.6, 0, 2.0), SIMD3(-0.6, 1.0, 2.9), "yellow box")
        let blueSphere = scene.add(sphere.mesh(name: "blue sphere", material: blue))
        scene.addInstance(of: blueSphere, transform: simd_float4x4(translation: SIMD3(1.5, 0.5, 2.3), scale: SIMD3(repeating: 0.5)),
                          name: "blue sphere")

        // Lights. The ceiling light is the main direct light; its bounce is GI.
        scene.add(AreaLight(shape: .rect(width: 1.0, height: 0.4),
                            transform: AreaLight.transform(at: SIMD3(0.5, 2.95, -1.5), facing: SIMD3(0, -1, 0)),
                            color: ColorMath.blackbody(kelvin: 3000), luminance: 2000, range: 15, shadowMode: .cached))
        // Switchable light (index 1): off until `switchFrame`, or always on when the variable is unset.
        scene.add(AreaLight(shape: .disk(radius: 0.2),
                            transform: AreaLight.transform(at: SIMD3(2.8, 2.95, 1.2), facing: SIMD3(0, -1, 0)),
                            color: SIMD3(0.45, 0.6, 1.0), luminance: switchFrame == nil ? 3000 : 0, range: 12))

        scene.environment.moon.direction = simd_normalize(SIMD3(-0.75, 0.45, -0.2))
        scene.environment.moon.illuminance = 0.25
        scene.environment.ambient = SIMD3(0.002, 0.0025, 0.0035)
        return scene
    }

    func update(scene: Scene, time: Double) {
        guard let switchFrame, scene.areaLights.count > Self.switchLightIndex else { return }
        let frame = Int((time * 60).rounded())
        scene.areaLights[Self.switchLightIndex].luminance = frame >= switchFrame ? 3000 : 0
    }
}
