import Foundation
import Metal

/// GPU time per pass, measured from command-buffer GPU start/end times.
///
/// With `RenderSettings.debug.perPassTiming` on, the renderer gives every pass
/// its own command buffer. A buffer is charged from the moment its predecessor
/// finished (or its own start, if later) to its end, so idle gaps and waiting
/// are excluded and the passes add up to the frame's GPU busy time. Without
/// per-pass buffers only the frame total is measured. Values are averages over
/// the last `window` frames. Thread-safe.
public final class GPUTimings: @unchecked Sendable {
    public struct Entry: Sendable {
        public var name: String
        /// Average GPU time over the window (ms).
        public var milliseconds: Double
        /// Most recent sample (ms).
        public var lastMilliseconds: Double
    }

    private let lock = NSLock()
    private var history: [[String: Double]] = []
    private var frameHistory: [Double] = []
    private var order: [String] = []
    private var frames = 0
    private var lastEnd: CFTimeInterval = 0
    private var cpuHistory: [Double] = []
    private var cpuWaitHistory: [Double] = []
    private var _window: Int
    /// Number of frames averaged.
    public var window: Int {
        get { lock.lock(); defer { lock.unlock() }; return _window }
        set { lock.lock(); _window = max(1, newValue); lock.unlock() }
    }

    public init(window: Int = 60) {
        _window = max(1, window)
    }

    /// GPU time of each of the last `window` frames (ms), oldest first.
    public var frameSamples: [Double] { lock.lock(); defer { lock.unlock() }; return frameHistory }

    /// Average CPU time the renderer spent encoding a frame (ms), over the
    /// window: from the start of `render` to the last commit, not counting
    /// the wait for a free frame-in-flight slot.
    public var cpuMilliseconds: Double {
        lock.lock(); defer { lock.unlock() }
        return cpuHistory.isEmpty ? 0 : cpuHistory.reduce(0, +) / Double(cpuHistory.count)
    }

    /// Average time `render` waited for a free frame-in-flight slot (ms). Near
    /// zero when the CPU is the bottleneck; large when the GPU is.
    public var cpuWaitMilliseconds: Double {
        lock.lock(); defer { lock.unlock() }
        return cpuWaitHistory.isEmpty ? 0 : cpuWaitHistory.reduce(0, +) / Double(cpuWaitHistory.count)
    }

    /// CPU encode time of each of the last `window` frames (ms), oldest first.
    public var cpuSamples: [Double] { lock.lock(); defer { lock.unlock() }; return cpuHistory }

    func recordCPU(encode: Double, wait: Double) {
        lock.lock(); defer { lock.unlock() }
        cpuHistory.append(encode)
        cpuWaitHistory.append(wait)
        if cpuHistory.count > _window { cpuHistory.removeFirst(cpuHistory.count - _window) }
        if cpuWaitHistory.count > _window { cpuWaitHistory.removeFirst(cpuWaitHistory.count - _window) }
    }

    /// Average GPU frame time over the window (ms).
    public var frameMilliseconds: Double {
        lock.lock(); defer { lock.unlock() }
        return frameHistory.isEmpty ? 0 : frameHistory.reduce(0, +) / Double(frameHistory.count)
    }

    public var lastFrameMilliseconds: Double { lock.lock(); defer { lock.unlock() }; return frameHistory.last ?? 0 }
    public var framesMeasured: Int { lock.lock(); defer { lock.unlock() }; return frames }

    /// Entries in pass order.
    public var passes: [Entry] {
        lock.lock(); defer { lock.unlock() }
        return order.map { name in
            let samples = history.compactMap { $0[name] }
            let mean = samples.isEmpty ? 0 : samples.reduce(0, +) / Double(samples.count)
            return Entry(name: name, milliseconds: mean, lastMilliseconds: history.last?[name] ?? 0)
        }
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        history.removeAll(); frameHistory.removeAll(); order.removeAll(); frames = 0; lastEnd = 0
        cpuHistory.removeAll(); cpuWaitHistory.removeAll()
    }

    /// Returns the frame's GPU time (ms), or nil if it could not be measured.
    @discardableResult
    func record(frame samples: [(name: String, start: CFTimeInterval, end: CFTimeInterval)]) -> Double? {
        lock.lock(); defer { lock.unlock() }
        // Command buffers run in submission order, but each one's start time
        // includes waiting for its predecessor. Charge every buffer only for
        // the time after the previous one (or the previous frame) finished.
        var previousEnd = lastEnd
        var entry: [String: Double] = [:]
        var total: Double = 0
        for s in samples where s.end > 0 {
            let start = max(s.start, previousEnd)
            let ms = max(0, s.end - start) * 1000
            entry[s.name, default: 0] += ms
            total += ms
            previousEnd = max(previousEnd, s.end)
        }
        guard previousEnd > lastEnd else { return nil }
        lastEnd = previousEnd
        frames += 1
        frameHistory.append(total)
        if frameHistory.count > _window { frameHistory.removeFirst(frameHistory.count - _window) }
        if samples.count > 1 {
            if order != samples.map(\.name) { order = samples.map(\.name); history.removeAll() }
            history.append(entry)
            if history.count > _window { history.removeFirst(history.count - _window) }
        }
        return total
    }

    /// A printable table: one line per pass, then the frame total.
    public var table: String {
        let list = passes
        let total = frameMilliseconds
        var lines: [String] = []
        let width = max(24, (list.map(\.name.count).max() ?? 0) + 2)
        for e in list {
            lines.append(e.name.padding(toLength: width, withPad: " ", startingAt: 0) + String(format: "%7.3f ms", e.milliseconds))
        }
        lines.append(String(repeating: "-", count: width + 10))
        lines.append("GPU frame".padding(toLength: width, withPad: " ", startingAt: 0) + String(format: "%7.3f ms", total))
        return lines.joined(separator: "\n")
    }
}

/// Collects command-buffer times for one frame and hands them to `GPUTimings`
/// when every command buffer has completed.
final class FrameTimingCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [(name: String, start: CFTimeInterval, end: CFTimeInterval)?]
    private var remaining: Int
    private let sink: GPUTimings
    private let onFrame: (@Sendable (Double) -> Void)?

    /// `onFrame` receives the frame's GPU time (ms) once every buffer has completed.
    init(count: Int, sink: GPUTimings, onFrame: (@Sendable (Double) -> Void)? = nil) {
        samples = Array(repeating: nil, count: count)
        remaining = count
        self.sink = sink
        self.onFrame = onFrame
    }

    func attach(_ commandBuffer: MTLCommandBuffer, index: Int, name: String) {
        commandBuffer.addCompletedHandler { [self] cb in
            lock.lock()
            samples[index] = (name, cb.gpuStartTime, cb.gpuEndTime)
            remaining -= 1
            let done = remaining == 0
            let all = done ? samples.compactMap { $0 } : []
            lock.unlock()
            if done, let ms = sink.record(frame: all) { onFrame?(ms) }
        }
    }
}
