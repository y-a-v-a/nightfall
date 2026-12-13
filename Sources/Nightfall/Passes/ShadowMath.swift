import simd

/// Fits moon (directional light) shadow cascades to the camera.
///
/// Each cascade covers one depth slice of the view frustum with the bounding
/// sphere of that slice, so its size only depends on the slice (not on where
/// the camera looks) and does not "breathe" as the camera turns. The light-space
/// origin is snapped to whole texels, so a moving camera slides the map by
/// whole texels and shadow edges do not shimmer.
public enum CascadeFitting {
    public struct Cascade: Equatable {
        /// World → cascade clip space (reverse-Z orthographic).
        public var viewProj: simd_float4x4
        /// Far end of the cascade's slice, as linear view depth (m).
        public var splitFar: Float
        /// Size of one texel in world units (m).
        public var texelWorldSize: Float
        /// Bounding sphere of the slice (after snapping).
        public var center: SIMD3<Float>
        public var radius: Float
    }

    /// Split distances (far end of each slice) between `near` and `far`:
    /// a blend of logarithmic and uniform splits ("practical split scheme").
    public static func splits(count: Int, near: Float, far: Float, lambda: Float = 0.9) -> [Float] {
        let n = max(near, 0.5)
        return (1...max(count, 1)).map { i in
            let t = Float(i) / Float(count)
            let log = n * pow(far / n, t)
            let uni = n + (far - n) * t
            return lambda * log + (1 - lambda) * uni
        }
    }

    /// Centre (distance along the view axis) and radius of the smallest sphere
    /// through the corners of a frustum slice [n, f] whose corner directions
    /// make tan = `k` with the axis (k² = tanX² + tanY²).
    public static func sliceSphere(near n: Float, far f: Float, k: Float) -> (center: Float, radius: Float) {
        let k2 = k * k
        var z = 0.5 * (f + n) * (1 + k2)
        if z > f { z = f }
        let rn = (pow(z - n, 2) + n * n * k2).squareRoot()
        let rf = (pow(f - z, 2) + f * f * k2).squareRoot()
        return (z, max(rn, rf))
    }

    /// The light-space y window (bottom, top, relative to the cascade centre) that holds every
    /// point of the sphere (`centerWorld`, `radius`) whose height lies in `heights`, or nil when
    /// that would not be clearly smaller than the sphere's own ±radius.
    ///
    /// Light-space y is up tilted towards the light: a point's y is its height times the axis's
    /// vertical part (cos elevation) plus its horizontal offset times the horizontal part (sin
    /// elevation). Under a low sun a slab of heights a few metres thick then spans much less of
    /// y than the sphere does. The window's size depends only on the radius and the heights, and
    /// its bottom is snapped to whole texels of the window, so a moving cascade slides by whole
    /// texels (as the square fit does) and an unmoved one keeps the same matrix.
    public static func heightWindow(rotation: simd_float4x4, centerWorld: SIMD3<Float>, centerLightY: Float, radius: Float,
                                    heights: ClosedRange<Float>, resolution: Int) -> (bottom: Float, top: Float)? {
        let axisY = SIMD3<Float>(rotation.columns.0.y, rotation.columns.1.y, rotation.columns.2.y)   // world direction of light-space y
        let horizontal = simd_length(SIMD2(axisY.x, axisY.z))
        let vertical = abs(axisY.y)
        let needed = radius * horizontal + vertical * (heights.upperBound - heights.lowerBound) / 2
        guard needed < 0.9 * radius else { return nil }
        // Two texels of margin each side cover the snapping below.
        let half = min(radius, needed * (1 + 4 / Float(max(resolution, 1))))
        var mid = axisY.y * ((heights.lowerBound + heights.upperBound) / 2 - centerWorld.y)
        mid = min(max(mid, -radius + half), radius - half)
        let texel = 2 * half / Float(max(resolution, 1))
        let bottom = ((centerLightY + mid - half) / texel).rounded(.down) * texel - centerLightY
        return (bottom, bottom + 2 * half)
    }

    /// A stable rotation from world to light space looking along -`towardsLight`.
    public static func lightRotation(towardsLight l: SIMD3<Float>) -> simd_float4x4 {
        let dir = simd_normalize(l)
        let up: SIMD3<Float> = abs(dir.y) > 0.99 ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0)
        return Projection.lookAt(eye: .zero, target: -dir, up: up)
    }

    /// Fits `count` cascades.
    /// - Parameters:
    ///   - cameraView: world → view matrix of the camera.
    ///   - tanHalfFovY, aspect, near: the camera's projection.
    ///   - maxDistance: view depth covered by the last cascade (m).
    ///   - towardsLight: unit vector towards the moon.
    ///   - casterBounds: world bounds of every shadow caster (sets how far the
    ///     map reaches towards the moon).
    ///   - snapFraction: 0 snaps the centre to whole texels. A value s > 0
    ///     snaps it to a grid of about s × radius instead and widens the map
    ///     by half a grid step, so the matrix only changes when the camera
    ///     has moved that far. That is what lets a cascade be cached.
    ///   - heightRange: optional (RenderSettings.Shadows.fitCascadeHeight): given a cascade's
    ///     sphere (snapped centre, radius), the world heights (y) between which everything
    ///     that can receive a shadow inside it lies, or nil. The map then covers only the
    ///     sphere's part between those heights in light-space y (see `heightWindow`) and
    ///     stops being square; nil keeps the sphere's square.
    public static func fit(cameraView: simd_float4x4, tanHalfFovY: Float, aspect: Float, near: Float, maxDistance: Float,
                           count: Int, resolution: Int, towardsLight: SIMD3<Float>, casterBounds: AABB,
                           snapFraction: Float = 0, splitLambda: Float = 0.9,
                           heightRange: ((SIMD3<Float>, Float) -> ClosedRange<Float>?)? = nil) -> [Cascade] {
        let invView = cameraView.inverse
        let camPos = invView.columns.3.xyz
        let forward = -simd_normalize(invView.columns.2.xyz)
        let k = tanHalfFovY * (1 + aspect * aspect).squareRoot()
        let splitFars = splits(count: count, near: near, far: maxDistance, lambda: splitLambda)
        let rotation = lightRotation(towardsLight: towardsLight)
        let dir = simd_normalize(towardsLight)
        var cascades: [Cascade] = []
        var sliceNear = near
        for i in 0..<count {
            let sliceFar = splitFars[i]
            let s = sliceSphere(near: sliceNear, far: sliceFar, k: k)
            // Quantise the radius so float noise does not change the texel size.
            let sliceRadius = (s.radius * 16).rounded(.up) / 16
            let snap = max(snapFraction, 0)
            let radius = snap > 0 ? (sliceRadius * (1 + 0.5 * snap) * 16).rounded(.up) / 16 : sliceRadius
            let centerWorld = camPos + forward * s.center
            let texel = 2 * radius / Float(resolution)
            // Snap the centre in light space: to whole texels, or to a coarser
            // grid (a whole number of texels, at most snap × slice radius, so
            // the widened map still holds the whole slice).
            let step = snap > 0 ? max(1, (sliceRadius * snap / texel).rounded(.down)) * texel : texel
            var c = rotation.transformPoint(centerWorld)
            if snap > 0 {
                // Along the light too: otherwise the depth offset changes
                // with every camera step and the matrix is never the same.
                c.x = (c.x / step).rounded() * step
                c.y = (c.y / step).rounded() * step
                c.z = (c.z / step).rounded() * step
            } else {
                c.x = (c.x / texel).rounded(.down) * texel
                c.y = (c.y / texel).rounded(.down) * texel
            }
            let snappedWorld = rotation.inverse.transformPoint(c)
            // Depth range: from the caster nearest the moon to the far side of
            // the slice's sphere. Casters further from the moon than that
            // cannot shadow anything this cascade is used for, and leaving them
            // out lets the frustum cull them.
            var towards: Float = radius
            let away: Float = radius + 1
            if casterBounds.min.x <= casterBounds.max.x {
                let corners = (0..<8).map { j -> SIMD3<Float> in
                    SIMD3(j & 1 == 0 ? casterBounds.min.x : casterBounds.max.x,
                          j & 2 == 0 ? casterBounds.min.y : casterBounds.max.y,
                          j & 4 == 0 ? casterBounds.min.z : casterBounds.max.z)
                }
                let along = corners.map { simd_dot($0 - snappedWorld, dir) }
                towards = min(max(along.max()!, radius), 4000)
                if snap > 0 {
                    // Coarse steps, so a caster moving at the edge of the
                    // scene does not change the matrix every frame.
                    let q = max(16, radius)
                    towards = (towards / q).rounded(.up) * q
                }
            }
            var bottom = -radius, top = radius
            if let band = heightRange?(snappedWorld, radius),
               let w = heightWindow(rotation: rotation, centerWorld: snappedWorld, centerLightY: c.y, radius: radius,
                                    heights: band, resolution: resolution) {
                (bottom, top) = w
            }
            let view = rotation * simd_float4x4(translation: -(snappedWorld + dir * (towards + 1)))
            let proj = Projection.reverseZOrthographic(left: -radius, right: radius, bottom: bottom, top: top,
                                                       near: 0, far: towards + 1 + away)
            cascades.append(Cascade(viewProj: proj * view, splitFar: sliceFar, texelWorldSize: texel,
                                    center: snappedWorld, radius: radius))
            sliceNear = sliceFar
        }
        return cascades
    }
}

/// Quadtree allocator for square power-of-two tiles in a square atlas.
/// Allocations stay where they are until freed, so cached tiles keep their
/// contents from frame to frame.
public final class ShadowAtlasAllocator {
    public let size: Int
    public let minTile: Int

    private enum Node {
        case free
        case used
        case split
    }
    // Full quadtree stored by level: level 0 is the whole atlas.
    private var levels: [[Node]]

    /// The quadtree halves exactly, so `size` and `minTile` are rounded down
    /// to powers of two (at least 1; `minTile` at most `size`).
    public init(size: Int, minTile: Int = 64) {
        func powerOfTwo(atMost n: Int) -> Int {
            var p = 1
            while p <= n / 2 { p *= 2 }
            return p
        }
        self.size = powerOfTwo(atMost: size)
        self.minTile = powerOfTwo(atMost: min(minTile, self.size))
        var levels: [[Node]] = []
        var n = 1
        var s = self.size
        while s >= self.minTile {
            levels.append(Array(repeating: .free, count: n * n))
            n *= 2
            s /= 2
        }
        self.levels = levels
    }

    private func level(forTile tile: Int) -> Int? {
        guard tile > 0 else { return nil }
        var s = size, l = 0
        while s > tile { s /= 2; l += 1 }
        return s == tile && l < levels.count ? l : nil
    }

    /// Origin (in texels) of a free `tile` × `tile` square, or nil when full.
    public func allocate(_ tile: Int) -> SIMD2<Int>? {
        guard let target = level(forTile: tile) else { return nil }
        return allocate(level: 0, x: 0, y: 0, target: target)
    }

    private func allocate(level l: Int, x: Int, y: Int, target: Int) -> SIMD2<Int>? {
        let n = 1 << l
        let i = y * n + x
        switch levels[l][i] {
        case .used:
            return nil
        case .free:
            if l == target {
                levels[l][i] = .used
                let s = size >> l
                return SIMD2(x * s, y * s)
            }
            levels[l][i] = .split
            for c in 0..<4 { levels[l + 1][(2 * y + c / 2) * (2 * n) + 2 * x + c % 2] = .free }
            return allocate(level: l, x: x, y: y, target: target)
        case .split:
            if l == target { return nil }
            for c in 0..<4 {
                if let r = allocate(level: l + 1, x: 2 * x + c % 2, y: 2 * y + c / 2, target: target) { return r }
            }
            return nil
        }
    }

    /// Frees a tile returned by `allocate`.
    public func free(origin: SIMD2<Int>, tile: Int) {
        guard let l = level(forTile: tile) else { return }
        var x = origin.x / tile, y = origin.y / tile
        var lv = l
        levels[lv][y * (1 << lv) + x] = .free
        // Merge four free siblings back into their parent.
        while lv > 0 {
            let px = x / 2, py = y / 2
            let n = 1 << lv
            let siblings = (0..<4).map { levels[lv][(2 * py + $0 / 2) * n + 2 * px + $0 % 2] }
            guard siblings.allSatisfy({ if case .free = $0 { return true } else { return false } }) else { break }
            lv -= 1
            x = px
            y = py
            levels[lv][y * (1 << lv) + x] = .free
        }
    }

    /// Fraction of the atlas area in use.
    public var usage: Float {
        var used = 0
        for (l, nodes) in levels.enumerated() {
            let s = size >> l
            used += nodes.filter { if case .used = $0 { return true } else { return false } }.count * s * s
        }
        return Float(used) / Float(size * size)
    }
}
