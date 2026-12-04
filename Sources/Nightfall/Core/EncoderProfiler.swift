import Foundation
import Metal

/// GPU time per encoder (`RenderDiagnostics.encoderTiming`): every encoder
/// made through `FrameContext` gets timestamp samples at its stage boundaries,
/// so a pass's time splits into its dispatches and draws (each
/// `ComputeKernel.dispatch` is its own encoder). Encoders can overlap on the
/// GPU, so the entries do not add up to the frame time exactly; they show
/// where the time goes. Read the result from `Renderer.encoderTimings`.
public final class EncoderTimings: @unchecked Sendable {
    public struct Entry: Sendable {
        /// "Pass.label" as the encoder was labelled.
        public var name: String
        /// Average GPU time per frame (ms) over the frames measured.
        public var milliseconds: Double
    }

    private let lock = NSLock()
    private var sums: [String: Double] = [:]
    private var order: [String] = []
    private var frames = 0

    public init() {}

    /// Entries in first-seen order, averaged over every frame since `reset`.
    public var entries: [Entry] {
        lock.lock(); defer { lock.unlock() }
        let n = Double(max(frames, 1))
        return order.map { Entry(name: $0, milliseconds: (sums[$0] ?? 0) / n) }
    }

    public var framesMeasured: Int { lock.lock(); defer { lock.unlock() }; return frames }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        sums.removeAll(); order.removeAll(); frames = 0
    }

    func record(_ samples: [(String, Double)]) {
        lock.lock(); defer { lock.unlock() }
        for (name, ms) in samples {
            if sums[name] == nil { order.append(name) }
            sums[name, default: 0] += ms
        }
        frames += 1
    }

    /// One line per encoder, largest first, with the pass totals.
    public var table: String {
        let list = entries
        let width = max(30, (list.map(\.name.count).max() ?? 0) + 2)
        var lines: [String] = []
        for e in list.sorted(by: { $0.milliseconds > $1.milliseconds }) where e.milliseconds >= 0.01 {
            lines.append(e.name.padding(toLength: width, withPad: " ", startingAt: 0) + String(format: "%7.3f ms", e.milliseconds))
        }
        return lines.joined(separator: "\n")
    }
}

/// Owns the counter sample buffers (one per frame in flight) and hands out
/// sample indices to encoders.
final class EncoderProfiler {
    static let capacity = 4096   // samples per frame (4 per render encoder, 2 per other)

    private let device: MTLDevice
    private var buffers: [MTLCounterSampleBuffer] = []
    private var labels: [[(String, Int, Int)]] = []   // per slot: (name, first sample, sample count)
    private var cursor = 0
    private var slot = 0
    let sink: EncoderTimings

    init?(device: MTLDevice, sink: EncoderTimings) {
        guard device.supportsCounterSampling(.atStageBoundary),
              let set = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) else { return nil }
        self.device = device
        self.sink = sink
        for i in 0..<NFConstants.framesInFlight {
            let d = MTLCounterSampleBufferDescriptor()
            d.counterSet = set
            d.storageMode = .shared
            d.sampleCount = Self.capacity
            d.label = "EncoderProfiler[\(i)]"
            guard let b = try? device.makeCounterSampleBuffer(descriptor: d) else { return nil }
            buffers.append(b)
            labels.append([])
        }
    }

    func begin(slot: Int) {
        self.slot = slot
        labels[slot].removeAll(keepingCapacity: true)
        cursor = 0
    }

    /// Reserves `count` consecutive samples; nil when the frame's buffer is full.
    private func reserve(_ name: String, _ count: Int) -> Int? {
        guard cursor + count <= Self.capacity else { return nil }
        let first = cursor
        cursor += count
        labels[slot].append((name, first, count))
        return first
    }

    func attach(_ d: MTLComputePassDescriptor, name: String) {
        guard let i = reserve(name, 2) else { return }
        let a = d.sampleBufferAttachments[0]!
        a.sampleBuffer = buffers[slot]
        a.startOfEncoderSampleIndex = i
        a.endOfEncoderSampleIndex = i + 1
    }

    func attach(_ d: MTLRenderPassDescriptor, name: String) {
        guard let i = reserve(name, 4) else { return }
        let a = d.sampleBufferAttachments[0]!
        a.sampleBuffer = buffers[slot]
        a.startOfVertexSampleIndex = i
        a.endOfVertexSampleIndex = i + 1
        a.startOfFragmentSampleIndex = i + 2
        a.endOfFragmentSampleIndex = i + 3
    }

    func attach(_ d: MTLBlitPassDescriptor, name: String) {
        guard let i = reserve(name, 2) else { return }
        let a = d.sampleBufferAttachments[0]!
        a.sampleBuffer = buffers[slot]
        a.startOfEncoderSampleIndex = i
        a.endOfEncoderSampleIndex = i + 1
    }

    func attach(_ d: MTLAccelerationStructurePassDescriptor, name: String) {
        guard let i = reserve(name, 2) else { return }
        let a = d.sampleBufferAttachments[0]!
        a.sampleBuffer = buffers[slot]
        a.startOfEncoderSampleIndex = i
        a.endOfEncoderSampleIndex = i + 1
    }

    /// Resolves this frame's samples when `commandBuffer` (the frame's last) completes.
    func finish(_ commandBuffer: MTLCommandBuffer) {
        let buffer = buffers[slot]
        let list = labels[slot]
        let count = cursor
        guard count > 0 else { return }
        // GPU timestamp ticks to nanoseconds, from two CPU/GPU timestamp pairs.
        let (cpu0, gpu0) = device.sampleTimestamps()
        let device = self.device
        let sink = self.sink
        commandBuffer.addCompletedHandler { _ in
            let (cpu1, gpu1) = device.sampleTimestamps()
            let nsPerTick = gpu1 > gpu0 ? Double(cpu1 - cpu0) / Double(gpu1 - gpu0) : 1
            guard let data = try? buffer.resolveCounterRange(0..<count) else { return }
            let stamps = data.withUnsafeBytes { raw in Array(raw.bindMemory(to: MTLCounterResultTimestamp.self)) }
            var out: [(String, Double)] = []
            out.reserveCapacity(list.count)
            for (name, first, n) in list {
                func span(_ a: Int, _ b: Int) -> Double? {
                    let t0 = stamps[a].timestamp, t1 = stamps[b].timestamp
                    guard t0 != MTLCounterErrorValue, t1 != MTLCounterErrorValue, t0 != 0, t1 > t0 else { return nil }
                    return Double(t1 - t0) * nsPerTick / 1e6
                }
                if n == 4 {
                    // Render encoder: vertex and fragment stages separately (on a
                    // tile-based GPU the vertex stage of one pass overlaps others).
                    out.append((name + " [vs]", span(first, first + 1) ?? 0))
                    out.append((name + " [fs]", span(first + 2, first + 3) ?? 0))
                } else {
                    out.append((name, span(first, first + 1) ?? 0))
                }
            }
            sink.record(out)
        }
    }
}
