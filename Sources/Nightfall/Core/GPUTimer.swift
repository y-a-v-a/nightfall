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
    /// Number of frames averaged.
    public let window: Int

    public init(window: Int = 60) {
        self.window = max(1, window)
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
    }

    func record(frame samples: [(name: String, start: CFTimeInterval, end: CFTimeInterval)]) {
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
        guard previousEnd > lastEnd else { return }
        lastEnd = previousEnd
        frames += 1
        frameHistory.append(total)
        if frameHistory.count > window { frameHistory.removeFirst(frameHistory.count - window) }
        if samples.count > 1 {
            if order != samples.map(\.name) { order = samples.map(\.name); history.removeAll() }
            history.append(entry)
            if history.count > window { history.removeFirst(history.count - window) }
        }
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

    init(count: Int, sink: GPUTimings) {
        samples = Array(repeating: nil, count: count)
        remaining = count
        self.sink = sink
    }

    func attach(_ commandBuffer: MTLCommandBuffer, index: Int, name: String) {
        commandBuffer.addCompletedHandler { [self] cb in
            lock.lock()
            samples[index] = (name, cb.gpuStartTime, cb.gpuEndTime)
            remaining -= 1
            let done = remaining == 0
            let all = done ? samples.compactMap { $0 } : []
            lock.unlock()
            if done { sink.record(frame: all) }
        }
    }
}
