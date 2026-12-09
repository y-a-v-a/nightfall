import Nightfall
import QuartzCore
import simd

/// A looping camera path through the scene's named viewpoints: the terrace,
/// across the pool, the glass corner of the living room, then up and out
/// over the city. Positions follow a closed Catmull-Rom spline; the view
/// direction turns smoothly from one viewpoint's to the next. The optics and
/// exposure stay those of the camera the window started with.
struct Flythrough {
    static let stops = ["terrace", "pool", "shulman", "interior", "house", "aerial"]
    static let secondsPerStop = 7.0

    let keys: [Camera]
    let start: Camera
    let startTime = CACurrentMediaTime()

    init(provider: SceneProvider, start: Camera) throws {
        let found = Self.stops.compactMap { provider.cameras[$0] }
        guard found.count >= 2 else { throw FlythroughError.notEnoughViewpoints }
        keys = found
        self.start = start
    }

    enum FlythroughError: Error { case notEnoughViewpoints }

    var duration: Double { Double(keys.count) * Self.secondsPerStop }

    func camera(at time: Double) -> Camera { Self.camera(keys: keys, start: start, at: time) }

    static func camera(keys: [Camera], start: Camera, at time: Double) -> Camera {
        let n = keys.count
        let duration = Double(n) * secondsPerStop
        let t = (time.truncatingRemainder(dividingBy: duration)) / secondsPerStop
        let i = Int(t) % n
        let f = Float(t - floor(t))
        func key(_ k: Int) -> Camera { keys[((k % n) + n) % n] }
        // Position: Catmull-Rom through the neighbouring stops.
        let p0 = key(i - 1).position, p1 = key(i).position, p2 = key(i + 1).position, p3 = key(i + 2).position
        let f2 = f * f, f3 = f2 * f
        var pos = 2 * p1 + (p2 - p0) * f
        pos += (2 * p0 - 5 * p1 + 4 * p2 - p3) * f2
        pos += (3 * p1 - p0 - 3 * p2 + p3) * f3
        pos *= 0.5
        // Never lower than the lower of the two stops. The spline overshoots where the path
        // comes down steeply: from the aerial view over the terrace it dipped under the pool's
        // water on its way to the low pool camera.
        pos.y = max(pos.y, min(p1.y, p2.y))
        // Direction: ease from this stop's view to the next one's.
        let e = f * f * (3 - 2 * f)
        let a = key(i).yawPitch, b = key(i + 1).yawPitch
        var dyaw = (b.yaw - a.yaw).truncatingRemainder(dividingBy: 2 * .pi)
        if dyaw > .pi { dyaw -= 2 * .pi }
        if dyaw < -.pi { dyaw += 2 * .pi }
        var c = start
        c.position = pos
        c.setYawPitch(yaw: a.yaw + dyaw * e, pitch: a.pitch + (b.pitch - a.pitch) * e)
        return c
    }
}
