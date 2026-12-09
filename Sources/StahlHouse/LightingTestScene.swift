import DemoKit
import Foundation
import Nightfall
import simd

/// Test scene for the direct lighting group (`--scene lighting`).
///
/// A row of six lights over a floor that is rough at the back (z < 0) and
/// glossy at the front (z > 0), so every light shows both a diffuse pool and
/// a reflection:
///   x = -7.5  rect (cached shadows)       over a thin pole
///   x = -4.5  disk (cached)               over a thick box
///   x = -1.5  tube (cached)               over a ball
///   x =  1.5  sphere (cached)             over a box that moves (dynamic caster)
///   x =  4.5  spot (dynamic)              through a red glass pane, over a thin plate
///   x =  7.5  textured rect (cached)      a vertical panel facing +z; the texture has
///                                         four coloured quadrants and a yellow top bar,
///                                         so its reflection shows whether it is mirrored
/// In front: 400 small sphere lights on the glossy floor (cluster stress test).
/// A dim moon casts cascaded shadows over everything.
struct LightingTestScene: SceneProvider {
    let name = "Lighting test scene"
    let defaultCamera = "default"

    private static let moverName = "moving box"

    var cameras: [String: Camera] {
        func camera(eye: SIMD3<Float>, target: SIMD3<Float>, focal: Float = 24) -> Camera {
            var c = Camera.lookingAt(eye: eye, target: target)
            c.focalLength = focal
            c.aperture = 2.0
            c.shutter = 1.0 / 30.0
            c.iso = 3200
            c.focusDistance = simd_length(target - eye)
            return c
        }
        return [
            "default": camera(eye: SIMD3(0, 4.0, 11), target: SIMD3(0, 0.6, 0), focal: 20),
            "glossy": camera(eye: SIMD3(0, 0.5, 6), target: SIMD3(0, 0.7, -2), focal: 22),
            "ltc": camera(eye: SIMD3(-6, 1.3, 3.2), target: SIMD3(-6, 0.2, 0), focal: 24),
            "field": camera(eye: SIMD3(0, 3.5, 15), target: SIMD3(0, 0, 6), focal: 24),
            "shadows": camera(eye: SIMD3(-1.5, 7, 5), target: SIMD3(-1.5, 0, 0), focal: 20),
            "textured": camera(eye: SIMD3(7.5, 0.8, 4.5), target: SIMD3(7.5, 0.4, 0), focal: 28),
        ]
    }

    func makeScene() throws -> Scene {
        let scene = Scene()

        // Light texture, also shown on the visible panel.
        let lightTex = scene.add(Self.quadrantTexture(size: 128, flipped: false))

        // Materials.
        let rough = scene.add(Material(name: "rough floor", baseColor: SIMD3(0.45, 0.45, 0.45), roughness: 0.85))
        let glossy = scene.add(Material(name: "glossy floor", baseColor: SIMD3(0.18, 0.18, 0.19), roughness: 0.08))
        let plaster = scene.add(Material(name: "plaster", baseColor: SIMD3(0.7, 0.68, 0.65), roughness: 0.6))
        let steel = scene.add(Material(name: "steel", baseColor: SIMD3(0.6, 0.6, 0.62), metallic: 1, roughness: 0.3))
        let redGlass = scene.add(Material.glass(name: "red glass", tint: SIMD3(1.0, 0.18, 0.06)))

        // Floor: rough at the back, glossy at the front.
        let back = scene.add(MeshBuilder.plane(size: SIMD2(40, 20), center: SIMD3(0, 0, -10)).mesh(name: "rough floor", material: rough))
        scene.addInstance(of: back, name: "rough floor")
        let front = scene.add(MeshBuilder.plane(size: SIMD2(40, 20), center: SIMD3(0, 0, 10)).mesh(name: "glossy floor", material: glossy))
        scene.addInstance(of: front, name: "glossy floor")
        // A back wall to catch light and shadows.
        let wall = scene.add(MeshBuilder.box(size: SIMD3(24, 4, 0.2)).mesh(name: "wall", material: plaster))
        scene.addInstance(of: wall, transform: simd_float4x4(translation: SIMD3(0, 2, -3)), name: "wall")

        // Casters.
        let box = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: plaster))
        scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(-7.5, 0.6, 0), scale: SIMD3(0.03, 1.2, 0.03)), name: "thin pole")
        scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(-4.5, 0.3, 0), scale: SIMD3(repeating: 0.6)), name: "thick box")
        let ball = scene.add(MeshBuilder.sphere(radius: 0.25).mesh(name: "ball", material: steel))
        scene.addInstance(of: ball, transform: simd_float4x4(translation: SIMD3(-1.5, 0.25, 0)), name: "ball")
        scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(1.5, 0.2, 0), scale: SIMD3(repeating: 0.4)),
                          flags: .dynamic, name: Self.moverName)
        scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(4.5, 0.5, 0), scale: SIMD3(0.7, 0.02, 0.7)), name: "thin plate")
        let pane = scene.add(MeshBuilder.box(size: SIMD3(0.8, 0.01, 0.8)).mesh(name: "glass pane", material: redGlass))
        scene.addInstance(of: pane, transform: simd_float4x4(translation: SIMD3(4.8, 1.4, 0.3)), name: "red glass pane")

        // Lights, with emitter meshes that do not cast shadows.
        let emitterFlags: InstanceFlags = [.rayTraced, .isStatic, .visible]
        func emitter(_ geometry: MeshGeometry, _ name: String, color: SIMD3<Float>, nits: Float, texture: TextureID? = nil,
                     transform: simd_float4x4 = matrix_identity_float4x4) {
            var m = Material.emissive(name: name, color: color, nits: nits)
            m.emissiveTexture = texture
            m.doubleSided = true
            let id = scene.add(m)
            let mesh = scene.add(geometry.mesh(name: name, material: id))
            scene.addInstance(of: mesh, transform: transform, flags: emitterFlags, name: name)
        }
        let down = SIMD3<Float>(0, -1, 0)
        let warm = ColorMath.blackbody(kelvin: 3000)

        scene.add(AreaLight(shape: .rect(width: 1.0, height: 0.5), transform: AreaLight.transform(at: SIMD3(-7.5, 1.8, 0), facing: down),
                            color: warm, luminance: 600, range: 8, shadowMode: .cached))
        emitter(MeshBuilder.box(size: SIMD3(1.0, 0.02, 0.5), center: SIMD3(-7.5, 1.81, 0)), "rect emitter", color: warm, nits: 600)

        let blue = SIMD3<Float>(0.4, 0.6, 1.0)
        scene.add(AreaLight(shape: .disk(radius: 0.3), transform: AreaLight.transform(at: SIMD3(-4.5, 1.8, 0), facing: down),
                            color: blue, luminance: 800, range: 8, shadowMode: .cached))
        emitter(MeshBuilder.cylinder(radius: 0.3, height: 0.02, center: SIMD3(-4.5, 1.8, 0)), "disk emitter", color: blue, nits: 800)

        let pink = SIMD3<Float>(1.0, 0.35, 0.65)
        scene.add(AreaLight(shape: .tube(length: 1.2, radius: 0.04), transform: simd_float4x4(translation: SIMD3(-1.5, 1.3, 0)),
                            color: pink, luminance: 2500, range: 8, shadowMode: .cached))
        emitter(MeshBuilder.cylinder(radius: 0.04, height: 1.28, center: SIMD3(0, -0.64, 0)), "tube emitter", color: pink, nits: 2500,
                transform: simd_float4x4(translation: SIMD3(-1.5, 1.3, 0), rotation: simd_quatf(angle: -.pi / 2, axis: SIMD3(0, 0, 1))))

        let green = SIMD3<Float>(0.45, 1.0, 0.5)
        scene.add(AreaLight(shape: .sphere(radius: 0.15), transform: simd_float4x4(translation: SIMD3(1.5, 1.2, 0)),
                            color: green, luminance: 6000, range: 8, shadowMode: .cached))
        emitter(MeshBuilder.sphere(radius: 0.15, center: SIMD3(1.5, 1.2, 0)), "sphere emitter", color: green, nits: 6000)

        let cool = ColorMath.blackbody(kelvin: 5000)
        scene.add(AreaLight(shape: .spot(radius: 0.05, innerAngle: 0.2, outerAngle: 0.4),
                            transform: AreaLight.transform(at: SIMD3(5.2, 3.2, 0.6), facing: SIMD3(4.5, 0, 0) - SIMD3(5.2, 3.2, 0.6)),
                            color: cool, luminance: 1.5e5, range: 10, shadowMode: .dynamic))
        emitter(MeshBuilder.sphere(radius: 0.05, center: SIMD3(5.2, 3.2, 0.6)), "spot emitter", color: cool, nits: 1.5e5)

        // Textured rect: vertical, facing +z. Its right axis is -x, so the
        // texture's left edge is at -x as seen from the front.
        scene.add(AreaLight(shape: .rect(width: 1.0, height: 1.0), transform: AreaLight.transform(at: SIMD3(7.5, 1.0, -1.0), facing: SIMD3(0, 0, 1)),
                            luminance: 150, texture: lightTex, range: 8, shadowMode: .cached))
        // Visible panel: u along +x, v along -y (texture row 0 at the top).
        emitter(MeshBuilder.quad(center: SIMD3(7.5, 1.0, -1.0), u: SIMD3(1, 0, 0), v: SIMD3(0, -1, 0), halfU: 0.5, halfV: 0.5),
                "textured emitter", color: SIMD3(1, 1, 1), nits: 150, texture: lightTex)

        // 400 small lights on the glossy floor, 20 x 20, random colours.
        var rng = SplitMix64(seed: 11)
        for j in 0..<20 {
            for i in 0..<20 {
                let p = SIMD3<Float>(-9.5 + Float(i), 0.08, 3.0 + Float(j) * 0.6)
                let hue = Float.random(in: 0..<1, using: &rng)
                let c = Self.hueColor(hue)
                scene.add(AreaLight(shape: .sphere(radius: 0.03), transform: simd_float4x4(translation: p), color: c,
                                    luminance: 8000, range: 1.6, volumetric: false))
            }
        }

        scene.environment.moon.direction = simd_normalize(SIMD3(-0.4, 0.55, -0.7))
        scene.environment.moon.illuminance = 0.1
        scene.environment.ambient = SIMD3(0.002, 0.0025, 0.0035)
        return scene
    }

    func update(scene: Scene, time: Double) {
        guard let i = scene.instances.firstIndex(where: { $0.name == Self.moverName }) else { return }
        let x = 1.5 + 0.45 * Float(sin(time * 1.3))
        scene.instances[i].transform = simd_float4x4(translation: SIMD3(x, 0.2, 0), scale: SIMD3(repeating: 0.4))
    }

    static func hueColor(_ h: Float) -> SIMD3<Float> {
        let r = simd_clamp(abs(h * 6 - 3) - 1, 0, 1)
        let g = simd_clamp(2 - abs(h * 6 - 2), 0, 1)
        let b = simd_clamp(2 - abs(h * 6 - 4), 0, 1)
        return SIMD3(r, g, b) * 0.8 + 0.2
    }

    /// Four quadrants (red top-left, green top-right, blue bottom-left, white
    /// bottom-right) with a yellow bar along the top: any mirroring shows.
    static func quadrantTexture(size: Int, flipped: Bool) -> TextureAsset {
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let row = flipped ? size - 1 - y : y
                let top = row < size / 2, left = x < size / 2
                var c: SIMD3<Float> = top ? (left ? SIMD3(1, 0.1, 0.05) : SIMD3(0.1, 1, 0.1)) : (left ? SIMD3(0.1, 0.2, 1) : SIMD3(1, 1, 1))
                if row < size / 10 { c = SIMD3(1, 0.85, 0.1) }
                let i = (y * size + x) * 4
                pixels[i] = UInt8(ColorMath.linearToSrgb(c.x) * 255)
                pixels[i + 1] = UInt8(ColorMath.linearToSrgb(c.y) * 255)
                pixels[i + 2] = UInt8(ColorMath.linearToSrgb(c.z) * 255)
            }
        }
        return TextureAsset(name: flipped ? "light quadrants (flipped)" : "light quadrants", width: size, height: size,
                            format: .rgba8Unorm_srgb, pixels: pixels)
    }
}
