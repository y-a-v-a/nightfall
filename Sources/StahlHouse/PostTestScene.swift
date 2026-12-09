import DemoKit
import Foundation
import Nightfall
import simd

/// Test content for the presentation chain (temporal resolve, exposure, depth
/// of field, bloom, lens, tone mapping). Selected with `--scene post`.
///
/// Contents:
///   - a dark asphalt ground stretching to the horizon;
///   - a field of ~4000 emissive spheres from 4 m to 1.5 km away, with
///     luminance spread log-uniformly from 1 to 1,000,000 nits and city-light
///     colours (sodium, LED white, red tail light, green and magenta neon,
///     blue). Most of the far ones are smaller than a pixel;
///   - thin, high-contrast geometry for aliasing: power-line wires, a steel
///     railing and a wire-mesh fence lit by a street light;
///   - a near object (a vase on a plinth) 1.2 m from the `field` camera, for
///     foreground depth of field;
///   - a luminance/colour ramp wall: 7 colour rows × 21 luminance stops
///     (0.125 to 131,072 nits), with a matte wall lit at a grazing angle next
///     to it for a smooth dark gradient (banding check);
///   - one isolated sub-pixel 50,000-nit light against black (bloom kernel).
struct PostTestScene: SceneProvider {
    let name = "Post test scene"
    let defaultCamera = "field"

    /// Ramp wall placement (far from the field, facing +Z).
    static let rampOrigin = SIMD3<Float>(400, 0, 0)
    /// Isolated light for the point-spread-function test.
    static let pixelLight = SIMD3<Float>(-400, 1.5, -60)

    var cameras: [String: Camera] {
        func camera(eye: SIMD3<Float>, target: SIMD3<Float>, focal: Float = 24, aperture: Float = 4,
                    focus: Float? = nil, iso: Float = 1600, shutter: Float = 1.0 / 30.0) -> Camera {
            var c = Camera.lookingAt(eye: eye, target: target)
            c.focalLength = focal
            c.aperture = aperture
            c.shutter = shutter
            c.iso = iso
            c.focusDistance = focus ?? simd_length(target - eye)
            return c
        }
        let r = Self.rampOrigin
        return [
            // EV100 = log2(16 / (1/30) · 100 / 1600) ≈ 4.9 at f/4: too dark for night; use f/2 ISO 3200 → EV100 ≈ 1.9.
            "field": camera(eye: SIMD3(0, 1.6, 0), target: SIMD3(0, 0.9, -40), aperture: 2, focus: 25, iso: 3200),
            // Horizon only: nearly every light is sub-pixel.
            "far": camera(eye: SIMD3(0, 3, 0), target: SIMD3(0, 2, -400), focal: 50, aperture: 2, focus: 400, iso: 3200),
            // Close on the wires, railing and fence.
            "wires": camera(eye: SIMD3(-3, 1.4, -2), target: SIMD3(1.5, 1.6, -12), focal: 35, aperture: 2, iso: 3200),
            // Shallow focus on the vase; the light field behind becomes bokeh (render with --dof).
            "bokeh": camera(eye: SIMD3(0.1, 1.25, 0.2), target: SIMD3(0.35, 1.15, -1.3), focal: 50, aperture: 1.4,
                            focus: 1.52, iso: 1600),
            // The ramp wall, head on.
            "ramp": camera(eye: r + SIMD3(0, 2.7, 9.5), target: r + SIMD3(0, 2.7, 0), focal: 24, aperture: 2, iso: 3200),
            // One isolated light against black, centred: inspect the bloom kernel.
            "pixel": camera(eye: SIMD3(-400, 1.5, 0), target: Self.pixelLight, focal: 35, aperture: 2, iso: 3200),
        ]
    }

    func makeScene() throws -> Scene {
        let scene = Scene()
        var rng = SplitMix64(seed: 2024)

        // MARK: Materials
        let asphalt = scene.add(Material(name: "asphalt", baseColor: SIMD3(0.035, 0.034, 0.033), roughness: 0.92))
        let steel = scene.add(Material(name: "galvanised steel", baseColor: SIMD3(0.62, 0.62, 0.64), metallic: 1, roughness: 0.35))
        let wire = scene.add(Material(name: "wire", baseColor: SIMD3(0.02, 0.02, 0.02), metallic: 0.2, roughness: 0.6))
        let paleConcrete = scene.add(Material(name: "pale concrete", baseColor: SIMD3(0.55, 0.53, 0.5), roughness: 0.8))
        let matteGrey = scene.add(Material(name: "matte grey", baseColor: SIMD3(0.18, 0.18, 0.18), roughness: 1))
        let black = scene.add(Material(name: "black velvet", baseColor: SIMD3(0.005, 0.005, 0.005), roughness: 1))
        let glaze = scene.add(Material(name: "glazed ceramic", baseColor: SIMD3(0.65, 0.12, 0.06), roughness: 0.18))

        // City-light palette (normalised linear Rec.709 colours).
        let palette: [SIMD3<Float>] = [
            SIMD3(1.0, 0.42, 0.06),                 // low/high-pressure sodium
            ColorMath.blackbody(kelvin: 4800),      // LED white
            SIMD3(1.0, 0.03, 0.015),                // red tail light
            SIMD3(0.08, 1.0, 0.25),                 // green neon / traffic light
            SIMD3(1.0, 0.08, 0.55),                 // magenta neon
            SIMD3(0.12, 0.35, 1.0),                 // blue LED
            ColorMath.blackbody(kelvin: 2700),      // warm incandescent
        ]
        // One material per (colour, luminance stop): 7 × 21 stops of 2^k nits, k = 0…20 (1 nit … ~1M nits).
        var emissive: [[MaterialID]] = []
        for (ci, c) in palette.enumerated() {
            var row: [MaterialID] = []
            for k in 0...20 {
                row.append(scene.add(Material.emissive(name: "light \(ci) 2^\(k)", color: c, nits: pow(2, Float(k)))))
            }
            emissive.append(row)
        }

        // MARK: Ground
        let ground = scene.add(MeshBuilder.plane(size: SIMD2(4000, 4000), segments: SIMD2(16, 16)).mesh(name: "ground", material: asphalt))
        scene.addInstance(of: ground, name: "ground")

        // MARK: Light field
        // Merge spheres per material so the field is ~150 meshes, not 4000 instances.
        let ball = MeshBuilder.sphere(radius: 1, segments: 10, rings: 6)
        var merged: [Int: MeshGeometry] = [:]
        func addLight(at p: SIMD3<Float>, radius: Float, colour: Int, stop: Int) {
            let key = colour * 32 + stop
            merged[key, default: MeshGeometry()].append(ball, transform: simd_float4x4(translation: p, scale: SIMD3(repeating: radius)))
        }
        for _ in 0..<4000 {
            // Distance from 6 m to 1500 m, biased far (most lights end up smaller than a pixel).
            let d = 6 * pow(1500 / 6, pow(Float.random(in: 0...1, using: &rng), 0.45))
            let angle = Float.random(in: -0.75...0.75, using: &rng)
            let p = SIMD3(sin(angle) * d, Float.random(in: 0.3...3.5, using: &rng) + (d > 200 ? d * 0.004 : 0), -cos(angle) * d)
            let colour = Int.random(in: 0..<palette.count, using: &rng)
            let stop = Int.random(in: 0...20, using: &rng)
            addLight(at: p, radius: Float.random(in: 0.03...0.12, using: &rng), colour: colour, stop: stop)
        }
        // A few near lamps on poles, so there are bright resolved discs close by too.
        for (i, x) in [-6.0, 5.0, -3.0, 9.0].enumerated() {
            let p = SIMD3<Float>(Float(x), 3.2, -8 - Float(i) * 7)
            addLight(at: p, radius: 0.09, colour: i % 2 == 0 ? 0 : 1, stop: 16)
        }
        for (key, geometry) in merged.sorted(by: { $0.key < $1.key }) {
            let m = emissive[key / 32][key % 32]
            let mesh = scene.add(geometry.mesh(name: "lights \(key)", material: m))
            scene.addInstance(of: mesh, flags: [.isStatic, .visible], name: "lights \(key)")
        }

        // MARK: Thin geometry
        // Power lines: three 1 cm wires sagging across the view at 12–30 m.
        var wires = MeshGeometry()
        let wireSegment = MeshBuilder.cylinder(radius: 0.006, height: 1, segments: 6, capped: false)
        for (k, z) in [-12.0, -20.0, -30.0].enumerated() {
            let y0: Float = 5.5 + Float(k) * 0.4
            let n = 48
            var prev = SIMD3<Float>(-40, y0, Float(z))
            for s in 1...n {
                let t = Float(s) / Float(n)
                let x = -40 + 80 * t
                let sag = 1.6 * (1 - pow(2 * t - 1, 2))
                let p = SIMD3<Float>(x, y0 - sag, Float(z))
                wires.append(wireSegment, transform: Self.segmentTransform(from: prev, to: p))
                prev = p
            }
        }
        let wiresMesh = scene.add(wires.mesh(name: "wires", material: wire))
        scene.addInstance(of: wiresMesh, flags: [.isStatic, .visible, .castsShadow], name: "wires")

        // Steel railing along the left, 4–20 m away: two rails and 4 cm balusters every 12 cm.
        var railing = MeshGeometry()
        let baluster = MeshBuilder.box(size: SIMD3(0.02, 1.0, 0.02))
        for i in 0..<140 {
            let z = -4 - Float(i) * 0.12
            railing.append(baluster, transform: simd_float4x4(translation: SIMD3(-2.4, 0.5, z)))
        }
        for y: Float in [1.0, 0.1] {
            railing.append(MeshBuilder.box(size: SIMD3(0.05, 0.04, 16.8)), transform: simd_float4x4(translation: SIMD3(-2.4, y, -12.4)))
        }
        let railingMesh = scene.add(railing.mesh(name: "railing", material: steel))
        scene.addInstance(of: railingMesh, name: "railing")

        // Wire-mesh fence on the right: a 5 cm grid of 3 mm wires, 6 m × 2 m.
        var fence = MeshGeometry()
        let vertical = MeshBuilder.box(size: SIMD3(0.003, 2.0, 0.003))
        let horizontal = MeshBuilder.box(size: SIMD3(0.003, 0.003, 6.0))
        for i in 0...120 { fence.append(vertical, transform: simd_float4x4(translation: SIMD3(3.2, 1.0, -6 - Float(i) * 0.05))) }
        for j in 0...40 { fence.append(horizontal, transform: simd_float4x4(translation: SIMD3(3.2, Float(j) * 0.05, -9))) }
        let fenceMesh = scene.add(fence.mesh(name: "fence", material: steel))
        scene.addInstance(of: fenceMesh, name: "fence")

        // Street lights over the railing and fence (sodium) and an LED one further on.
        scene.add(AreaLight(shape: .disk(radius: 0.2), transform: AreaLight.transform(at: SIMD3(-1.2, 4.5, -9), facing: SIMD3(0, -1, 0)),
                            color: palette[0], luminance: 6_000, range: 30, shadowMode: .cached))
        scene.add(AreaLight(shape: .disk(radius: 0.2), transform: AreaLight.transform(at: SIMD3(2.0, 4.5, -8), facing: SIMD3(0, -1, 0)),
                            color: palette[1], luminance: 4_000, range: 30, shadowMode: .cached))

        // MARK: Near object (foreground depth of field)
        let plinth = scene.add(MeshBuilder.box(size: SIMD3(0.4, 1.0, 0.4)).mesh(name: "plinth", material: paleConcrete))
        scene.addInstance(of: plinth, transform: simd_float4x4(translation: SIMD3(0.35, 0.5, -1.3)), name: "plinth")
        let vase = scene.add(MeshBuilder.sphere(radius: 0.14).mesh(name: "vase", material: glaze))
        scene.addInstance(of: vase, transform: simd_float4x4(translation: SIMD3(0.35, 1.14, -1.3), scale: SIMD3(1, 1.3, 1)), name: "vase")
        scene.add(AreaLight(shape: .sphere(radius: 0.06), transform: simd_float4x4(translation: SIMD3(-0.4, 1.8, -0.6)),
                            color: palette[6], luminance: 20_000, range: 6))

        // MARK: Ramp wall
        let r = Self.rampOrigin
        let wall = scene.add(MeshBuilder.box(size: SIMD3(16, 6, 0.2)).mesh(name: "ramp backing", material: black))
        scene.addInstance(of: wall, transform: simd_float4x4(translation: r + SIMD3(0, 2.6, -0.15)), name: "ramp backing")
        let tile = MeshBuilder.box(size: SIMD3(0.5, 0.42, 0.05))
        let rampColours: [SIMD3<Float>] = [SIMD3(1, 1, 1)] + palette
        var rampMaterials: [[MaterialID]] = []
        for (ci, c) in rampColours.enumerated() {
            var row: [MaterialID] = []
            for k in 0...20 {
                row.append(scene.add(Material.emissive(name: "ramp \(ci) \(k)", color: c, nits: pow(2, Float(k - 3)))))
            }
            rampMaterials.append(row)
        }
        for (row, materials) in rampMaterials.enumerated() {
            for (col, m) in materials.enumerated() {
                let p = r + SIMD3<Float>(-6.0 + Float(col) * 0.6, 4.95 - Float(row) * 0.52, 0)
                let mesh = scene.add(tile.mesh(name: "ramp tile", material: m))
                scene.addInstance(of: mesh, transform: simd_float4x4(translation: p), flags: [.isStatic, .visible], name: "ramp tile")
            }
        }
        // Grazing-lit matte wall below the ramp: a smooth dark gradient.
        let gradientWall = scene.add(MeshBuilder.box(size: SIMD3(14, 0.9, 0.05)).mesh(name: "gradient wall", material: matteGrey))
        scene.addInstance(of: gradientWall, transform: simd_float4x4(translation: r + SIMD3(0, 0.45, 0.05)), name: "gradient wall")
        scene.add(AreaLight(shape: .rect(width: 0.3, height: 0.05),
                            transform: AreaLight.transform(at: r + SIMD3(-7.4, 0.5, 0.6), facing: SIMD3(1, 0, -0.08)),
                            color: SIMD3(1, 1, 1), luminance: 3000, range: 30))

        // MARK: Isolated light (point-spread function)
        let tiny = scene.add(MeshBuilder.sphere(radius: 0.012, segments: 12, rings: 8).mesh(name: "psf light",
                                                                                            material: scene.add(Material.emissive(name: "psf", color: SIMD3(1, 1, 1), nits: 50_000))))
        scene.addInstance(of: tiny, transform: simd_float4x4(translation: Self.pixelLight), flags: [.isStatic, .visible], name: "psf light")

        // MARK: Environment: a moonless night.
        scene.environment.moon.illuminance = 0.02
        scene.environment.ambient = SIMD3(0.0004, 0.0005, 0.0007)
        return scene
    }

    /// Transform that maps a unit-height cylinder along +Y (base at y = 0) onto the segment a → b.
    static func segmentTransform(from a: SIMD3<Float>, to b: SIMD3<Float>) -> simd_float4x4 {
        let d = b - a
        let len = simd_length(d)
        let y = d / len
        let rot = simd_quatf(from: SIMD3(0, 1, 0), to: y)
        return simd_float4x4(translation: a) * simd_float4x4(rot) * simd_float4x4(scale: SIMD3(1, len, 1))
    }
}
