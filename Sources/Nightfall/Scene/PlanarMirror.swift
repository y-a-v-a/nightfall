import simd

/// A flat, smooth reflector (a glass wall): the plane it lies in, and where on that plane it is.
///
/// DistantLightsPass draws the city lights a second time, mirrored across each chosen plane, so
/// the reflection of a distant light in a window is a sharp point instead of a lookup in the
/// blurry `distantLightsPanorama`. See `Scene.planarMirrors`.
public struct PlanarMirror: Equatable, Sendable {
    /// Plane equation: unit normal in xyz, offset in w, so points on the plane have dot(n, p) + w = 0.
    /// Either side may reflect; the renderer flips the plane to face the camera.
    public var plane: SIMD4<Float>
    /// World bounds of the reflecting surface on the plane.
    public var bounds: AABB
    /// Reflecting area (m²), used to rank planes.
    public var area: Float

    public init(plane: SIMD4<Float>, bounds: AABB, area: Float) {
        let n = SIMD3(plane.x, plane.y, plane.z)
        let len = max(simd_length(n), 1e-12)
        self.plane = plane / len
        self.bounds = bounds
        self.area = area
    }

    public var normal: SIMD3<Float> { SIMD3(plane.x, plane.y, plane.z) }

    /// Signed distance from `p` to the plane (positive on the normal's side).
    public func distance(to p: SIMD3<Float>) -> Float { simd_dot(normal, p) + plane.w }
}

/// Finds and chooses planar mirrors. The maths is also used by the tests.
public enum PlanarMirrors {
    /// Most mirror planes used in one frame (`NF_MAX_MIRROR_PLANES` in PlanarMirrors.h).
    public static let maxPlanes = 4

    /// Surfaces rougher than this are not mirrors (their reflection is blurred anyway; the panorama suits them).
    public static let maxRoughness: Float = 0.06
    /// Two triangles are in the same plane when their normals agree to within ~1.8° and their offsets to within this (m).
    public static let offsetTolerance: Float = 0.03
    static let normalTolerance: Float = 0.9995

    /// The flat, smooth glass of `scene`, grouped into planes, largest first. Planes smaller than `minimumArea`
    /// m² are left out (a tumbler's facets, a lamp's glass). Only static, visible instances count: the result is
    /// computed once per scene revision. Glass means an alpha-blended material with the glass shading model,
    /// transmission > 0, roughness ≤ `maxRoughness` and no normal map.
    public static func find(in scene: Scene, minimumArea: Float = 0.75) -> [PlanarMirror] {
        var isMirrorMaterial = [Bool](repeating: false, count: scene.materials.count)
        for (i, m) in scene.materials.enumerated() {
            isMirrorMaterial[i] = m.shadingModel == .glass && m.alphaMode == .blend && m.transmission > 0
                && m.roughness <= maxRoughness && m.normalTexture == nil
        }
        var clusters: [PlanarMirror] = []
        for inst in scene.instances where inst.flags.contains(.isStatic) && inst.flags.contains(.visible) {
            guard inst.mesh.index < scene.meshes.count else { continue }
            let mesh = scene.meshes[inst.mesh.index]
            let m = inst.transform
            for (k, sub) in mesh.submeshes.enumerated() {
                let material = (inst.materials.flatMap { k < $0.count ? $0[k] : nil }) ?? sub.material
                guard material.index < isMirrorMaterial.count, isMirrorMaterial[material.index] else { continue }
                var t = sub.indexStart
                while t + 2 < sub.indexStart + sub.indexCount {
                    let a = m.transformPoint(mesh.vertices[Int(mesh.indices[t])].position)
                    let b = m.transformPoint(mesh.vertices[Int(mesh.indices[t + 1])].position)
                    let c = m.transformPoint(mesh.vertices[Int(mesh.indices[t + 2])].position)
                    t += 3
                    add(triangle: (a, b, c), to: &clusters)
                }
            }
        }
        return clusters.filter { $0.area >= minimumArea }.sorted { $0.area > $1.area }
    }

    /// Adds one triangle to the plane it lies in, or starts a new plane.
    static func add(triangle: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), to clusters: inout [PlanarMirror]) {
        let (a, b, c) = triangle
        let cr = simd_cross(b - a, c - a)
        let doubleArea = simd_length(cr)
        guard doubleArea > 1e-8 else { return }
        var n = cr / doubleArea
        // One orientation per plane: the largest component of the normal is positive.
        let big = abs(n.x) >= abs(n.y) && abs(n.x) >= abs(n.z) ? n.x : (abs(n.y) >= abs(n.z) ? n.y : n.z)
        if big < 0 { n = -n }
        let w = -simd_dot(n, (a + b + c) / 3)
        let box = AABB(points: [a, b, c])
        for i in clusters.indices {
            let p = clusters[i]
            if simd_dot(p.normal, n) > normalTolerance && abs(p.plane.w - w) < offsetTolerance {
                // Area-weighted mean plane.
                let total = p.area + doubleArea * 0.5
                let mixedN = simd_normalize(p.normal * p.area + n * (doubleArea * 0.5))
                let mixedW = (p.plane.w * p.area + w * doubleArea * 0.5) / total
                var bounds = p.bounds
                bounds.extend(box)
                clusters[i] = PlanarMirror(plane: SIMD4(mixedN, mixedW), bounds: bounds, area: total)
                return
            }
        }
        clusters.append(PlanarMirror(plane: SIMD4(n, w), bounds: box, area: doubleArea * 0.5))
    }

    // MARK: - Reflection maths

    /// The point mirrored across `plane` (unit normal).
    public static func reflect(_ p: SIMD3<Float>, across plane: SIMD4<Float>) -> SIMD3<Float> {
        let n = SIMD3(plane.x, plane.y, plane.z)
        return p - 2 * (simd_dot(n, p) + plane.w) * n
    }

    /// The 4×4 reflection across `plane` (unit normal): M = I − 2 n̂ n̂ᵀ with n̂ = (n, w) acting on (p, 1).
    /// It is its own inverse, and its determinant is −1 (it flips winding).
    public static func reflectionMatrix(_ plane: SIMD4<Float>) -> simd_float4x4 {
        let n = SIMD3(plane.x, plane.y, plane.z), w = plane.w
        let c0 = SIMD4<Float>(1 - 2 * n.x * n.x, -2 * n.y * n.x, -2 * n.z * n.x, 0)
        let c1 = SIMD4<Float>(-2 * n.x * n.y, 1 - 2 * n.y * n.y, -2 * n.z * n.y, 0)
        let c2 = SIMD4<Float>(-2 * n.x * n.z, -2 * n.y * n.z, 1 - 2 * n.z * n.z, 0)
        let c3 = SIMD4<Float>(-2 * w * n.x, -2 * w * n.y, -2 * w * n.z, 1)
        return simd_float4x4(c0, c1, c2, c3)
    }

    /// A culling plane (inside where dot(p, (x, 1)) ≥ 0) carried across the mirror: x is inside the result
    /// exactly when reflect(x) is inside `p`. For an involution M that is Mᵀ p.
    public static func reflectPlane(_ p: SIMD4<Float>, across plane: SIMD4<Float>) -> SIMD4<Float> {
        let q = reflectionMatrix(plane).transpose * p
        let len = simd_length(SIMD3(q.x, q.y, q.z))
        return len > 1e-9 ? q / len : SIMD4(0, 0, 0, 1)
    }

    /// The frustum planes of the part of the screen inside `ndcRect` (x0, y0, x1, y1), for a reverse-Z,
    /// infinite-far view-projection: left, right, bottom, top, near (inward normals).
    public static func frustumPlanes(viewProjection m: simd_float4x4, ndcRect r: SIMD4<Float>) -> [SIMD4<Float>] {
        let t = m.transpose
        let row0 = t.columns.0, row1 = t.columns.1, row2 = t.columns.2, row3 = t.columns.3
        let raw = [row0 - r.x * row3,   // x/w >= x0
                   r.z * row3 - row0,   // x/w <= x1
                   row1 - r.y * row3,   // y/w >= y0
                   r.w * row3 - row1,   // y/w <= y1
                   row3 - row2]         // near (reverse-Z): z <= w
        return raw.map { p in
            let len = simd_length(SIMD3(p.x, p.y, p.z))
            return len > 1e-9 ? p / len : SIMD4(0, 0, 0, 1)
        }
    }

    // MARK: - Choosing the planes of a frame

    /// A mirror plane chosen for this frame.
    public struct Selection: Equatable, Sendable {
        /// Index into the scene's mirror list + 1: the plane's identity from frame to frame. The mirror mask
        /// stores the plane's slot in the chosen list instead (a half float holds 1...4 exactly, not ids above
        /// 2048); ForwardReflectionsPass maps last frame's slots to this frame's by this id.
        public var id: UInt32
        /// The plane, flipped so the camera is on its positive side.
        public var plane: SIMD4<Float>
        public var bounds: AABB
        /// Where the plane's bounds land on screen (NDC x0, y0, x1, y1, clamped to the screen).
        public var ndcRect: SIMD4<Float>
        /// Share of the screen covered by `ndcRect` (0…1), the ranking used to choose planes.
        public var screenFraction: Float
    }

    /// Up to `maxCount` planes of `mirrors`, the ones covering most of the screen (their bounds' screen
    /// rectangle). Planes behind the camera, outside the frustum, or with the camera (nearly) in them are skipped.
    public static func select(_ mirrors: [PlanarMirror], camera: SIMD3<Float>, viewProjection: simd_float4x4,
                              maxCount: Int = maxPlanes) -> [Selection] {
        guard maxCount > 0 else { return [] }
        let frustum = Frustum(viewProjection: viewProjection)
        var out: [Selection] = []
        for (i, mirror) in mirrors.enumerated() {
            let side = mirror.distance(to: camera)
            guard abs(side) > 0.02 else { continue }
            let box = AABB(min: mirror.bounds.min - 0.01, max: mirror.bounds.max + 0.01)
            guard frustum.intersects(box) else { continue }
            guard let rect = screenRect(box, viewProjection: viewProjection) else { continue }
            let fraction = (rect.z - rect.x) * (rect.w - rect.y) / 4
            guard fraction > 1e-5 else { continue }
            out.append(Selection(id: UInt32(i + 1), plane: side > 0 ? mirror.plane : -mirror.plane,
                                 bounds: mirror.bounds, ndcRect: rect, screenFraction: fraction))
        }
        out.sort { $0.screenFraction != $1.screenFraction ? $0.screenFraction > $1.screenFraction : $0.id < $1.id }
        return Array(out.prefix(min(maxCount, maxPlanes)))
    }

    /// Screen rectangle (NDC, clamped to [-1, 1]) of a box. The whole screen when part of the box is behind
    /// the camera (conservative); nil when it is entirely behind.
    static func screenRect(_ box: AABB, viewProjection m: simd_float4x4) -> SIMD4<Float>? {
        var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
        var behind = 0
        for k in 0..<8 {
            let p = SIMD3(k & 1 == 0 ? box.min.x : box.max.x, k & 2 == 0 ? box.min.y : box.max.y,
                          k & 4 == 0 ? box.min.z : box.max.z)
            let c = m * SIMD4(p, 1)
            if c.w <= 1e-4 { behind += 1; continue }
            let ndc = SIMD2(c.x, c.y) / c.w
            lo = simd_min(lo, ndc); hi = simd_max(hi, ndc)
        }
        if behind == 8 { return nil }
        if behind > 0 { return SIMD4(-1, -1, 1, 1) }
        let a = simd_clamp(lo, SIMD2(repeating: -1), SIMD2(repeating: 1))
        let b = simd_clamp(hi, SIMD2(repeating: -1), SIMD2(repeating: 1))
        guard b.x > a.x, b.y > a.y else { return nil }
        return SIMD4(a.x, a.y, b.x, b.y)
    }

    /// The selected plane a surface point belongs to (its `id`), or 0 (mirror of `nf_mirror_plane_id` in
    /// PlanarMirrors.h). `tolerance` is how far off the plane the point may be (depth precision).
    public static func planeID(_ selections: [Selection], point: SIMD3<Float>, normal: SIMD3<Float>, tolerance: Float) -> UInt32 {
        for s in selections {
            let n = SIMD3(s.plane.x, s.plane.y, s.plane.z)
            guard abs(simd_dot(n, normal)) > 0.995, abs(simd_dot(n, point) + s.plane.w) < tolerance else { continue }
            let lo = s.bounds.min - tolerance, hi = s.bounds.max + tolerance
            if all(point .>= lo) && all(point .<= hi) { return s.id }
        }
        return 0
    }
}
