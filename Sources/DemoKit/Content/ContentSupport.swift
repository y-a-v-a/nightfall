import Foundation
import Nightfall

/// The running app's name (`DemoApp.name`, set by `run()`): prefixes error
/// messages and content log lines.
var demoAppName = ProcessInfo.processInfo.processName

/// Set by `--set freeze=1`: providers hold their animation at time 0, so any
/// flicker left in a still camera comes from the renderer.
package var contentAnimationFrozen = false

/// Something built by a generator that animates every frame.
package protocol ContentRuntime: AnyObject {
    func update(scene: Scene, time: Double)
}

/// Writes "App: message" to stderr (generation timings and notes; stdout is kept for the harness).
package func contentLog(_ message: String) {
    FileHandle.standardError.write((demoAppName + ": " + message + "\n").data(using: .utf8)!)
}

/// Times a block and logs it.
package func timed<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
    let t0 = Date()
    let r = try body()
    contentLog(String(format: "%@ %.2f s", label, Date().timeIntervalSince(t0)))
    return r
}
