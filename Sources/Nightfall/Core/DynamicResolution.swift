import Foundation

/// Chooses the render scale from measured GPU frame times
/// (`RenderSettings.dynamicResolution`). The renderer owns one and feeds it
/// every completed frame; tests can drive it directly.
///
/// How it decides:
/// - Scales come from a fixed ladder: `maxScale`, `maxScale - step`, … down
///   to `minScale`. Render textures are reallocated only when the scale
///   moves to another rung.
/// - Only frames rendered at the current scale count. After a change it waits
///   a few frames (the frames already queued were rendered at the old scale).
/// - Down, quickly: when the mean of the last few frames is over the target,
///   it jumps straight to the rung its cost model says fits in 90 % of the
///   target (at least one rung).
/// - Up, slowly: only after `upDelayFrames` frames at this scale with the
///   mean under 75 % of the target, and only one rung, and only if the cost
///   model says the next rung stays under 85 % of the target. The gap between
///   85 % and 100 % is the hysteresis that stops it from going back and forth.
/// - Cost model: GPU time proportional to the number of pixels (scale²).
///   Part of the frame does not depend on the scale, so this overstates both
///   the saving of going down (it may then step down again) and the cost of
///   going up (it is then cautious). Both errors are on the safe side.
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
    static let downAim: Float = 0.9
    static let upThreshold: Float = 0.75
    static let upAim: Float = 0.85

    private var samples: [Double] = []
    private var framesAtScale = 0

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
    }

    /// Back to the largest scale, forgetting all measurements.
    public func reset() {
        levelIndex = 0
        samples.removeAll()
        framesAtScale = 0
    }

    /// Feeds one completed frame: its GPU time and the render scale it was
    /// rendered at. Returns true when the scale changed.
    @discardableResult
    public func addSample(gpuMilliseconds ms: Double, scale frameScale: Float) -> Bool {
        guard abs(frameScale - scale) < 1e-3, ms.isFinite, ms > 0 else { return false }
        framesAtScale += 1
        guard framesAtScale > Self.settleFrames else { return false }
        samples.append(ms)
        if samples.count > Self.upWindow { samples.removeFirst(samples.count - Self.upWindow) }
        let target = Double(max(settings.targetFrameMilliseconds, 1))

        // Down.
        if samples.count >= Self.downWindow {
            let recent = samples.suffix(Self.downWindow)
            let mean = recent.reduce(0, +) / Double(recent.count)
            if mean > target * Double(Self.downThreshold) && levelIndex < levels.count - 1 {
                // scale² ∝ time: the scale that would take downAim · target.
                let wanted = scale * Float((target * Double(Self.downAim) / mean).squareRoot())
                var i = levelIndex + 1
                while i < levels.count - 1 && levels[i] > wanted + 1e-4 { i += 1 }
                return change(to: i)
            }
        }
        // Up.
        if levelIndex > 0 && framesAtScale >= Self.upDelayFrames && samples.count >= Self.upWindow {
            let mean = samples.reduce(0, +) / Double(samples.count)
            let next = levels[levelIndex - 1]
            let predicted = mean * Double((next / scale) * (next / scale))
            if mean < target * Double(Self.upThreshold) && predicted < target * Double(Self.upAim) {
                return change(to: levelIndex - 1)
            }
        }
        return false
    }

    /// Moves to rung `index` as if the controller had chosen it (tests).
    func force(levelIndex index: Int) {
        _ = change(to: min(max(index, 0), levels.count - 1))
    }

    private func change(to index: Int) -> Bool {
        guard index != levelIndex else { return false }
        levelIndex = index
        samples.removeAll()
        framesAtScale = 0
        return true
    }
}
