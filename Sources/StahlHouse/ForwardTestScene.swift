import DemoKit
import Foundation
import Nightfall
import simd

/// Test scene for the forward group (water, glass, distant lights, skin).
/// Registered as `--scene forward`.
///
/// Layout (metres, the city lies towards -Z):
///   - a terrace slab at y = 0 with a 10 × 4.5 m pool, 1.6 m deep, lit by four
///     underwater lights; the water surface sits 8 cm below the deck;
///   - a glass-walled room (x 3…13, z −4…4, 3 m high) with lamps inside,
///     glass on three sides and plaster on the +Z side;
///   - a skin-material head on a pedestal under a spot lamp;
///   - a dark hillside falling 300 m to a city plane that runs out to 31 km,
///     carrying about 2.4 million distant lights in a street grid (sodium
///     orange, LED white, a few red and green signals, lit windows, a
///     downtown cluster) and a ridge that hides the lights behind it;
///   - one lone light in an unlit park, for footprint checks.
struct ForwardTestScene: SceneProvider {
    let name = "Forward test scene"
    let defaultCamera = "default"

    static let poolMin = SIMD2<Float>(-11, -0.25)   // x, z
    static let poolMax = SIMD2<Float>(-1, 4.25)
    static let poolDepth: Float = 1.6
    static let waterLevel: Float = -0.08
    static let cityLevel: Float = -300
    static let loneLight = SIMD3<Float>(-500, cityLevel + 6, -2100)

    var cameras: [String: Camera] {
        func camera(eye: SIMD3<Float>, target: SIMD3<Float>, focal: Float = 24, iso: Float = 3200) -> Camera {
            var c = Camera.lookingAt(eye: eye, target: target)
            c.focalLength = focal
            c.aperture = 2.0
            c.shutter = 1.0 / 30.0
            c.iso = iso              // EV100 ≈ 1.9 at ISO 3200
            c.focusDistance = simd_length(target - eye)
            return c
        }
        let lone = Self.loneLight
        return [
            "default": camera(eye: SIMD3(-17, 2.2, 13), target: SIMD3(1, 0.2, -5)),
            "city": camera(eye: SIMD3(-2, 1.6, -5.5), target: SIMD3(-2, -150, -3000), focal: 28, iso: 800),
            "horizon": camera(eye: SIMD3(-2, 1.6, -5.5), target: SIMD3(-2, -200, -12000), focal: 50, iso: 800),
            "pool": camera(eye: SIMD3(-6, 2.6, 7.8), target: SIMD3(-6, -1.6, 2.0), focal: 24, iso: 100),
            "poolgrazing": camera(eye: SIMD3(-6, 0.35, 7.5), target: SIMD3(-6, -0.5, -30), focal: 28, iso: 200),
            "glassout": camera(eye: SIMD3(8, 1.6, -10), target: SIMD3(8, 1.5, 0), focal: 24, iso: 400),
            "glassgrazing": camera(eye: SIMD3(-1.5, 1.6, -8.5), target: SIMD3(14, 1.4, -4.6), focal: 28, iso: 400),
            "glassin": camera(eye: SIMD3(8, 1.6, 2.5), target: SIMD3(8, -40, -1000), focal: 24, iso: 400),
            "skin": camera(eye: SIMD3(0.9, 1.25, 7.0), target: SIMD3(0.5, 1.12, 6.0), focal: 50, iso: 400),
            "single": camera(eye: SIMD3(-2, 1.6, -5.5), target: lone, focal: 100, iso: 800),
            "single400": camera(eye: SIMD3(-2, 1.6, -5.5), target: lone, focal: 400, iso: 800),
            // Very dark exposures so nothing clips: for measuring energy across resolutions.
            "citydim": camera(eye: SIMD3(-2, 1.6, -5.5), target: SIMD3(-2, -150, -3000), focal: 28, iso: 25),
            "single400dim": camera(eye: SIMD3(-2, 1.6, -5.5), target: lone, focal: 400, iso: 6),
        ]
    }

    func makeScene() throws -> Scene {
        let scene = Scene()

        // Materials.
        let concrete = scene.add(Material(name: "terrace concrete", baseColor: SIMD3(0.42, 0.40, 0.37), roughness: 0.8))
        let tile = scene.add(Material(name: "pool tile", baseColor: SIMD3(0.62, 0.80, 0.86), roughness: 0.25))
        let laneTile = scene.add(Material(name: "pool lane tile", baseColor: SIMD3(0.04, 0.10, 0.22), roughness: 0.25))
        let poolLens = scene.add(Material.emissive(name: "pool lamp lens", color: ColorMath.blackbody(kelvin: 5200), nits: 20_000))
        let steel = scene.add(Material(name: "dark steel", baseColor: SIMD3(0.04, 0.04, 0.045), metallic: 1, roughness: 0.45))
        let plaster = scene.add(Material(name: "plaster", baseColor: SIMD3(0.72, 0.70, 0.66), roughness: 0.75))
        let wood = scene.add(Material(name: "oak floor", baseColor: SIMD3(0.36, 0.24, 0.14), roughness: 0.45))
        let rug = scene.add(Material(name: "rug", baseColor: SIMD3(0.55, 0.42, 0.30), roughness: 0.95))
        let fabric = scene.add(Material(name: "sofa fabric", baseColor: SIMD3(0.18, 0.22, 0.30), roughness: 0.9))
        let walnut = scene.add(Material(name: "walnut", baseColor: SIMD3(0.16, 0.09, 0.05), roughness: 0.35))
        let shade = scene.add(Material.emissive(name: "lamp shade", color: ColorMath.blackbody(kelvin: 2700), nits: 1800))
        let downlight = scene.add(Material.emissive(name: "downlight", color: ColorMath.blackbody(kelvin: 3000), nits: 30_000))
        let glass = scene.add(Material.glass(name: "window glass", tint: SIMD3(0.92, 0.96, 0.95), roughness: 0.02))
        var frosted = Material.glass(name: "frosted glass", tint: SIMD3(0.95, 0.97, 0.98), roughness: 0.35)
        frosted.opacity = 0.2
        let frostedID = scene.add(frosted)
        let scrub = scene.add(Material(name: "hillside scrub", baseColor: SIMD3(0.05, 0.05, 0.04), roughness: 0.95))
        let asphalt = scene.add(Material(name: "city ground", baseColor: SIMD3(0.025, 0.025, 0.027), roughness: 0.9))
        var skin = Material(name: "skin", baseColor: SIMD3(0.80, 0.55, 0.45), roughness: 0.45)
        skin.shadingModel = .skin
        skin.subsurfaceWidth = 0.012
        let skinID = scene.add(skin)
        let stone = scene.add(Material(name: "pedestal stone", baseColor: SIMD3(0.5, 0.48, 0.45), roughness: 0.6))

        // Terrace slab with a hole for the pool (top at y = 0, 0.4 m thick).
        let pmin = Self.poolMin, pmax = Self.poolMax
        var deck = MeshGeometry()
        func slab(_ x0: Float, _ x1: Float, _ z0: Float, _ z1: Float) {
            deck.append(MeshBuilder.box(size: SIMD3(x1 - x0, 0.4, z1 - z0), center: SIMD3((x0 + x1) / 2, -0.2, (z0 + z1) / 2)))
        }
        slab(-20, pmin.x, -6, 20)
        slab(pmax.x, 20, -6, 20)
        slab(pmin.x, pmax.x, -6, pmin.y)
        slab(pmin.x, pmax.x, pmax.y, 20)
        scene.addInstance(of: scene.add(deck.mesh(name: "terrace", material: concrete)), name: "terrace")

        // Pool shell: floor, four walls, lane stripes, lamp lenses.
        let depth = Self.poolDepth
        let pc = (pmin + pmax) * 0.5
        let ps = pmax - pmin
        var shell = MeshGeometry()
        shell.append(MeshBuilder.box(size: SIMD3(ps.x + 0.6, 0.3, ps.y + 0.6), center: SIMD3(pc.x, -depth - 0.15, pc.y)))
        shell.append(MeshBuilder.box(size: SIMD3(0.3, depth, ps.y + 0.6), center: SIMD3(pmin.x - 0.15, -depth / 2, pc.y)))
        shell.append(MeshBuilder.box(size: SIMD3(0.3, depth, ps.y + 0.6), center: SIMD3(pmax.x + 0.15, -depth / 2, pc.y)))
        shell.append(MeshBuilder.box(size: SIMD3(ps.x, depth, 0.3), center: SIMD3(pc.x, -depth / 2, pmin.y - 0.15)))
        shell.append(MeshBuilder.box(size: SIMD3(ps.x, depth, 0.3), center: SIMD3(pc.x, -depth / 2, pmax.y + 0.15)))
        scene.addInstance(of: scene.add(shell.mesh(name: "pool shell", material: tile)), name: "pool shell")
        var lanes = MeshGeometry()
        for z in [pc.y - 1.1, pc.y + 1.1] {
            lanes.append(MeshBuilder.box(size: SIMD3(ps.x - 1.4, 0.01, 0.25), center: SIMD3(pc.x, -depth + 0.005, z)))
            lanes.append(MeshBuilder.box(size: SIMD3(0.02, 1.0, 0.25), center: SIMD3(pmin.x + 0.01, -depth + 0.6, z)))
        }
        scene.addInstance(of: scene.add(lanes.mesh(name: "lane stripes", material: laneTile)), name: "lanes")

        // Underwater lights: on the far wall facing -Z and on the deep end facing +X.
        let lampY: Float = -0.75
        var lenses = MeshGeometry()
        let poolLightColor = ColorMath.blackbody(kelvin: 5200)
        for x in [pc.x - 3.2, pc.x, pc.x + 3.2] {
            let p = SIMD3<Float>(x, lampY, pmax.y - 0.03)
            scene.add(AreaLight(shape: .disk(radius: 0.13), transform: AreaLight.transform(at: p, facing: SIMD3(0, -0.15, -1)),
                                color: poolLightColor, luminance: 24_000, range: 14))
            lenses.append(MeshBuilder.cylinder(radius: 0.14, height: 0.03, segments: 24)
                .transformed(by: simd_float4x4(translation: p + SIMD3(0, 0, 0.0), rotation: simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0)))))
        }
        do {
            let p = SIMD3<Float>(pmin.x + 0.03, lampY, pc.y)
            scene.add(AreaLight(shape: .disk(radius: 0.13), transform: AreaLight.transform(at: p, facing: SIMD3(1, -0.15, 0)),
                                color: poolLightColor, luminance: 24_000, range: 14))
            lenses.append(MeshBuilder.cylinder(radius: 0.14, height: 0.03, segments: 24)
                .transformed(by: simd_float4x4(translation: p, rotation: simd_quatf(angle: -.pi / 2, axis: SIMD3(0, 0, 1)))))
        }
        scene.addInstance(of: scene.add(lenses.mesh(name: "pool lamp lenses", material: poolLens)), name: "pool lamps")

        var water = WaterSurface(geometry: .plane(center: SIMD3(pc.x, Self.waterLevel, pc.y), size: ps))
        water.waves.amplitude = 0.004
        water.waves.wavelength = 0.9
        water.waves.speed = 1
        water.waves.direction = SIMD2(0.8, 0.6)
        water.waves.spread = 0.7
        water.absorption = SIMD3(0.42, 0.065, 0.035)
        water.scattering = SIMD3(0.02, 0.035, 0.04)
        scene.add(water)

        // Glass room: x 3…13, z −4…4, floor at 0, ceiling at 3.
        let room = (min: SIMD3<Float>(3, 0, -4), max: SIMD3<Float>(13, 3, 4))
        let rc = (room.min + room.max) * 0.5
        let rs = room.max - room.min
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(rs.x, 0.02, rs.z), center: SIMD3(rc.x, 0.01, rc.z))
            .mesh(name: "room floor", material: wood)), name: "room floor")
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(rs.x + 0.8, 0.35, rs.z + 0.8), center: SIMD3(rc.x, room.max.y + 0.175, rc.z))
            .mesh(name: "roof", material: plaster)), name: "roof")
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(rs.x, rs.y, 0.2), center: SIMD3(rc.x, rc.y, room.max.z + 0.1))
            .mesh(name: "back wall", material: plaster)), name: "back wall")
        var frame = MeshGeometry()
        for x in stride(from: room.min.x, through: room.max.x, by: 2.5) {
            frame.append(MeshBuilder.box(size: SIMD3(0.1, rs.y, 0.1), center: SIMD3(x, rc.y, room.min.z)))
        }
        for z in stride(from: room.min.z, through: room.max.z, by: 2.0) {
            frame.append(MeshBuilder.box(size: SIMD3(0.1, rs.y, 0.1), center: SIMD3(room.min.x, rc.y, z)))
            frame.append(MeshBuilder.box(size: SIMD3(0.1, rs.y, 0.1), center: SIMD3(room.max.x, rc.y, z)))
        }
        scene.addInstance(of: scene.add(frame.mesh(name: "steel frame", material: steel)), name: "frame")
        // Glass: thin-walled, one double-sided quad per pane.
        var panes = MeshGeometry()
        for i in 0..<4 {
            let x0 = room.min.x + Float(i) * 2.5
            panes.append(MeshBuilder.quad(center: SIMD3(x0 + 1.25, rc.y, room.min.z), u: SIMD3(1, 0, 0), v: SIMD3(0, 1, 0),
                                          halfU: 1.2, halfV: rs.y / 2))
        }
        for i in 0..<4 {
            let z0 = room.min.z + Float(i) * 2.0
            panes.append(MeshBuilder.quad(center: SIMD3(room.min.x, rc.y, z0 + 1.0), u: SIMD3(0, 0, 1), v: SIMD3(0, 1, 0),
                                          halfU: 0.95, halfV: rs.y / 2))
            panes.append(MeshBuilder.quad(center: SIMD3(room.max.x, rc.y, z0 + 1.0), u: SIMD3(0, 0, -1), v: SIMD3(0, 1, 0),
                                          halfU: 0.95, halfV: rs.y / 2))
        }
        scene.addInstance(of: scene.add(panes.mesh(name: "glass walls", material: glass)), name: "glass walls")
        // A frosted screen inside, next to the sofa.
        scene.addInstance(of: scene.add(MeshBuilder.quad(center: SIMD3(11.6, 1.0, 0.5), u: SIMD3(0, 0, 1), v: SIMD3(0, 1, 0), halfU: 0.8, halfV: 1.0)
            .mesh(name: "frosted screen", material: frostedID)), name: "frosted screen")

        // Furniture and lamps.
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(4, 0.02, 3), center: SIMD3(8, 0.03, 0.2)).mesh(name: "rug", material: rug)), name: "rug")
        var sofa = MeshGeometry()
        sofa.append(MeshBuilder.box(size: SIMD3(3.0, 0.42, 0.95), center: SIMD3(8, 0.21, 2.2)))
        sofa.append(MeshBuilder.box(size: SIMD3(3.0, 0.45, 0.2), center: SIMD3(8, 0.62, 2.6)))
        scene.addInstance(of: scene.add(sofa.mesh(name: "sofa", material: fabric)), name: "sofa")
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(1.4, 0.06, 0.8), center: SIMD3(8, 0.38, 0.4)).mesh(name: "table", material: walnut)), name: "table")
        var lampPole = MeshGeometry()
        lampPole.append(MeshBuilder.cylinder(radius: 0.015, height: 1.5, center: SIMD3(10.2, 0, 2.3)))
        lampPole.append(MeshBuilder.cylinder(radius: 0.15, height: 0.02, center: SIMD3(10.2, 0, 2.3)))
        scene.addInstance(of: scene.add(lampPole.mesh(name: "lamp pole", material: steel)), name: "lamp pole")
        scene.addInstance(of: scene.add(MeshBuilder.cylinder(radius: 0.2, height: 0.3, center: SIMD3(10.2, 1.45, 2.3)).mesh(name: "lamp shade", material: shade)),
                          name: "lamp shade")
        scene.add(AreaLight(shape: .sphere(radius: 0.12), transform: simd_float4x4(translation: SIMD3(10.2, 1.6, 2.3)),
                            color: ColorMath.blackbody(kelvin: 2700), luminance: 9000, range: 10))
        var downlights = MeshGeometry()
        for p in [SIMD3<Float>(5.5, 2.99, -1.5), SIMD3<Float>(10.5, 2.99, -1.5), SIMD3<Float>(8, 2.99, 1.5)] {
            scene.add(AreaLight(shape: .disk(radius: 0.06), transform: AreaLight.transform(at: p, facing: SIMD3(0, -1, 0)),
                                color: ColorMath.blackbody(kelvin: 3000), luminance: 60_000, range: 9))
            downlights.append(MeshBuilder.cylinder(radius: 0.07, height: 0.01, center: p - SIMD3(0, 0.005, 0)))
        }
        scene.addInstance(of: scene.add(downlights.mesh(name: "downlights", material: downlight)), name: "downlights")

        // Skin: a head-like shape on a pedestal under a spot lamp.
        let headCentre = SIMD3<Float>(0.5, 1.12, 6.0)
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(0.35, 0.9, 0.35), center: SIMD3(headCentre.x, 0.45, headCentre.z))
            .mesh(name: "pedestal", material: stone)), name: "pedestal")
        var head = MeshBuilder.sphere(radius: 0.11, segments: 64, rings: 32)
            .transformed(by: simd_float4x4(translation: headCentre, rotation: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), scale: SIMD3(0.95, 1.22, 1.05)))
        head.append(MeshBuilder.sphere(radius: 0.022, segments: 24, rings: 12).transformed(by: simd_float4x4(translation: headCentre + SIMD3(0, -0.005, 0.11))))
        head.append(MeshBuilder.cylinder(radius: 0.05, height: 0.2, segments: 32, center: headCentre + SIMD3(0, -0.3, 0)))
        scene.addInstance(of: scene.add(head.mesh(name: "head", material: skinID)), name: "head")
        scene.add(AreaLight(shape: .spot(radius: 0.04, innerAngle: 0.35, outerAngle: 0.6),
                            transform: AreaLight.transform(at: headCentre + SIMD3(0.6, 1.1, 0.5), facing: -SIMD3(0.6, 1.1, 0.5)),
                            color: ColorMath.blackbody(kelvin: 3200), luminance: 1.5e5, range: 8))

        // Hillside: falls 300 m from the terrace edge to the city plane.
        scene.addInstance(of: scene.add(Self.hillside().mesh(name: "hillside", material: scrub)), name: "hillside")
        // City plane and a ridge that hides some lights.
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(64_000, 31_000), segments: SIMD2(16, 8),
                                                          center: SIMD3(0, Self.cityLevel, -16_400)).mesh(name: "city ground", material: asphalt)),
                          name: "city ground")
        scene.addInstance(of: scene.add(Self.ridge().mesh(name: "ridge", material: scrub)), name: "ridge")

        scene.distantLights = Self.cityLights()

        // Night environment: dim moon low over the city, light haze in the basin.
        scene.environment.moon.direction = simd_normalize(SIMD3(-0.15, 0.32, -0.94))
        scene.environment.moon.illuminance = 0.08
        scene.environment.ambient = SIMD3(0.002, 0.0025, 0.0035)
        scene.environment.fog.density = 0.00006
        scene.environment.fog.heightFalloff = 0.0015
        scene.environment.fog.baseHeight = Self.cityLevel
        return scene
    }

    // MARK: Terrain

    /// Height of the hillside below the terrace edge (z < −6), reaching the city level by z ≈ −1400.
    static func hillHeight(x: Float, z: Float) -> Float {
        let d = max(0, -6 - z)
        let profile = (1 - exp(-d / 260)) / (1 - exp(-1400 / 260))
        let gully = 18 * sin(x * 0.011) * min(1, d / 200) + 10 * sin(x * 0.031 + 1.3) * min(1, d / 100)
        return -0.4 + (cityLevel + 2) * min(1, profile) + gully * (1 - min(1, profile))
    }

    static func hillside() -> MeshGeometry {
        var g = MeshGeometry()
        let nx = 160, nz = 90
        let x0: Float = -4000, x1: Float = 4000
        for j in 0...nz {
            // Denser rows near the terrace.
            let t = Float(j) / Float(nz)
            let z = -6 - 1500 * t * t
            for i in 0...nx {
                let x = x0 + (x1 - x0) * Float(i) / Float(nx)
                let p = SIMD3(x, hillHeight(x: x, z: z), z)
                g.vertices.append(Vertex(position: p, normal: SIMD3(0, 1, 0), tangent: SIMD4(1, 0, 0, 1), uv0: SIMD2(x, z)))
            }
        }
        let row = UInt32(nx + 1)
        for j in 0..<UInt32(nz) {
            for i in 0..<UInt32(nx) {
                let a = j * row + i, b = a + 1, c = a + row, d = c + 1
                g.indices += [a, b, d, a, d, c]
            }
        }
        computeNormals(&g)
        return g
    }

    static let ridgeCentre = SIMD2<Float>(-5000, -9000)

    static func ridgeHeight(x: Float, z: Float) -> Float {
        let dx = (x - ridgeCentre.x) / 3500, dz = (z - ridgeCentre.y) / 700
        let r2 = dx * dx + dz * dz
        return r2 < 1 ? 220 * (1 - r2) * (1 - r2) : 0
    }

    static func ridge() -> MeshGeometry {
        var g = MeshGeometry()
        let n = 64
        for j in 0...n {
            for i in 0...n {
                let x = ridgeCentre.x - 3600 + 7200 * Float(i) / Float(n)
                let z = ridgeCentre.y - 800 + 1600 * Float(j) / Float(n)
                g.vertices.append(Vertex(position: SIMD3(x, cityLevel - 1 + ridgeHeight(x: x, z: z), z), normal: SIMD3(0, 1, 0),
                                         tangent: SIMD4(1, 0, 0, 1), uv0: SIMD2(x, z)))
            }
        }
        let row = UInt32(n + 1)
        for j in 0..<UInt32(n) {
            for i in 0..<UInt32(n) {
                let a = j * row + i, b = a + 1, c = a + row, d = c + 1
                g.indices += [a, c, d, a, d, b]
            }
        }
        computeNormals(&g)
        return g
    }

    /// Smooth normals from triangle areas, oriented upwards.
    static func computeNormals(_ g: inout MeshGeometry) {
        var normals = [SIMD3<Float>](repeating: .zero, count: g.vertices.count)
        for t in stride(from: 0, to: g.indices.count, by: 3) {
            let i0 = Int(g.indices[t]), i1 = Int(g.indices[t + 1]), i2 = Int(g.indices[t + 2])
            let n = simd_cross(g.vertices[i1].position - g.vertices[i0].position, g.vertices[i2].position - g.vertices[i0].position)
            normals[i0] += n; normals[i1] += n; normals[i2] += n
        }
        for i in g.vertices.indices {
            var n = simd_normalize(normals[i])
            if n.y < 0 { n = -n }
            g.vertices[i].normal = n
        }
        g.generateTangents()
    }

    // MARK: City lights

    /// About 2.4 million lights: a street grid with sodium and LED lamps,
    /// brighter boulevards, signals at some intersections, lit windows, a
    /// dense downtown, an unlit park with one lone lamp.
    static func cityLights() -> [DistantLight] {
        var rng = SplitMix64(seed: 2026)
        var lights: [DistantLight] = []
        lights.reserveCapacity(2_600_000)
        let sodium = SIMD3<Float>(1.0, 0.46, 0.13)
        let led = ColorMath.blackbody(kelvin: 4200)
        let warmWindow = ColorMath.blackbody(kelvin: 2900)
        let red = SIMD3<Float>(1.0, 0.06, 0.03)
        let green = SIMD3<Float>(0.08, 1.0, 0.45)
        let zNear: Float = -1300, zFar: Float = -31_000
        let xMin: Float = -30_000, xMax: Float = 30_000
        let streetY = cityLevel + 7
        let blockX: Float = 110, blockZ: Float = 180
        func hidden(_ x: Float, _ z: Float) -> Bool {
            if ridgeHeight(x: x, z: z) > 1 { return true }
            // Unlit park around the lone light.
            if abs(x - loneLight.x) < 350 && abs(z - loneLight.z) < 300 { return true }
            return false
        }
        func rand(_ r: ClosedRange<Float>) -> Float { Float.random(in: r, using: &rng) }
        func lamp(_ x: Float, _ z: Float, boulevard: Bool) {
            guard !hidden(x, z) else { return }
            let isLED = boulevard ? rand(0...1) < 0.8 : rand(0...1) < 0.3
            let color = isLED ? led : sodium
            let intensity = boulevard ? rand(700...1500) : (isLED ? rand(300...900) : rand(400...1100))
            lights.append(DistantLight(position: SIMD3(x, streetY + rand(-1...1), z), color: color, intensity: intensity,
                                       size: 0.3, flickerSeed: rand(0...0.9999)))
        }
        // East–west streets (along x).
        var row = 0
        for z in stride(from: zNear, through: zFar, by: -blockZ) {
            let boulevard = row % 8 == 0
            let spacing: Float = boulevard ? 22 : 34
            var x = xMin
            var side: Float = 1
            while x < xMax {
                lamp(x + rand(-3...3), z + side * (boulevard ? 14 : 8), boulevard: boulevard)
                if boulevard { lamp(x + spacing * 0.5, z - side * 14, boulevard: true) }
                side = -side
                x += spacing
            }
            row += 1
        }
        // North–south streets (along z).
        var col = 0
        for x in stride(from: xMin, through: xMax, by: blockX) {
            let boulevard = col % 10 == 0
            let spacing: Float = boulevard ? 22 : 34
            var z = zNear
            var side: Float = 1
            while z > zFar {
                lamp(x + side * (boulevard ? 14 : 7), z + rand(-3...3), boulevard: boulevard)
                side = -side
                z -= spacing
            }
            col += 1
        }
        // Signals at every third intersection of the near half of the grid.
        var i = 0
        for z in stride(from: zNear, through: -16_000, by: -blockZ) {
            for x in stride(from: xMin, through: xMax, by: blockX) {
                i += 1
                guard i % 3 == 0, !hidden(x, z) else { continue }
                let c = rand(0...1) < 0.55 ? red : green
                for (dx, dz) in [(6, 6), (-6, -6)] as [(Float, Float)] {
                    lights.append(DistantLight(position: SIMD3(x + dx, cityLevel + 5, z + dz), color: c, intensity: rand(150...300),
                                               size: 0.15, flickerSeed: rand(0...0.9999)))
                }
            }
        }
        // Lit windows scattered inside blocks.
        for _ in 0..<1_400_000 {
            let x = rand(xMin...xMax), z = rand(zFar...zNear)
            guard !hidden(x, z) else { continue }
            let tint = rand(0...1) < 0.8 ? warmWindow : led
            lights.append(DistantLight(position: SIMD3(x, cityLevel + rand(3...25), z), color: tint, intensity: rand(15...120),
                                       size: 1.0, flickerSeed: rand(0...0.9999)))
        }
        // Downtown: towers of lit windows.
        let downtown = SIMD2<Float>(3500, -14_000)
        for _ in 0..<240 {
            let tx = downtown.x + rand(-1300...1300), tz = downtown.y + rand(-1000...1000)
            let height = rand(40...260)
            let footprint = rand(25...45)
            for _ in 0..<Int(height * 3.5) {
                let face = Int.random(in: 0..<4, using: &rng)
                let u = rand(-footprint...footprint) / 2
                let (ox, oz): (Float, Float) = face == 0 ? (u, footprint / 2) : face == 1 ? (u, -footprint / 2) : face == 2 ? (footprint / 2, u) : (-footprint / 2, u)
                lights.append(DistantLight(position: SIMD3(tx + ox, cityLevel + rand(4...height), tz + oz),
                                           color: rand(0...1) < 0.6 ? led : warmWindow, intensity: rand(40...250),
                                           size: 1.0, flickerSeed: rand(0...0.9999)))
            }
        }
        // The lone lamp.
        lights.append(DistantLight(position: loneLight, color: sodium, intensity: 1000, size: 0.3, flickerSeed: 0.5))
        return lights
    }
}
