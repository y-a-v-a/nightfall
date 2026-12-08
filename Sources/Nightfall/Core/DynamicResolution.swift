import Foundation

/// Chooses the render scale from measured GPU frame times
/// (`RenderSettings.dynamicResolution`). The renderer owns one and feeds it
/// every completed frame; tests can drive it directly.
///
/// How it decides:
/// - Scales come from a fixed ladder: `maxScale`, `maxScale - step`, … down
///   to `minScale`. A step moves the region rendered into inside textures
///   allocated once for `maxScale`, so steps are cheap and can be small.
/// - Only frames rendered at the current scale count. After a change it waits
///   a few frames (the frames already queued were rendered at the old scale).
/// - Down, quickly: when the mean of the last few frames is over the target,
///   it jumps straight to the largest rung its cost model says fits in 95 %
///   of the target (at least one rung).
/// - Up, slowly: only after `upDelayFrames` frames at this scale, one rung at
///   a time, and only if the cost model says the next rung stays under 95 %
///   of the target. The gap between 95 % and 100 % is the hysteresis that
///   stops it from going back and forth.
/// - Both decisions look at the same statistic: the mean of `downWindow`
///   frames. Going down needs one such mean over the target; going up uses the
///   largest such mean of the last `upWindow` frames. (Up used to look at the
///   30-frame mean, which dilutes a periodic hitch that the 8-frame means see,
///   so it went up into a rung the down rule then left again.)
/// - Memory per rung: a rung left because it measured over the target is not
///   stepped up into again for a back-off of `backOffFrames`, doubled each time
///   it happens again (up to `maxBackOffDoublings`), so a load that the cost
///   model cannot fit (a step at some resolution) does not make it cycle. A
///   rung held for `upDelayFrames` without going down is forgiven. Going down,
///   a rung measured recently under the target is predicted at no more than
///   that measurement.
/// - Cost model: a fixed part plus a part proportional to the number of
///   pixels (scale²). Much of a frame does not depend on the scale (shadow
///   maps, output-size post-processing, the city lights), so assuming time ∝
///   scale² overstates the cost of going up and the controller would stay low
///   even with room to spare. The two parts are fitted from the mean times at
///   the current rung and the last other rung measured (if recent and
///   consistent); otherwise it falls back to time ∝ scale², which errs on the
///   safe side.
public final class DynamicResolutionController {
    public private(set) var settings: RenderSettings.DynamicResolution
    /// The rungs, largest first.
    public private(set) var levels: [Float] = []
    public private(set) var levelIndex = 0
    public var scale: Float { levels[levelIndex] }

    /// Frames to ignore after a change.
    public static let settleFrames = 4
    /// Frames averaged for the decision to go down.
    public static let downWindow = 8
    /// Frames at one scale before it may go up, and frames averaged for that.
    public static let upDelayFrames = 45
    public static let upWindow = 30
    static let downThreshold: Float = 1.0
    static let downAim: Float = 0.95
    static let upAim: Float = 0.95
    /// Accepted frames after which another rung's measurement is too old to fit the model with.
    static let modelMemory = 600
    /// Accepted frames a rung that measured over the target is not stepped up into, the first time.
    public static let backOffFrames = 300
    static let maxBackOffDoublings = 4
    /// Largest share of the frame the fitted fixed part may claim.
    static let maxFixedShare = 0.85

    private var samples: [Double] = []
    private var framesAtScale = 0
    /// Accepted frames so far (the clock for `lastOther`).
    private var clock = 0
    /// The last measured mean at another rung: its scale, mean and when.
    private var lastOther: (scale: Float, ms: Double, at: Int)?

    /// What the controller remembers about one rung.
    struct RungMemory {
        /// Last decision statistic measured there, and when (clock).
        var measured: (ms: Double, at: Int)?
        /// Times in a row it was left for being over the target.
        var strikes = 0
        /// Clock before which it is not stepped up into.
        var blockedUntil = 0
    }
    private(set) var memory: [RungMemory] = []

    public init(settings: RenderSettings.DynamicResolution) {
        self.settings = settings
        configure(settings)
    }

    /// The ladder for these settings (largest first).
    public static func levels(for s: RenderSettings.DynamicResolution) -> [Float] {
        let hi = min(max(s.maxScale, 0.25), 1)
        let lo = min(max(s.minScale, 0.25), hi)
        let step = max(s.step, 0.01)
        var out: [Float] = [hi]
        var x = hi - step
        while x > lo + 1e-4 {
            out.append(x)
            x -= step
        }
        if lo < hi - 1e-4 { out.append(lo) }
        return out
    }

    /// Applies new settings. Keeps the current scale if it is still a rung
    /// (nearest rung otherwise); `reset` starts again from the largest.
    public func configure(_ s: RenderSettings.DynamicResolution) {
        let old = levels.isEmpty ? nil : scale
        settings = s
        levels = Self.levels(for: s)
        if let old {
            levelIndex = levels.indices.min { abs(levels[$0] - old) < abs(levels[$1] - old) } ?? 0
        } else {
            levelIndex = 0
        }
        samples.removeAll()
        framesAtScale = 0
        lastOther = nil
        memory = Array(repeating: RungMemory(), count: levels.count)
    }

    /// Back to the largest scale, forgetting all measurements.
    public func reset() {
        levelIndex = 0
        samples.removeAll()
        framesAtScale = 0
        lastOther = nil
        memory = Array(repeating: RungMemory(), count: levels.count)
    }

    /// True while rung `index` is in its back-off after measuring over the target.
    func isBlocked(_ index: Int) -> Bool { memory[index].blockedUntil > clock }

    /// The largest mean of `downWindow` consecutive samples (what the down rule reacts to).
    private func worstWindowMean() -> Double {
        let n = Self.downWindow
        guard samples.count >= n else { return samples.reduce(0, +) / Double(max(samples.count, 1)) }
        var sum = samples[0..<n].reduce(0, +)
        var worst = sum
        for i in n..<samples.count {
            sum += samples[i] - samples[i - n]
            worst = max(worst, sum)
        }
        return worst / Double(n)
    }

    /// Prediction used going down: the model, but no more than a recent measurement at that rung
    /// when that measurement was under the target.
    private func predictDown(_ index: Int, from mean: Double, target: Double) -> Double {
        let model = predict(levels[index], from: mean)
        if let m = memory[index].measured, clock - m.at <= Self.modelMemory, m.ms <= target {
            return min(model, m.ms)
        }
        return model
    }

    /// Share of `mean` (the time at the current scale) that does not depend on
    /// the scale, fitted from the last other rung measured; 0 without one.
    func fixedShare(mean: Double) -> Double {
        guard let o = lastOther, clock - o.at <= Self.modelMemory, mean > 0 else { return 0 }
        let s2 = Double(scale * scale), o2 = Double(o.scale * o.scale)
        guard abs(s2 - o2) > 1e-6 else { return 0 }
        let perPixel = (mean - o.ms) / (s2 - o2)          // time per unit of scale²
        guard perPixel > 0 else { return 0 }              // inconsistent (the load changed): no model
        let fixed = mean - perPixel * s2
        return min(max(fixed / mean, 0), Self.maxFixedShare)
    }

    /// Predicted time at `other` from `mean` measured at the current scale.
    func predict(_ other: Float, from mean: Double) -> Double {
        let f = fixedShare(mean: mean)
        return mean * (f + (1 - f) * Double((other * other) / (scale * scale)))
    }

    /// Feeds one completed frame: its GPU time and the render scale it was
    /// rendered at. Returns true when the scale changed.
    @discardableResult
    public func addSample(gpuMilliseconds ms: Double, scale frameScale: Float) -> Bool {
        guard abs(frameScale - scale) < 1e-3, ms.isFinite, ms > 0 else { return false }
        framesAtScale += 1
        guard framesAtScale > Self.settleFrames else { return false }
        clock += 1
        samples.append(ms)
        if samples.count > Self.upWindow { samples.removeFirst(samples.count - Self.upWindow) }
        let target = Double(max(settings.targetFrameMilliseconds, 1))

        // Down.
        if samples.count >= Self.downWindow {
            let recent = samples.suffix(Self.downWindow)
            let mean = recent.reduce(0, +) / Double(recent.count)
            if mean > target * Double(Self.downThreshold) && levelIndex < levels.count - 1 {
                // Remember that this rung is over the target: back off from it, longer each time.
                var m = memory[levelIndex]
                m.measured = (mean, clock)
                m.blockedUntil = clock + (Self.backOffFrames << min(m.strikes, Self.maxBackOffDoublings))
                m.strikes += 1
                memory[levelIndex] = m
                // The largest rung predicted to take at most downAim · target.
                var i = levelIndex + 1
                while i < levels.count - 1 && predictDown(i, from: mean, target: target) > target * Double(Self.downAim) { i += 1 }
                return change(to: i, mean: mean)
            }
        }
        // Held long enough without going down: this rung fits (forgive its strikes).
        if framesAtScale >= Self.upDelayFrames { memory[levelIndex].strikes = 0 }
        // Up: judged by the worst down-window mean, so the rung above is not one the down rule would leave.
        if levelIndex > 0 && framesAtScale >= Self.upDelayFrames && samples.count >= Self.upWindow {
            let worst = worstWindowMean()
            memory[levelIndex].measured = (worst, clock)
            if !isBlocked(levelIndex - 1) && predict(levels[levelIndex - 1], from: worst) < target * Double(Self.upAim) {
                return change(to: levelIndex - 1, mean: worst)
            }
        }
        return false
    }

    /// Moves to rung `index` as if the controller had chosen it (tests).
    func force(levelIndex index: Int) {
        _ = change(to: min(max(index, 0), levels.count - 1), mean: nil)
    }

    /// `mean`: the mean time measured at the rung being left (kept for the model).
    private func change(to index: Int, mean: Double?) -> Bool {
        guard index != levelIndex else { return false }
        if let mean { lastOther = (scale, mean, clock) }
        levelIndex = index
        samples.removeAll()
        framesAtScale = 0
        return true
    }
}
