import Foundation
import simd

// Conventions: right-handed, +Y up, camera looks down -Z, column vectors,
// clip = P * V * M * p, Metal NDC with z in [0, 1], reverse-Z.

public extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
    init(_ v: SIMD3<Float>, _ w: Float) { self.init(v.x, v.y, v.z, w) }
}

public extension simd_float4x4 {
    static var identity: simd_float4x4 { matrix_identity_float4x4 }

    init(translation t: SIMD3<Float>) {
        self = matrix_identity_float4x4
        columns.3 = SIMD4(t.x, t.y, t.z, 1)
    }

    init(scale s: SIMD3<Float>) {
        self = simd_float4x4(diagonal: SIMD4(s.x, s.y, s.z, 1))
    }

    init(rotation q: simd_quatf) {
        self = simd_float4x4(q)
    }

    /// Rotation of `angle` radians about `axis` (right-hand rule).
    init(rotationAbout axis: SIMD3<Float>, angle: Float) {
        self = simd_float4x4(simd_quatf(angle: angle, axis: simd_normalize(axis)))
    }

    /// translation * rotation * scale.
    init(translation t: SIMD3<Float>, rotation q: simd_quatf = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), scale s: SIMD3<Float> = SIMD3(repeating: 1)) {
        self = simd_float4x4(translation: t) * simd_float4x4(q) * simd_float4x4(scale: s)
    }

    var translation: SIMD3<Float> { columns.3.xyz }

    var upperLeft3x3: simd_float3x3 {
        simd_float3x3(columns.0.xyz, columns.1.xyz, columns.2.xyz)
    }

    /// Inverse transpose of the upper 3×3, as a 4×4 (for transforming normals).
    var normalMatrix: simd_float4x4 {
        let m = upperLeft3x3.inverse.transpose
        return simd_float4x4(SIMD4(m.columns.0, 0), SIMD4(m.columns.1, 0), SIMD4(m.columns.2, 0), SIMD4(0, 0, 0, 1))
    }

    func transformPoint(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let r = self * SIMD4(p, 1)
        return r.xyz / r.w
    }

    func transformDirection(_ d: SIMD3<Float>) -> SIMD3<Float> {
        (self * SIMD4(d, 0)).xyz
    }
}

public enum Projection {
    /// Reverse-Z perspective with an infinite far plane.
    /// View-space z = -near maps to depth 1, z → -∞ maps to depth 0.
    public static func reverseZInfinite(fovY: Float, aspect: Float, near: Float) -> simd_float4x4 {
        let f = 1 / tan(fovY * 0.5)
        return simd_float4x4(columns: (
            SIMD4(f / aspect, 0, 0, 0),
            SIMD4(0, f, 0, 0),
            SIMD4(0, 0, 0, -1),
            SIMD4(0, 0, near, 0)
        ))
    }

    /// Reverse-Z perspective with a finite far plane (local-light shadows).
    public static func reverseZ(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let f = 1 / tan(fovY * 0.5)
        let a = near / (far - near)
        let b = far * near / (far - near)
        return simd_float4x4(columns: (
            SIMD4(f / aspect, 0, 0, 0),
            SIMD4(0, f, 0, 0),
            SIMD4(0, 0, a, -1),
            SIMD4(0, 0, b, 0)
        ))
    }

    /// Reverse-Z orthographic projection (cascaded shadow maps): z = -near → 1, z = -far → 0.
    public static func reverseZOrthographic(left: Float, right: Float, bottom: Float, top: Float, near: Float, far: Float) -> simd_float4x4 {
        let sx = 2 / (right - left)
        let sy = 2 / (top - bottom)
        let sz = 1 / (far - near)
        return simd_float4x4(columns: (
            SIMD4(sx, 0, 0, 0),
            SIMD4(0, sy, 0, 0),
            SIMD4(0, 0, sz, 0),
            SIMD4(-(right + left) / (right - left), -(top + bottom) / (top - bottom), far * sz, 1)
        ))
    }

    /// Adds a sub-pixel offset (in NDC units) to a perspective projection, so
    /// that every projected point moves by exactly `ndcOffset` on screen.
    public static func jittered(_ p: simd_float4x4, ndcOffset: SIMD2<Float>) -> simd_float4x4 {
        var m = p
        // clip.w = -z_view for perspective, so subtracting offset * z in x/y
        // adds offset * w, i.e. ndc += offset.
        m.columns.2.x -= ndcOffset.x
        m.columns.2.y -= ndcOffset.y
        return m
    }

    /// Converts a jitter in pixels (+x right, +y down) to an NDC offset.
    public static func ndcJitter(pixels: SIMD2<Float>, size: SIMD2<Int>) -> SIMD2<Float> {
        SIMD2(2 * pixels.x / Float(size.x), -2 * pixels.y / Float(size.y))
    }

    /// Right-handed look-at view matrix (camera looks down -Z).
    public static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float> = SIMD3(0, 1, 0)) -> simd_float4x4 {
        let f = simd_normalize(target - eye)
        var r = simd_cross(f, up)
        if simd_length_squared(r) < 1e-10 { r = simd_cross(f, SIMD3(0, 0, 1)) }
        r = simd_normalize(r)
        let u = simd_cross(r, f)
        return simd_float4x4(columns: (
            SIMD4(r.x, u.x, -f.x, 0),
            SIMD4(r.y, u.y, -f.y, 0),
            SIMD4(r.z, u.z, -f.z, 0),
            SIMD4(-simd_dot(r, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)
        ))
    }
}

/// Axis-aligned bounding box.
public struct AABB: Equatable, Sendable {
    public var min: SIMD3<Float>
    public var max: SIMD3<Float>

    public init(min: SIMD3<Float>, max: SIMD3<Float>) {
        self.min = min
        self.max = max
    }

    public static let empty = AABB(min: SIMD3(repeating: .infinity), max: SIMD3(repeating: -.infinity))

    public init(points: [SIMD3<Float>]) {
        self = .empty
        for p in points { extend(p) }
    }

    public var isEmpty: Bool { min.x > max.x || min.y > max.y || min.z > max.z }
    public var center: SIMD3<Float> { (min + max) * 0.5 }
    public var extent: SIMD3<Float> { (max - min) * 0.5 }

    public mutating func extend(_ p: SIMD3<Float>) {
        min = simd_min(min, p)
        max = simd_max(max, p)
    }

    public mutating func extend(_ b: AABB) {
        guard !b.isEmpty else { return }
        min = simd_min(min, b.min)
        max = simd_max(max, b.max)
    }

    /// Bounds of this box after an affine transform (Arvo's method).
    public func transformed(by m: simd_float4x4) -> AABB {
        guard !isEmpty else { return self }
        let c = m.transformPoint(center)
        let e = extent
        let a = m.upperLeft3x3
        let absE = SIMD3<Float>(
            abs(a.columns.0.x) * e.x + abs(a.columns.1.x) * e.y + abs(a.columns.2.x) * e.z,
            abs(a.columns.0.y) * e.x + abs(a.columns.1.y) * e.y + abs(a.columns.2.y) * e.z,
            abs(a.columns.0.z) * e.x + abs(a.columns.1.z) * e.y + abs(a.columns.2.z) * e.z
        )
        return AABB(min: c - absE, max: c + absE)
    }
}

/// Frustum planes (normals point inwards, plane · (p, 1) ≥ 0 means inside).
public struct Frustum: Sendable {
    /// left, right, bottom, top, near, far. The far plane of an infinite
    /// projection is degenerate and stored as (0, 0, 0, 1) (always inside).
    public var planes: [SIMD4<Float>]

    /// Extracts the planes of a reverse-Z view-projection (Metal clip z in [0, w], z = w at near).
    public init(viewProjection m: simd_float4x4) {
        let t = m.transpose
        let row0 = t.columns.0, row1 = t.columns.1, row2 = t.columns.2, row3 = t.columns.3
        let raw = [
            row3 + row0,  // left:   -w <= x
            row3 - row0,  // right:   x <= w
            row3 + row1,  // bottom
            row3 - row1,  // top
            row3 - row2,  // near (reverse-Z): z <= w
            row2,         // far  (reverse-Z): z >= 0
        ]
        planes = raw.map { p in
            let len = simd_length(p.xyz)
            return len > 1e-6 ? p / len : SIMD4(0, 0, 0, 1)
        }
    }

    /// A frustum with explicit planes (normals pointing inwards).
    public init(planes: [SIMD4<Float>]) {
        self.planes = planes
    }

    /// Contains everything (no culling).
    public static let everything = Frustum(planes: [])

    public func contains(point p: SIMD3<Float>) -> Bool {
        planes.allSatisfy { simd_dot($0, SIMD4(p, 1)) >= 0 }
    }

    /// Conservative AABB test (positive-vertex test). False means fully outside.
    public func intersects(_ box: AABB) -> Bool {
        for plane in planes {
            let n = plane.xyz
            let p = SIMD3<Float>(n.x >= 0 ? box.max.x : box.min.x,
                                 n.y >= 0 ? box.max.y : box.min.y,
                                 n.z >= 0 ? box.max.z : box.min.z)
            if simd_dot(n, p) + plane.w < 0 { return false }
        }
        return true
    }

    public func intersects(sphereCenter c: SIMD3<Float>, radius r: Float) -> Bool {
        planes.allSatisfy { simd_dot($0.xyz, c) + $0.w >= -r }
    }
}

/// Octahedral unit-vector encoding, identical to `nf_oct_encode` in Common.h.
public enum Octahedral {
    /// Unit vector → [-1, 1]².
    public static func encode(_ n: SIMD3<Float>) -> SIMD2<Float> {
        let a = n / (abs(n.x) + abs(n.y) + abs(n.z))
        var p = SIMD2(a.x, a.y)
        if a.z < 0 {
            let s = SIMD2<Float>(p.x >= 0 ? 1 : -1, p.y >= 0 ? 1 : -1)
            p = (SIMD2(1, 1) - SIMD2(abs(p.y), abs(p.x))) * s
        }
        return p
    }

    /// [-1, 1]² → unit vector.
    public static func decode(_ e: SIMD2<Float>) -> SIMD3<Float> {
        var n = SIMD3(e.x, e.y, 1 - abs(e.x) - abs(e.y))
        let t = Swift.max(-n.z, 0)
        n.x += n.x >= 0 ? -t : t
        n.y += n.y >= 0 ? -t : t
        return simd_normalize(n)
    }

    /// Round trip through rg16Snorm quantisation, as the G-buffer stores it.
    public static func quantizeSnorm16(_ e: SIMD2<Float>) -> SIMD2<Float> {
        let q = (simd_clamp(e, SIMD2(repeating: -1), SIMD2(repeating: 1)) * 32767).rounded(.toNearestOrEven)
        return q / 32767
    }
}

public enum LowDiscrepancy {
    /// Radical inverse of `index` in `base` (Halton). index starts at 1 for the usual sequence.
    public static func halton(_ index: Int, _ base: Int) -> Float {
        var f: Float = 1
        var r: Float = 0
        var i = index
        while i > 0 {
            f /= Float(base)
            r += f * Float(i % base)
            i /= base
        }
        return r
    }

    /// Halton(2,3) sub-pixel jitter in pixels, centred on 0 ([-0.5, 0.5)), for a sequence of `length` frames.
    public static func jitter(frame: Int, length: Int = 8) -> SIMD2<Float> {
        let i = (frame % max(1, length)) + 1
        return SIMD2(halton(i, 2) - 0.5, halton(i, 3) - 0.5)
    }
}

public extension Float {
    var radians: Float { self * .pi / 180 }
    var degrees: Float { self * 180 / .pi }
}

/// Small helpers used by content code.
public enum ColorMath {
    /// Linear Rec.709 colour of a black body (Kelvin), normalised so max channel = 1.
    ///
    /// Colour temperatures follow one convention, the white balance's
    /// (`ColorGrading.whiteBalanceMatrix`): a 6500 K Planckian radiator is display
    /// white. So this is the CIE Planckian colour of `kelvin` as seen adapted to
    /// 6500 K (von Kries in CAT02), which makes a lamp of K kelvin exactly neutral
    /// under a white balance of K, and 6500 K exactly (1, 1, 1). (The plain
    /// Planckian chromaticity in Rec.709, whose white is D65 and not the 6500 K
    /// Planckian point, came out about 5.6 % short of green after the matching
    /// white balance; the Tanner Helland fit before that, 6–8 %.) Below about
    /// 2000 K the colour is outside Rec.709 (blue would be negative) and is clipped,
    /// so it is only nearly neutral there.
    public static func blackbody(kelvin: Float) -> SIMD3<Float> {
        let balance = ColorGrading.whiteBalanceMatrix(kelvin: kelvin, tint: 0)
        let lin = simd_max(balance.inverse * SIMD3<Float>(repeating: 1), SIMD3(repeating: 0))
        return lin / Swift.max(lin.max(), 1e-6)
    }

    public static func srgbToLinear(_ c: Float) -> Float {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    public static func linearToSrgb(_ c: Float) -> Float {
        c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    /// Rec.709 luminance.
    public static func luminance(_ c: SIMD3<Float>) -> Float {
        simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722))
    }

    /// Packs linear RGBA [0, 1] into the NFVertex colour (r in the low byte).
    public static func packRGBA8(_ c: SIMD4<Float>) -> UInt32 {
        let q = simd_clamp(c, SIMD4(repeating: 0), SIMD4(repeating: 1)) * 255 + 0.5
        return UInt32(q.x) | (UInt32(q.y) << 8) | (UInt32(q.z) << 16) | (UInt32(q.w) << 24)
    }
}
