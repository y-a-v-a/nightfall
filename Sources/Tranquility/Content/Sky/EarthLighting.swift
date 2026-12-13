import DemoKit
import Foundation
import Nightfall
import simd

/// The sunlit Earth as the Moon sees it, baked into the planet's texture.
///
/// The sky pass draws `Environment.planet` as a Lambert sphere: texture × sunlight × max(μ0, 0) / π,
/// μ0 the cosine of the sun's angle to the surface at the pixel. Lambert's law alone fades the disc
/// linearly into the terminator, a broad blur with no relief, and has no glint, no air and no cloud
/// shadows. But the Earth hangs still in the lunar sky and the sun hardly moves during a visit,
/// so everything the law misses can be baked here, per texel, for the one geometry Tranquility Base
/// sees (`View`), and divided by μ0: the renderer multiplies it back. What the texture holds is
/// the radiance factor ρ (L = ρ E / π) over μ0:
///
///   - clouds lit by Lambert's law (with Minnaert's k = 0.85, flatter, the day side stayed bright
///     down to the terminator and the globe read as a dome), their tops' relief shaded by the low
///     sun near it, and shadowed
///     by taller cloud towards the sun, marched through the cloud-top heights;
///   - the surface under them, shadowed by the cloud towards the sun: near the terminator the
///     shadows fall tens of kilometres beside the clouds that cast them;
///   - the sun's glint on open water (Cox and Munk's wave slopes): a compact core from a calm sea
///     with a fainter skirt, dimmed under cloud;
///   - the air: sunlight and the view through it dimmed (and reddened) by its airmass, the twilight
///     (`twilight`): the last ~3.5° before the terminator fading to black, warm in its last two,
///     high cloud tops keeping the light longer than the sea beside them, and the blue light the
///     air scatters (Rayleigh, with a little haze; single scattering), brighter towards the lit limb.
///
/// The night side stays black: the renderer draws nothing where μ0 < 0.
enum EarthLighting {
    /// The geometry the disc is seen in.
    struct View {
        /// Unit vector towards the sun.
        var sun: SIMD3<Float>
        /// Unit vector from the observer towards the Earth's centre.
        var toward: SIMD3<Float>
        /// The Earth's north pole and its rotation about it (`Environment.Planet`).
        var pole: SIMD3<Float>
        var rotation: Float

        /// The renderer's planet frame (`sky_planet`): x the meridian facing the viewer at rotation
        /// 0, y = pole × x.
        var frame: (x: SIMD3<Float>, y: SIMD3<Float>, pole: SIMD3<Float>) {
            let C = simd_normalize(toward), p = simd_normalize(pole)
            var fx = -C - simd_dot(-C, p) * p
            if simd_length_squared(fx) < 1e-8 { fx = simd_cross(p, SIMD3(1, 0, 0)) }
            fx = simd_normalize(fx)
            return (fx, simd_cross(p, fx), p)
        }

        /// The world normal at geographic (latitude, longitude), degrees. The renderer's longitude
        /// is u × 2π (0 at u = 0), the texture's u × 360° − 180°.
        func normal(latitude: Float, longitude: Float) -> SIMD3<Float> {
            let f = frame
            let phi = (longitude + 180) * .pi / 180 - rotation, la = latitude * .pi / 180
            return cos(la) * (cos(phi) * f.x + sin(phi) * f.y) + sin(la) * f.pole
        }

        /// Latitude and longitude (degrees) of texel (i, j) in a map `width` wide.
        static func texel(_ i: Int, _ j: Int, width: Int) -> (lat: Float, lon: Float) {
            ((0.5 - (Float(j) + 0.5) / Float(width / 2)) * 180, (Float(i) + 0.5) / Float(width) * 360 - 180)
        }
    }

    static let earthRadius: Float = 6371

    /// μ0 over which the ground and the sea fade into the terminator: the last ~4° of arc. (0.22,
    /// the last 13°, read from the Moon as a blurred horizontal smear, a vignette with grey ghosts
    /// of cloud in it; over the last ~0.5° nothing is left, the renderer's hard cut at μ0 = 0
    /// must find black.)
    static let twilightWidth: Float = 0.062
    static let twilightStart: Float = 0.008

    /// The day side's fade into the terminator at the sun's height μ0. Sunlight grazing the
    /// lowest, thickest air dims and reddens (the airmasses) and is cut off by the horizon's
    /// clouds and relief over a few degrees; the twilight beyond it lies past μ0 = 0, where the
    /// renderer draws nothing, so the fade is moved onto the day side. Cloud tops `cloudTop` km
    /// up see the sun for longer (a 10 km top until the sun is ~3° under the ground's horizon):
    /// their fade is narrower, so towers and the thick systems stand lit a little past the
    /// low cloud and the sea, and the terminator is ragged where high cloud catches the last light.
    @inline(__always) static func twilight(_ mu0: Float, cloudTop: Float = 0) -> Float {
        let lift = sqrt(2 * max(cloudTop, 0) / earthRadius)
        let w = max(twilightWidth - 0.75 * lift, 0.022)
        let start = twilightStart * (1 - min(lift / 0.06, 1) * 0.6)
        return EarthTexture.smooth(start, start + w, mu0)
    }

    /// Optical depth of the air, vertically (red, green, blue): Rayleigh (650, 550, 450 nm) and a
    /// little haze. Somewhat under the textbook values (0.054, 0.097, 0.22) in red and green: with
    /// them the open sea came out a pale grey-blue, the deep blue of the Apollo photographs lost
    /// under its own sky.
    static let rayleigh = SIMD3<Float>(0.035, 0.07, 0.17)
    static let haze: Float = 0.012

    /// Airmass along a ray at cosine μ from the vertical (Kasten and Young), ~38 at the horizon.
    @inline(__always) static func airmass(_ mu: Float) -> Float {
        let m = max(mu, 0)
        let zenith = acos(min(m, 1)) * 180 / .pi
        return 1 / (m + 0.50572 * pow(max(96.07995 - zenith, 0.01), -1.6364))
    }

    /// The baked map: rgba16Float, `width` x `width / 2`, texel centres at longitude
    /// (i + ½) / width × 360° − 180° (Greenwich at u = 0.5, as `EarthTexture`), holding ρ / μ0.
    static func lit(width: Int, seed: UInt64, view: View) -> TextureAsset {
        let values = radiance(width: width, seed: seed, view: view)
        let bytes = values.withUnsafeBytes { Array($0) }
        return TextureAsset(name: "Earth (lit)", width: width, height: width / 2, format: .rgba16Float, pixels: bytes)
    }

    /// ρ / μ0 per texel, RGBA (alpha 1).
    static func radiance(width: Int, seed: UInt64, view: View) -> [Float16] {
        let w = width, h = width / 2, key = EarthTexture.foldedSeed(seed)
        let sun = simd_normalize(view.sun), C = simd_normalize(view.toward)
        let (fx, fy, pole) = view.frame
        let texelKm = 2 * Float.pi * earthRadius / Float(w)
        func geo(_ i: Int, _ j: Int) -> (lat: Float, lon: Float) { View.texel(i, j, width: w) }
        func normal(lat: Float, lon: Float) -> SIMD3<Float> { view.normal(latitude: lat, longitude: lon) }
        // Which rows and columns can be seen (with a margin for the shadow marches): the visible
        // hemisphere and ~20° beyond it.
        var visible = [Bool](repeating: false, count: w * h)
        for j in 0..<h {
            for i in 0..<w {
                let g = geo(i, j)
                visible[j * w + i] = simd_dot(normal(lat: g.lat, lon: g.lon), -C) > -0.35
            }
        }

        // Pass 1: the weather (optical depth, tops) where it can be seen.
        var tau = [Float](repeating: 0, count: w * h), top = [Float](repeating: 2, count: w * h)
        tau.withUnsafeMutableBufferPointer { tb in
            top.withUnsafeMutableBufferPointer { hb in
                guard let tp = tb.baseAddress, let hp = hb.baseAddress else { return }
                DispatchQueue.concurrentPerform(iterations: h) { j in
                    for i in 0..<w where visible[j * w + i] {
                        let g = geo(i, j)
                        let p = EarthTexture.sphere(latitude: g.lat, longitude: g.lon)
                        let d = EarthTexture.coast(latitude: g.lat, longitude: g.lon, point: p, seed: key)
                        let c = EarthTexture.cloud(latitude: g.lat, point: p, inland: d, seed: key)
                        tp[j * w + i] = c.tau
                        hp[j * w + i] = c.top
                    }
                }
            }
        }
        // Bilinear lookups at (latitude, longitude) in degrees.
        func at(_ field: [Float], lat: Float, lon: Float) -> Float {
            let x = (lon + 180) / 360 * Float(w) - 0.5, y = min(Float(h - 1), max(0, (90 - lat) / 180 * Float(h) - 0.5))
            let x0 = x.rounded(.down), y0 = y.rounded(.down)
            let tx = x - x0, ty = y - y0
            let i0 = ((Int(x0) % w) + w) % w, i1 = (i0 + 1) % w, j0 = Int(y0), j1 = min(h - 1, j0 + 1)
            let a = field[j0 * w + i0] + (field[j0 * w + i1] - field[j0 * w + i0]) * tx
            let b = field[j1 * w + i0] + (field[j1 * w + i1] - field[j1 * w + i0]) * tx
            return a + (b - a) * ty
        }
        // The cloud tops as a surface (km): tall where thick, low where thin.
        func surfaceHeight(_ t: Float, _ z: Float) -> Float { z * (1 - exp(-t / 3)) }

        let cosTheta = simd_dot(sun, C)   // the scattering angle's cosine (sunlight on, then back to us)
        let rayleighPhase = 0.75 * (1 + cosTheta * cosTheta)
        let g: Float = 0.7
        let hazePhase = (1 - g * g) / pow(1 + g * g - 2 * g * cosTheta, 1.5)
        let extinction = rayleigh + SIMD3(repeating: haze)

        var out = [Float16](repeating: 0, count: w * h * 4)
        out.withUnsafeMutableBufferPointer { ob in
            guard let op = ob.baseAddress else { return }
            DispatchQueue.concurrentPerform(iterations: h) { j in
                for i in 0..<w {
                    let o = (j * w + i) * 4
                    op[o + 3] = 1
                    guard visible[j * w + i] else {
                        op[o] = 0.3; op[o + 1] = 0.3; op[o + 2] = 0.3
                        continue
                    }
                    let (lat, lon) = geo(i, j)
                    let N = normal(lat: lat, lon: lon)
                    let la = lat * .pi / 180, phi = (lon + 180) * .pi / 180 - view.rotation
                    let east = -sin(phi) * fx + cos(phi) * fy
                    let north = -sin(la) * (cos(phi) * fx + sin(phi) * fy) + cos(la) * pole
                    let mu0 = simd_dot(N, sun), muV = max(simd_dot(N, -C), 0)
                    // Continue smoothly past the terminator (the renderer draws nothing there, but
                    // the mips must not darken the lit edge).
                    let m0 = max(mu0, 0.0015), mv = max(muV, 0.0015)
                    let p = EarthTexture.sphere(latitude: lat, longitude: lon)
                    let d = EarthTexture.coast(latitude: lat, longitude: lon, point: p, seed: key)
                    let s = EarthTexture.surface(latitude: lat, longitude: lon, point: p, distance: d, seed: key)
                    let t = tau[j * w + i], z = top[j * w + i]
                    let a = EarthTexture.cloudAlbedo(t)

                    // The sun's direction along the ground (east, north) and its elevation's cotangent.
                    let sE = simd_dot(sun, east), sN = simd_dot(sun, north)
                    let along = sqrt(sE * sE + sN * sN)
                    let dirE = along > 1e-5 ? sE / along : 0, dirN = along > 1e-5 ? sN / along : 0
                    let cotElev = along / m0
                    // Heightfield shadow from the cloud tops towards the sun, starting at height `z0`
                    // (km): the fraction of the light that gets through.
                    func shadow(from z0: Float, skipOwn: Bool) -> Float {
                        // A step per texel or so: sparser steps drew the shadows as streaks along
                        // the sun's azimuth.
                        let reach = min(max(16 - z0, 0) * cotElev, 400)
                        guard reach > 1 else { return 1 }
                        let steps = min(48, max(2, Int(1.2 * reach / texelKm) + 1))
                        var light: Float = 1
                        for k in (skipOwn ? 1 : 0)...steps {
                            let dist = reach * Float(k) / Float(steps)
                            let dLat = dist * dirN / earthRadius * 180 / .pi
                            let dLon = dist * dirE / earthRadius * 180 / .pi / max(cos(la), 0.05)
                            let qt = at(tau, lat: lat + dLat, lon: lon + dLon), qz = at(top, lat: lat + dLat, lon: lon + dLon)
                            let ray = z0 + dist / max(cotElev, 1e-4)
                            let occ = EarthTexture.smooth(-0.5, 0.5, qz * (1 - exp(-qt / 3)) - ray + 0.3)
                            light *= 1 - EarthTexture.cloudAlbedo(qt) * occ
                            if light < 0.01 { break }
                        }
                        return light
                    }
                    // Cloud tops' relief: the slope of their surface (km per km, east and north).
                    let hE = surfaceHeight(at(tau, lat: lat, lon: lon + 360 / Float(w)), at(top, lat: lat, lon: lon + 360 / Float(w)))
                        - surfaceHeight(at(tau, lat: lat, lon: lon - 360 / Float(w)), at(top, lat: lat, lon: lon - 360 / Float(w)))
                    let hN = surfaceHeight(at(tau, lat: lat + 180 / Float(h), lon: lon), at(top, lat: lat + 180 / Float(h), lon: lon))
                        - surfaceHeight(at(tau, lat: lat - 180 / Float(h), lon: lon), at(top, lat: lat - 180 / Float(h), lon: lon))
                    let relief: Float = 0.5
                    let slopeE = relief * hE / (2 * texelKm * max(cos(la), 0.05)), slopeN = relief * hN / (2 * texelKm)
                    let muC = max((mu0 - slopeE * sE - slopeN * sN) / sqrt(1 + slopeE * slopeE + slopeN * slopeN), 0)
                    let muCe = max(muC, 0.0015)

                    // Light through the air, to the ground and to a cloud top (the air above it).
                    let m0a = airmass(m0), mva = airmass(mv)
                    let sunGround = exp(-extinction * m0a), viewGround = exp(-extinction * mva)
                    let above = exp(-z / 8)
                    let sunCloud = exp(-extinction * m0a * above), viewCloud = exp(-extinction * mva * above)

                    // The cloud: Lambert (Minnaert, k = 1), shadowed by taller cloud towards the sun.
                    let k: Float = 1
                    var rho = SIMD3<Float>(repeating: 0), rhoCloud = SIMD3<Float>(repeating: 0)
                    if a > 1e-4 {
                        let lit = pow(muCe, k) * pow(mv, k - 1) * shadow(from: surfaceHeight(t, z), skipOwn: true)
                        rhoCloud = EarthTexture.cloudWhite * (a * lit) * sunCloud * viewCloud
                    }
                    // The surface under it: Lambert, shadowed by the cloud towards the sun (its own
                    // included) and seen through the cloud above it.
                    let ground = s.albedo * m0
                    let groundLight = shadow(from: 0, skipOwn: false)
                    var specular: Float = 0
                    if s.water > 0 {
                        // Sun glint: the sun mirrored by the waves' facets (Cox and Munk). A compact
                        // core, the near calm under the subtropical high there (waves sloped
                        // ~1.7-2.5°), over a fainter skirt of the rougher sea round it (~3.6°). Its
                        // mirror image of the sun needs the direct beam both ways, so cloud over the
                        // sea dims it (below). At the Earth's exposure (f/8, 1/250 s: mid-grey is a
                        // radiance factor of ~0.03) the glint shows wherever it passes ~0.05, so its
                        // visible size is set by how fast its flanks fall, not by its peak, which is
                        // held to 4 (a white spot, without a halo of bloom round it). (With Cox and
                        // Munk's 4-9 m/s, and even with a 1 m/s core, the glint was a broad foggy
                        // white haze some 250 pixels across in the gallery's frame.)
                        let hv = simd_normalize(sun + -C)
                        let cb = max(simd_dot(N, hv), 1e-3)
                        let tan2 = (1 - cb * cb) / (cb * cb)
                        let wind = 0.6 + 0.4 * EarthTexture.gfbm(p * 30, seed: key &+ 77, octaves: 3)
                        let core2 = 0.0009 + 0.001 * wind, skirt2: Float = 0.004
                        let pdf = 0.9 * exp(-tan2 / core2) / (.pi * core2) + 0.1 * exp(-tan2 / skirt2) / (.pi * skirt2)
                        let cosI = max(simd_dot(sun, hv), 0)
                        let fresnel = 0.02 + 0.98 * pow(1 - cosI, 5)
                        // The beam through the cloud: its forward-scattered part still images the
                        // sun, blurred: twice the delta-scaled depth, (1 − g) τ, of `cloudAlbedo`,
                        // so a veil dims it and a deck puts it out. (The full τ ringed every cloud
                        // with a dark halo where its thin edge cut the glint; the delta-scaled depth
                        // alone let it shine through the cloud as a haze.)
                        let direct = exp(-0.3 * t * (1 / m0 + 1 / mv))
                        let glint = min(Float.pi * fresnel * pdf / (4 * mv * pow(cb, 4)), 4) * direct
                        specular = s.water * glint * EarthTexture.smooth(0, 0.08, mu0) * EarthTexture.smooth(0, 0.08, muV)
                    }
                    rho += (ground * (1 - a) + SIMD3(repeating: specular)) * groundLight * sunGround * viewGround
                    // The air's own light: single scattering in a plane-parallel layer with spherical
                    // airmasses, Rayleigh and haze.
                    let mSum = m0a + mva
                    let scatter = (rayleigh * rayleighPhase + SIMD3(repeating: haze * 0.9 * hazePhase)) / extinction
                    rho += 0.25 * scatter * (mva / mSum) * (SIMD3(repeating: 1) - exp(-extinction * mSum))
                    // The terminator's twilight, moved onto the day side. Real sunlight fades across
                    // the terminator over a few degrees: the last of it grazes through the lowest,
                    // thickest air, refracted and scattered (the plane-parallel airmasses above stop
                    // at ~38) and cut by the horizon's clouds and relief, and the twilight reaches
                    // a few degrees into the night. The renderer draws nothing past μ0 = 0, so the
                    // bake fades the last ~3.5° of the day side to black instead (`twilight`):
                    // without it the disc kept a twelfth of its middle brightness to the very
                    // terminator and was cut off there within a few pixels, a dome sliced with a
                    // knife; faded over ~13° it was a broad smudge with grey ghosts of cloud in it.
                    // The last degree or two: what light is left has crossed the most air, and is warm.
                    let warm = EarthTexture.mix(SIMD3<Float>(1.3, 0.92, 0.62), SIMD3<Float>(repeating: 1),
                                                EarthTexture.smooth(0.0, 0.04, mu0))
                    let lit = rho * twilight(mu0) + rhoCloud * twilight(mu0, cloudTop: surfaceHeight(t, z))
                    let value = simd_min(lit * warm / m0, SIMD3(repeating: 60))
                    op[o] = Float16(value.x); op[o + 1] = Float16(value.y); op[o + 2] = Float16(value.z)
                }
            }
        }
        return out
    }

    /// The colour of the disc as a whole: the Lambert albedo a uniform sphere would need to send
    /// the same light towards the viewer (the drawn radiance factor summed over the visible disc,
    /// over the sum of μ0 there). What the earthlight's colour and strength follow at night: a
    /// mostly oceanic, Rayleigh-blue disc with white weather.
    static func meanAlbedo(_ values: [Float16], width: Int, view: View) -> SIMD3<Float> {
        let w = width, h = width / 2
        let sun = simd_normalize(view.sun), C = simd_normalize(view.toward)
        var sum = SIMD3<Double>(repeating: 0), norm: Double = 0
        let step = max(1, w / 512)
        for j in stride(from: 0, to: h, by: step) {
            let g0 = View.texel(0, j, width: w)
            let area = Double(cos(g0.lat * .pi / 180))
            for i in stride(from: 0, to: w, by: step) {
                let g = View.texel(i, j, width: w)
                let N = view.normal(latitude: g.lat, longitude: g.lon)
                let muV = simd_dot(N, -C), mu0 = simd_dot(N, sun)
                guard muV > 0, mu0 > 0 else { continue }
                let k = (j * w + i) * 4
                let rho = SIMD3<Double>(Double(values[k]), Double(values[k + 1]), Double(values[k + 2])) * Double(mu0)
                sum += rho * Double(muV) * area
                norm += Double(mu0) * Double(muV) * area
            }
        }
        guard norm > 0 else { return SIMD3(0.3, 0.33, 0.4) }
        let m = sum / norm
        return SIMD3(Float(m.x), Float(m.y), Float(m.z))
    }

    /// The disc as it will be drawn (ρ / μ0 × max(μ0, 0), tone-mapped), equirectangular, for debugging.
    static func preview(_ values: [Float16], width: Int, view: View, scale: Float = 3) -> TextureAsset {
        let w = width, h = width / 2
        let sun = simd_normalize(view.sun)
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for j in 0..<h {
            for i in 0..<w {
                let g = View.texel(i, j, width: w)
                let N = view.normal(latitude: g.lat, longitude: g.lon)
                let mu0 = max(simd_dot(N, sun), 0)
                for c in 0..<3 {
                    let v = Float(values[(j * w + i) * 4 + c]) * mu0 * scale
                    let mapped = v / (1 + v)
                    px[(j * w + i) * 4 + c] = EarthTexture.srgb[Int(min(max(mapped, 0), 1) * 4095 + 0.5)]
                }
            }
        }
        return TextureAsset(name: "Earth preview", width: w, height: h, pixels: px)
    }
}
