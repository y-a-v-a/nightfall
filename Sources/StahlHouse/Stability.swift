import Foundation
import Nightfall
import simd

// Temporal stability measurement: renders a run of frames headless, reads
// every one of the last N back, and maps how much each pixel changes from
// frame to frame. Scripts/stability.sh drives it.
//
//   StahlHouse --headless --frames 96 --stability 32 --stability-out dir
//              [--crop name=x,y,w,h ...] [--stability-dump] [--preset high] [--motion ...] [--fly-at ...]
//
// The last `--stability` frames of `--frames` are analysed (the rest settle
// the temporal filters). All numbers are in 8-bit sRGB levels of luma
// (0.2126 R + 0.7152 G + 0.0722 B of the encoded values), which is what a
// viewer sees:
//
//   flicker  mean over the frames of |Y(t) - 2 Y(t-1) + Y(t-2)| / 2, the second
//            difference in time. A smooth change (a slow camera move, a slow
//            fade) has almost none; flicker, crawl, popping and boiling have
//            a lot. This is the one to watch, still or moving.
//   diff     mean |Y(t) - Y(t-1)|. Includes honest change from motion.
//   stddev   standard deviation over the frames. Only meaningful still.
//
// When the camera only turns (--dolly 0,yaw), the earlier frames are warped
// to the current view before the differences are taken, so the image's
// honest motion cancels. Bilinear resampling still softens sharp points a
// little, which leaves a small floor under moving city lights.
//
// Written to the output folder: last.png (the last frame), flicker.png and
// stddev.png (heat maps over a dimmed copy of the picture: 1 level is dark
// red, 4 levels yellow, 8 and more white), frames/NNN.png with
// --stability-dump, and stats.tsv (one row per crop, plus "all").
// Use --set grain=0 and --set freeze=1 so only the renderer's flicker is left.

struct StabilityCrop {
    var name: String
    var x: Int, y: Int, w: Int, h: Int
}

func parseCrop(_ s: String) -> StabilityCrop {
    let parts = s.split(separator: "=", maxSplits: 1)
    let nums = parts.count == 2 ? parts[1].split(separator: ",").compactMap { Int($0) } : []
    guard parts.count == 2, nums.count == 4, nums[2] > 0, nums[3] > 0 else { fail("--crop expects name=x,y,w,h") }
    return StabilityCrop(name: String(parts[0]), x: nums[0], y: nums[1], w: nums[2], h: nums[3])
}

/// Per-pixel accumulators over a run of frames.
final class StabilityAccumulator {
    let width: Int, height: Int
    private(set) var frames = 0
    private var sum: [Float], sumSq: [Float], diff: [Float], flicker: [Float]
    private var prev1: [Float] = [], prev2: [Float] = []
    private var diffCount = 0, flickerCount = 0

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        let n = width * height
        sum = [Float](repeating: 0, count: n)
        sumSq = sum; diff = sum; flicker = sum
    }

    static func luma(_ image: ImageExport.Image) -> [Float] {
        var y = [Float](repeating: 0, count: image.width * image.height)
        image.pixels.withUnsafeBufferPointer { p in
            for i in 0..<y.count {
                y[i] = 0.2126 * Float(p[4 * i]) + 0.7152 * Float(p[4 * i + 1]) + 0.0722 * Float(p[4 * i + 2])
            }
        }
        return y
    }

    /// Adds a frame. With `camera` given, the earlier frames are first warped to this frame's view
    /// when the camera only turned (same position): a turn moves every pixel by a known amount
    /// whatever its depth, so honest motion cancels and only flicker and crawl are left.
    func add(_ image: ImageExport.Image, camera: Camera? = nil) {
        precondition(image.width == width && image.height == height)
        let y = Self.luma(image)
        // The earlier frames as this frame's camera would see them (unchanged when not warped).
        var p1 = prev1, p2 = prev2
        if let c = camera {
            if let c1 = prevCamera1, simd_distance(c1.position, c.position) < 1e-5, !p1.isEmpty {
                p1 = warp(p1, from: c1, to: c)
            }
            if let c2 = prevCamera2, simd_distance(c2.position, c.position) < 1e-5, !p2.isEmpty {
                p2 = warp(p2, from: c2, to: c)
            }
        }
        for i in 0..<y.count {
            sum[i] += y[i]
            sumSq[i] += y[i] * y[i]
        }
        // Pixels a warp could not fill (NaN) count as no change.
        if !p1.isEmpty {
            for i in 0..<y.count where !p1[i].isNaN { diff[i] += abs(y[i] - p1[i]) }
            diffCount += 1
        }
        if !p2.isEmpty {
            for i in 0..<y.count where !p1[i].isNaN && !p2[i].isNaN {
                flicker[i] += 0.5 * abs(y[i] - 2 * p1[i] + p2[i])
            }
            flickerCount += 1
        }
        // Keep the frames as rendered, with their cameras.
        prev2 = prev1
        prev1 = y
        prevCamera2 = prevCamera1
        prevCamera1 = camera
        frames += 1
    }

    private var prevCamera1: Camera?, prevCamera2: Camera?

    /// `values` as seen from camera `from`, resampled (bilinear) into the view of camera `to`,
    /// which stands at the same place. Pixels that were outside the old view keep this frame's
    /// reading of zero change: they get NaN and are skipped.
    private func warp(_ values: [Float], from: Camera, to: Camera) -> [Float] {
        let aspect = Float(width) / Float(height)
        let tanY = tan(0.5 * to.verticalFOV(aspect: aspect)), tanX = tanY * aspect
        let tanYf = tan(0.5 * from.verticalFOV(aspect: aspect)), tanXf = tanYf * aspect
        let m = simd_float3x3(from.orientation.inverse * to.orientation)
        var out = [Float](repeating: .nan, count: values.count)
        values.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for py in 0..<height {
                    let ny = 1 - 2 * (Float(py) + 0.5) / Float(height)
                    for px in 0..<width {
                        let nx = 2 * (Float(px) + 0.5) / Float(width) - 1
                        let v = m * SIMD3(nx * tanX, ny * tanY, -1)
                        guard v.z < 0 else { continue }
                        let sx = (v.x / -v.z / tanXf * 0.5 + 0.5) * Float(width) - 0.5
                        let sy = (0.5 - v.y / -v.z / tanYf * 0.5) * Float(height) - 0.5
                        guard sx >= 0, sy >= 0, sx <= Float(width - 1), sy <= Float(height - 1) else { continue }
                        let x0 = min(Int(sx), width - 2), y0 = min(Int(sy), height - 2)
                        let fx = sx - Float(x0), fy = sy - Float(y0)
                        let i = y0 * width + x0
                        let top = src[i] + (src[i + 1] - src[i]) * fx
                        let bottom = src[i + width] + (src[i + width + 1] - src[i + width]) * fx
                        dst[py * width + px] = top + (bottom - top) * fy
                    }
                }
            }
        }
        return out
    }

    var flickerMap: [Float] { flicker.map { $0 / Float(max(flickerCount, 1)) } }
    var diffMap: [Float] { diff.map { $0 / Float(max(diffCount, 1)) } }
    var stddevMap: [Float] {
        let n = Float(max(frames, 1))
        return (0..<sum.count).map { i in
            let m = sum[i] / n
            return max(0, sumSq[i] / n - m * m).squareRoot()
        }
    }
}

struct StabilityStats {
    var mean: Float
    var p99: Float
    /// Share of pixels whose value is over 2 levels.
    var over2: Float
}

func stabilityStats(_ map: [Float], width: Int, crop: StabilityCrop?) -> StabilityStats {
    var values: [Float] = []
    if let c = crop {
        let height = map.count / width
        let x0 = max(0, c.x), y0 = max(0, c.y), x1 = min(width, c.x + c.w), y1 = min(height, c.y + c.h)
        guard x1 > x0, y1 > y0 else { return StabilityStats(mean: 0, p99: 0, over2: 0) }
        values.reserveCapacity((x1 - x0) * (y1 - y0))
        for y in y0..<y1 { for x in x0..<x1 { values.append(map[y * width + x]) } }
    } else {
        values = map
    }
    guard !values.isEmpty else { return StabilityStats(mean: 0, p99: 0, over2: 0) }
    let mean = values.reduce(0, +) / Float(values.count)
    let over2 = Float(values.filter { $0 > 2 }.count) / Float(values.count)
    values.sort()
    let p99 = values[min(values.count - 1, Int(Float(values.count - 1) * 0.99))]
    return StabilityStats(mean: mean, p99: p99, over2: over2)
}

/// A heat map over a dimmed grey copy of `base`: 1 level dark red, 4 yellow, 8+ white.
func stabilityHeatMap(_ map: [Float], base: ImageExport.Image) -> ImageExport.Image {
    var out = base
    let y = StabilityAccumulator.luma(base)
    for i in 0..<map.count {
        let v = map[i]
        let t = min(max(v / 8, 0), 1)
        // Ramp: black -> red (0.25) -> yellow (0.5) -> white (1).
        let r = min(1, t * 4), g = min(1, max(0, (t - 0.25) * 4)), b = min(1, max(0, (t - 0.5) * 2))
        let grey = 0.25 * y[i] / 255
        out.pixels[4 * i] = UInt8(min(255, (grey + r * (1 - grey)) * 255))
        out.pixels[4 * i + 1] = UInt8(min(255, (grey + g * (1 - grey)) * 255))
        out.pixels[4 * i + 2] = UInt8(min(255, (grey + b * (1 - grey)) * 255))
        out.pixels[4 * i + 3] = 255
    }
    return out
}

/// Writes the maps and prints one line per crop. Returns the TSV text.
func writeStabilityReport(_ acc: StabilityAccumulator, last: ImageExport.Image, crops: [StabilityCrop],
                          to dir: URL) throws -> String {
    let flicker = acc.flickerMap, diff = acc.diffMap, stddev = acc.stddevMap
    try ImageExport.writePNG(last, to: dir.appendingPathComponent("last.png"))
    try ImageExport.writePNG(stabilityHeatMap(flicker, base: last), to: dir.appendingPathComponent("flicker.png"))
    try ImageExport.writePNG(stabilityHeatMap(stddev, base: last), to: dir.appendingPathComponent("stddev.png"))
    var lines = ["crop\tflicker_mean\tflicker_p99\tflicker_over2\tdiff_mean\tstddev_mean\tstddev_p99"]
    print("crop           flicker mean   p99  >2 lv    diff mean  stddev mean   p99")
    for crop in [nil] + crops.map(Optional.some) {
        let f = stabilityStats(flicker, width: acc.width, crop: crop)
        let d = stabilityStats(diff, width: acc.width, crop: crop)
        let s = stabilityStats(stddev, width: acc.width, crop: crop)
        let name = crop?.name ?? "all"
        lines.append(String(format: "%@\t%.3f\t%.3f\t%.4f\t%.3f\t%.3f\t%.3f", name as NSString, f.mean, f.p99, f.over2,
                            d.mean, s.mean, s.p99))
        print(pad(name, 14) + String(format: " %8.3f %8.2f %6.2f%%  %8.3f  %8.3f %8.2f", f.mean, f.p99, 100 * f.over2,
                                     d.mean, s.mean, s.p99))
    }
    let tsv = lines.joined(separator: "\n") + "\n"
    try tsv.write(to: dir.appendingPathComponent("stats.tsv"), atomically: true, encoding: .utf8)
    return tsv
}
