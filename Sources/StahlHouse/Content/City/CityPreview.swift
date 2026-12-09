import DemoKit
import Foundation
import Nightfall
import simd

/// Debug images for the city, written when `STAHL_DEBUG_DIR` is set:
///   - `city_preview_<camera>.png`: the distant lights projected through a scene camera
///     with that camera's exposure, simple haze extinction and terrain occlusion
///     (a horizon profile per image column). Stand-in for DistantLightsPass.
///   - `city_plan.png`: top-down light density, coloured by the lights' colours.
///   - `city_emission_map.png` (written by `CityEmissionMap`).
enum CityPreview {
    static func writeAll(lights: [DistantLight], config: StahlConfig, emission: [SIMD3<Float>]) {
        let cams = StahlCameras.all
        for name in ["shulman", "grid", "skyline", "terrace", "overview"] {
            guard let cam = cams[name], let path = config.debugPath("city_preview_\(name).png") else { continue }
            let occlude = name != "overview"
            render(lights: lights, camera: cam, width: 1600, height: name == "shulman" ? 1280 : 900, occlusion: occlude, to: path)
        }
        if let path = config.debugPath("city_plan.png") {
            plan(lights: lights, to: path, min: SIMD2(-20_000, -6_000), max: SIMD2(30_000, 44_000), size: 2048)
        }
        if let path = config.debugPath("city_plan_near.png") {
            plan(lights: lights, to: path, min: SIMD2(-3_000, -500), max: SIMD2(5_000, 7_500), size: 2048)
        }
    }

    /// Projects every light; additive splats; tone map x/(1+x).
    static func render(lights: [DistantLight], camera: Camera, width: Int, height: Int, occlusion: Bool, to path: String) {
        let aspect = Float(width) / Float(height)
        let view = camera.viewMatrix
        let proj = camera.projectionMatrix(aspect: aspect)
        let vp = proj * view
        let fovY = camera.verticalFOV(aspect: aspect)
        let pixelAngle = 2 * tan(fovY / 2) / Float(height)
        let pixelSolidAngle = pixelAngle * pixelAngle
        let exposure = camera.exposure
        let eye = camera.position
        let fog = StahlEnvironment.make(.clear, era: .led).fog
        let terrain = TerrainModel.shared

        // Horizon profile: for each column, the max elevation angle of the terrain along that azimuth as a
        // function of distance (sampled at geometric steps).
        let steps = 220
        var dists: [Float] = []
        var d: Float = 3
        for _ in 0..<steps { dists.append(d); d *= 1.045 }
        var horizon = [Float](repeating: -.pi, count: width * steps)
        if occlusion {
            let fwd = camera.forward, right = camera.right, up = camera.up
            let tanX = tan(fovY / 2) * aspect
            horizon.withUnsafeMutableBufferPointer { hb in
                DispatchQueue.concurrentPerform(iterations: width) { x in
                    let ndc = (Float(x) + 0.5) / Float(width) * 2 - 1
                    var dir = fwd + right * (ndc * tanX)
                    dir -= up * simd_dot(dir, up) * 0
                    let flat = simd_normalize(SIMD2(dir.x, dir.z))
                    var best: Float = -.pi
                    for (k, dist) in dists.enumerated() {
                        let p = SIMD2(eye.x, eye.z) + flat * dist
                        let h = max(0, terrain.height(p.x, p.y))
                        // Earth curvature drop with refraction (k = 0.13).
                        let drop = dist * dist / (2 * 6_371_000 / (1 - 0.13))
                        best = max(best, atan2(h - drop - eye.y, dist))
                        hb[x * steps + k] = best
                    }
                }
            }
        }
        // Accumulate in per-thread buffers.
        let chunks = 8
        var images = [[SIMD3<Float>]](repeating: [], count: chunks)
        images.withUnsafeMutableBufferPointer { ib in
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                var img = [SIMD3<Float>](repeating: .zero, count: width * height)
                let lo = lights.count * c / chunks, hi = lights.count * (c + 1) / chunks
                for i in lo..<hi {
                    let l = lights[i]
                    let clip = vp * SIMD4(l.position, 1)
                    guard clip.w > 0.1 else { continue }
                    let ndc = SIMD2(clip.x, clip.y) / clip.w
                    let px = (ndc.x * 0.5 + 0.5) * Float(width) - 0.5
                    let py = (0.5 - ndc.y * 0.5) * Float(height) - 0.5
                    guard px > -1, py > -1, px < Float(width), py < Float(height) else { continue }
                    let delta = l.position - eye
                    let dist = simd_length(delta)
                    if occlusion {
                        let col = min(width - 1, max(0, Int(px + 0.5)))
                        let hd = simd_length(SIMD2(delta.x, delta.z))
                        // Last horizon sample closer than the light (minus a margin for the ground it stands on).
                        var lo2 = 0, hi2 = steps - 1
                        let target = hd * 0.97 - 20
                        if target > dists[0] {
                            while hi2 - lo2 > 1 { let m = (lo2 + hi2) / 2; if dists[m] < target { lo2 = m } else { hi2 = m } }
                            let drop = hd * hd / (2 * 6_371_000 / (1 - 0.13))
                            let elev = atan2(delta.y - drop, hd)
                            if horizon[col * steps + lo2] > elev + 0.0004 { continue }
                        }
                    }
                    // Haze transmittance along the slant path (exponential height fog).
                    let h1 = eye.y, h2 = l.position.y
                    let H = 1 / fog.heightFalloff
                    let tau: Float
                    if abs(h1 - h2) < 1 { tau = fog.density * exp(-(h1 - fog.baseHeight) / H) * dist }
                    else { tau = fog.density * H * dist / (h1 - h2) * (exp(-(h2 - fog.baseHeight) / H) - exp(-(h1 - fog.baseHeight) / H)) }
                    let E = l.intensity / max(1, dist * dist) * exp(-tau)
                    let lum = l.color * (E / pixelSolidAngle * exposure)
                    let ix = Int(floor(px)), iy = Int(floor(py))
                    let fx = px - Float(ix), fy = py - Float(iy)
                    for (dx, dy, w) in [(0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)), (0, 1, (1 - fx) * fy), (1, 1, fx * fy)] {
                        let x = ix + dx, y = iy + dy
                        guard x >= 0, y >= 0, x < width, y < height else { continue }
                        img[y * width + x] += lum * w
                    }
                }
                ib[c] = img
            }
        }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            var v = SIMD3<Float>.zero
            for c in 0..<chunks { v += images[c][i] }
            // A touch of glow so single pixels read, then a soft shoulder.
            for ch in 0..<3 {
                let m = v[ch] / (1 + v[ch])
                rgba[i * 4 + ch] = UInt8(min(255, ColorMath.linearToSrgb(m) * 255))
            }
        }
        TextureGen.writeRGBA(rgba, width: width, height: height, to: path)
    }

    /// Top-down light map (log-scaled intensity per pixel, in the lights' colours).
    static func plan(lights: [DistantLight], to path: String, min lo: SIMD2<Float>, max hi: SIMD2<Float>, size: Int) {
        var img = [SIMD3<Float>](repeating: .zero, count: size * size)
        let scale = Float(size) / (hi - lo)
        for l in lights {
            let p = (SIMD2(l.position.x, l.position.z) - lo) * scale
            let x = Int(p.x), y = Int(p.y)
            guard x >= 0, y >= 0, x < size, y < size else { continue }
            img[y * size + x] += l.color * l.intensity
        }
        var rgba = [UInt8](repeating: 255, count: size * size * 4)
        for i in 0..<(size * size) {
            let v = img[i]
            let m = v.max()
            let k = m > 0 ? log10(1 + m) / 4 / m : 0
            for ch in 0..<3 { rgba[i * 4 + ch] = UInt8(min(255, v[ch] * k * 255)) }
        }
        TextureGen.writeRGBA(rgba, width: size, height: size, to: path)
    }
}
