import AVFoundation
import CoreVideo
import Foundation
import Nightfall

// Video mode: renders the flythrough path off-screen and encodes it.
//
//   App --video fly.mov [--fps 60] [--seconds 42] [--width 1920 --height 1080]
//       [--preset film] [--warmup 60] [--camera name] [--set ...]
//
// .mov or .mp4 by extension, HEVC. Every frame is rendered, at a fixed time
// step of 1/fps, so the film is smooth however long a frame takes: it is not
// a screen recording. One loop of the path by default, so the film loops.

/// Encodes 8-bit sRGB frames to an HEVC film.
final class VideoWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let fps: Int32
    private var frame: Int64 = 0

    init(url: URL, width: Int, height: Int, fps: Int) throws {
        guard width % 2 == 0, height % 2 == 0 else { throw NightfallError.unsupported("video needs an even width and height") }
        let type: AVFileType
        switch url.pathExtension.lowercased() {
        case "mov": type = .mov
        case "mp4", "m4v": type = .mp4
        default: throw NightfallError.unsupported("video file extension '\(url.pathExtension)' (use .mov or .mp4)")
        }
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: type)
        // About 0.2 bits per pixel: night footage with film grain needs a generous rate.
        let bitRate = Int(Double(width * height * fps) * 0.2)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw NightfallError.unsupported("HEVC at \(width)x\(height)") }
        writer.add(input)
        self.fps = Int32(fps)
        guard writer.startWriting() else { throw NightfallError.io("video: \(String(describing: writer.error))") }
        writer.startSession(atSourceTime: .zero)
    }

    /// Appends one frame (RGBA, rows top to bottom).
    func append(_ image: ImageExport.Image) throws {
        while !input.isReadyForMoreMediaData {
            if writer.status != .writing { throw NightfallError.io("video: \(String(describing: writer.error))") }
            usleep(1000)
        }
        guard let pool = adaptor.pixelBufferPool else { throw NightfallError.io("video: no pixel buffer pool") }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { throw NightfallError.io("video: no pixel buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let w = image.width
        image.pixels.withUnsafeBufferPointer { src in
            for y in 0..<image.height {
                var s = src.baseAddress! + y * w * 4
                var d = base + y * rowBytes
                for _ in 0..<w {
                    d[0] = s[2]; d[1] = s[1]; d[2] = s[0]; d[3] = 255
                    s += 4; d += 4
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: frame, timescale: fps)) else {
            throw NightfallError.io("video: \(String(describing: writer.error))")
        }
        frame += 1
    }

    func finish() throws {
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: frame, timescale: fps))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw NightfallError.io("video: \(String(describing: writer.error))") }
    }
}

extension Shell {
    func runVideo() {
        let o = options
        guard let out = o.video else { return }
        do {
            let context = try DevSwitches.makeContext()
            let scene = try provider.makeScene()
            var settings = renderSettings(camera: o.camera, preset: o.preset ?? .film, context: context)
            // Every frame of a film is rendered at the same scale.
            settings.dynamicResolution.enabled = false
            var cam = camera(named: o.camera)
            applyPostOptions(o.post, settings: &settings, camera: &cam)
            let renderer = try Renderer(context: context, settings: settings, diagnostics: DevSwitches.diagnostics)
            renderer.debugView = o.view
            let step = 1.0 / Double(o.fps)
            renderer.fixedTimeStep = step
            let target = try ImageExport.makeTarget(context: context, width: o.width, height: o.height)
            try renderer.prepare(scene: scene)
            let path = try flythrough(start: cam)
            let frames = max(1, Int(((o.seconds ?? path.duration) * Double(o.fps)).rounded()))
            let url = URL(fileURLWithPath: out)
            let video = try VideoWriter(url: url, width: o.width, height: o.height, fps: o.fps)

            // The histories and the exposure settle on the first frame's view before the film starts.
            // Scene time runs through the warm-up, so nothing jumps at the first frame.
            for i in 0..<o.warmup {
                provider.update(scene: scene, time: Double(i) * step)
                try renderer.render(scene: scene, camera: path.camera(at: 0), to: target)
            }
            let started = Date()
            for i in 0..<frames {
                provider.update(scene: scene, time: Double(o.warmup + i) * step)
                try renderer.render(scene: scene, camera: path.camera(at: Double(i) * step), to: target)
                try video.append(try ImageExport.read(target, context: context))
                if (i + 1) % (o.fps * 2) == 0 || i + 1 == frames {
                    let elapsed = Date().timeIntervalSince(started)
                    print(String(format: "  %d/%d frames, %.0f s, %.0f s to go", i + 1, frames, elapsed,
                                 elapsed / Double(i + 1) * Double(frames - i - 1)))
                    fflush(stdout)
                }
            }
            renderer.waitUntilIdle()
            try video.finish()
            print(String(format: "Wrote %@ (%dx%d, %d frames at %d fps, %.1f s of film, rendered in %.0f s)",
                         url.path, o.width, o.height, frames, o.fps, Double(frames) * step, Date().timeIntervalSince(started)))
        } catch {
            fail("\(error)")
        }
    }
}
