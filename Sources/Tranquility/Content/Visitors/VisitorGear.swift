import DemoKit
import Foundation
import Nightfall
import simd

/// What the visitors brought and set down: two work lights on tripods, a camera
/// case and a survey stake. Kept plain and few; the subject is what Apollo left.
enum VisitorGear {
    /// A work-light panel: the centre of its emitting face and the way it faces (world).
    struct Panel {
        var position: SIMD3<Float>
        var direction: SIMD3<Float>
    }

    // MARK: Work lights

    /// Tripods with an LED panel on a yoke, aimed at the descent stage, and a
    /// battery pack at the foot with its cable up a leg. Lit or not, they stand.
    static func workLights(into batch: inout MeshBatch, m: VisitorMaterials, terrain: LunarTerrain) -> [Panel] {
        var panels: [Panel] = []
        for (i, p) in VisitorLayout.workLights.enumerated() {
            let ground = terrain.point(x: p.x, z: p.y)
            let head = ground + SIMD3(0, VisitorLayout.panelHeight, 0)
            let aim = simd_normalize(VisitorLayout.aimPoint - head)
            let flat = simd_normalize(SIMD3(aim.x, 0, aim.z))
            let side = simd_normalize(simd_cross(SIMD3(0, 1, 0), flat))   // to the right when facing along `flat`... (left-handed naming aside, any horizontal)

            // Tripod: hub, three legs to the ground, braces, the centre column.
            let hub = ground + SIMD3(0, 1.0, 0)
            let columnTop = head - SIMD3(0, 0.13, 0)
            let yaw0 = Float(i) * 0.7 + atan2(flat.x, flat.z)
            var feet: [SIMD3<Float>] = []
            for k in 0..<3 {
                let a = yaw0 + Float(k) * 2 * .pi / 3
                let d = SIMD3<Float>(sin(a), 0, cos(a))
                let fx = p.x + d.x * 0.5, fz = p.y + d.z * 0.5
                let foot = terrain.point(x: fx, z: fz) + SIMD3(0, 0.012, 0)
                feet.append(foot)
                let top = hub + d * 0.035
                batch.add(Shapes.cylinder(from: top, to: foot, radius: 0.011, segments: 10), m.metal)
                // Lower leg section, slimmer, telescoped out of the upper one.
                batch.add(Shapes.cylinder(from: top + (foot - top) * 0.52, to: top + (foot - top) * 0.56, radius: 0.0135,
                                          segments: 10), m.dark)
                batch.add(MeshBuilder.sphere(radius: 0.016, segments: 10, rings: 6, center: foot), m.rubber)
                let mid = top + (foot - top) * 0.45
                batch.add(Shapes.cylinder(from: mid, to: ground + SIMD3(0, 0.62, 0), radius: 0.005, segments: 6), m.metal)
            }
            batch.add(Shapes.cylinder(from: ground + SIMD3(0, 0.6, 0), to: columnTop, radius: 0.016, segments: 12), m.metal)
            batch.add(Shapes.cylinder(from: hub - SIMD3(0, 0.03, 0), to: hub + SIMD3(0, 0.05, 0), radius: 0.045, segments: 16), m.dark)
            batch.add(Shapes.cylinder(from: ground + SIMD3(0, 0.6, 0), to: ground + SIMD3(0, 0.64, 0), radius: 0.024,
                                      segments: 12), m.dark)

            // Panel frame: +Z along the aim, +X across (horizontal), +Y up the panel.
            let z = aim
            let x = simd_normalize(simd_cross(SIMD3(0, 1, 0), z))
            let y = simd_cross(z, x)
            let frame = simd_float4x4(columns: (SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(head, 1)))
            let w = VisitorsBuilder.panelSize.x, h = VisitorsBuilder.panelSize.y
            // Housing with heat-sink fins behind, the diffuser in front.
            batch.add(Soft.box(SIMD3(-w / 2 - 0.02, -h / 2 - 0.02, -0.045), SIMD3(w / 2 + 0.02, h / 2 + 0.02, 0.0), radius: 0.012,
                               arc: 2), m.dark, transform: frame)
            for f in 0..<9 {
                let fx = -w / 2 + Float(f) * w / 8
                batch.add(Shapes.box(SIMD3(fx - 0.002, -h / 2, -0.07), SIMD3(fx + 0.002, h / 2, -0.044)), m.dark, transform: frame)
            }
            batch.add(MeshBuilder.box(size: SIMD3(w, h, 0.004), center: SIMD3(0, 0, 0.001)), m.panelFace, transform: frame)
            // Yoke: a U from the column top round the housing's sides.
            let yokeW = w / 2 + 0.04
            let yoke = [SIMD3<Float>(-yokeW, 0, -0.02), SIMD3(-yokeW, -0.12, -0.02), SIMD3(yokeW, -0.12, -0.02), SIMD3(yokeW, 0, -0.02)]
            let yokeFrame = simd_float4x4(columns: (SIMD4(x, 0), SIMD4(0, 1, 0, 0), SIMD4(simd_cross(x, SIMD3(0, 1, 0)), 0),
                                                    SIMD4(head, 1)))
            batch.add(Soft.tube(yoke, radius: 0.009, bend: 0.03, sides: 8), m.metal, transform: yokeFrame)
            for s in [Float(-1), 1] {
                batch.add(Shapes.cylinder(from: SIMD3(s * (w / 2 + 0.02), 0, -0.02), to: SIMD3(s * (yokeW + 0.012), 0, -0.02),
                                          radius: 0.016, segments: 12), m.dark, transform: yokeFrame)
            }
            batch.add(Shapes.cylinder(from: columnTop, to: head + SIMD3(0, -0.12, 0), radius: 0.012, segments: 8), m.metal)

            // Battery pack on the ground by one leg, and the cable up to the head.
            let packPos = SIMD2(p.x, p.y) + SIMD2(side.x, side.z) * 0.42
            let packG = terrain.point(x: packPos.x, z: packPos.y)
            let packFrame = groundFrame(at: packPos, yaw: yaw0 + 0.4, terrain: terrain, sink: 0.01)
            batch.add(SuitShapes.painted(Soft.box(SIMD3(-0.12, 0, -0.08), SIMD3(0.12, 0.16, 0.08), radius: 0.015, arc: 2)) { _ in
                SIMD3(repeating: 0.55)
            }, m.hard, transform: packFrame)
            batch.add(Soft.box(SIMD3(-0.1, 0.158, -0.06), SIMD3(0.1, 0.168, 0.06), radius: 0.004, arc: 1), m.dark, transform: packFrame)
            let socket = packFrame.transformPoint(SIMD3(0.0, 0.17, 0.0))
            var cable: [SIMD3<Float>] = [socket, socket + SIMD3(0, 0.05, 0)]
            // Down to the ground and across to the nearest foot, then up that leg.
            let nearest = feet.min { simd_distance($0, packG) < simd_distance($1, packG) } ?? feet[0]
            let mid = 0.5 * (packG + nearest)
            cable.append(terrain.point(x: mid.x, z: mid.z) + SIMD3(0, 0.008, 0))
            cable.append(nearest + SIMD3(0, 0.03, 0))
            let legTop = hub + simd_normalize(SIMD3(nearest.x - hub.x, 0, nearest.z - hub.z)) * 0.05
            cable.append(nearest + (legTop - nearest) * 0.5 + SIMD3(0, 0, 0.012))
            cable.append(legTop + SIMD3(0, 0.02, 0))
            cable.append(frame.transformPoint(SIMD3(0, -0.05, -0.08)))
            batch.add(Soft.tube(cable, radius: 0.0045, bend: 0.06, sides: 6), m.rubber)

            panels.append(Panel(position: frame.transformPoint(SIMD3(0, 0, 0.004)), direction: z))
        }
        return panels
    }

    // MARK: Small things

    /// A frame on the ground at `p`: +Y the terrain normal, turned by `yaw` (radians, from +Z towards +X), sunk by `sink`.
    static func groundFrame(at p: SIMD2<Float>, yaw: Float, terrain: LunarTerrain, sink: Float) -> simd_float4x4 {
        let n = terrain.normal(x: p.x, z: p.y)
        let q = simd_quatf(from: SIMD3(0, 1, 0), to: n) * simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
        return simd_float4x4(translation: terrain.point(x: p.x, z: p.y) - n * sink) * simd_float4x4(q)
    }

    /// A hard case, set down at a slant by the photographer: lid seam, latches, a handle.
    static func cameraCase(into batch: inout MeshBatch, m: VisitorMaterials, terrain: LunarTerrain, rng: ContentRNG) {
        let yaw = (180 - VisitorLayout.cameraCaseBearing) * .pi / 180
        let f = groundFrame(at: VisitorLayout.cameraCase, yaw: yaw, terrain: terrain, sink: 0.012)
        let w: Float = 0.46, d: Float = 0.33, h: Float = 0.19
        let grey = SIMD3<Float>(0.4, 0.41, 0.42)
        // Dust on the lower half from being set down.
        let body = SuitShapes.painted(Soft.box(SIMD3(-w / 2, 0, -d / 2), SIMD3(w / 2, h, d / 2), radius: 0.025,
                                               bulge: SIMD3(0, 0.004, 0), arc: 3)) { p in
            grey * SuitFigure.dusty(0.5 * (1 - SuitShapes.smoothstep(0.0, 0.07, p.y)))
        }
        batch.add(body, m.hard, transform: f)
        batch.add(Soft.piping(SIMD3(-w / 2, 0, -d / 2), SIMD3(w / 2, 0, d / 2), y: h * 0.62, radius: 0.005, cornerRadius: 0.025),
                  m.dark, transform: f)
        for s in [Float(-1), 1] {
            // Latches on the front face (+Z).
            batch.add(Soft.box(SIMD3(s * 0.12 - 0.025, h * 0.5, d / 2 - 0.004), SIMD3(s * 0.12 + 0.025, h * 0.74, d / 2 + 0.014),
                               radius: 0.004, arc: 1), m.dark, transform: f)
        }
        let handle = [SIMD3<Float>(-0.07, h * 0.66, d / 2), SIMD3(-0.07, h * 0.62, d / 2 + 0.035),
                      SIMD3(0.07, h * 0.62, d / 2 + 0.035), SIMD3(0.07, h * 0.66, d / 2)]
        batch.add(Soft.tube(handle, radius: 0.009, bend: 0.015, sides: 8), m.dark, transform: f)
    }

    /// A survey stake: an aluminium pole with a small stiffened pennant (no air to
    /// hold it out) and a red reflector facing the way we came.
    static func stake(into batch: inout MeshBatch, m: VisitorMaterials, terrain: LunarTerrain) {
        let p = VisitorLayout.stake
        let base = terrain.point(x: p.x, z: p.y)
        let top = base + SIMD3(0, 1.1, 0)
        batch.add(Shapes.cylinder(from: base - SIMD3(0, 0.25, 0), to: top, radius: 0.011, segments: 10), m.metal)
        batch.add(Shapes.cylinder(from: top, to: top + SIMD3(0, 0.02, 0), radius: 0.014, segments: 10), m.dark)
        // The pennant hangs from a short arm, its far end on a stiffener.
        let out = Site.direction(bearing: 200)
        let sideways = simd_normalize(simd_cross(SIMD3(0, 1, 0), out))
        batch.add(Shapes.cylinder(from: top - SIMD3(0, 0.01, 0), to: top - SIMD3(0, 0.01, 0) + out * 0.14, radius: 0.0035, segments: 6),
                  m.metal)
        let a = top - SIMD3(0, 0.014, 0), b = a + out * 0.135, c = a - SIMD3(0, 0.09, 0)
        let face = Shapes.convexPolygon([a, b, c], normal: sideways)
        let back = Shapes.convexPolygon([a, b, c], normal: -sideways)
        let orange = SIMD3<Float>(0.78, 0.27, 0.07)
        batch.add(SuitShapes.painted(face.transformed(by: simd_float4x4(translation: sideways * 0.0008))) { _ in orange }, m.fabric)
        batch.add(SuitShapes.painted(back.transformed(by: simd_float4x4(translation: -sideways * 0.0008))) { _ in orange }, m.fabric)
        // Reflector: a disc in a dark bezel, 0.95 m up, facing east-south-east.
        let faceDir = Site.direction(bearing: 110)
        let r0 = base + SIMD3(0, 0.8, 0) + faceDir * 0.016
        batch.add(Shapes.cylinder(from: r0 - faceDir * 0.012, to: r0, radius: 0.036, segments: 20), m.dark)
        batch.add(SuitShapes.painted(Shapes.cylinder(from: r0, to: r0 + faceDir * 0.003, radius: 0.029, segments: 20)) { _ in
            SIMD3(0.32, 0.025, 0.02)
        }, m.hard)
        batch.add(Shapes.cylinder(from: base + SIMD3(0, 0.8, 0), to: r0 - faceDir * 0.012, radius: 0.006, segments: 6), m.dark)
    }
}
