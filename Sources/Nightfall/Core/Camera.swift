import Foundation
import simd

/// A physical camera. Lengths of the lens and sensor are in millimetres,
/// distances in metres, shutter in seconds.
///
/// The view looks down the camera's local -Z axis with +Y up. The horizontal
/// field of view comes from the sensor width when the image is wider than the
/// sensor's aspect ratio would suggest (and vice versa): the sensor is fitted
/// to the image ("fill").
public struct Camera: Equatable, Sendable {
    public var position: SIMD3<Float>
    public var orientation: simd_quatf

    /// Focal length (mm).
    public var focalLength: Float = 24
    /// Sensor size (mm). Default is full frame.
    public var sensorSize: SIMD2<Float> = SIMD2(36, 24)
    /// f-number.
    public var aperture: Float = 2.0
    /// Focus distance (m).
    public var focusDistance: Float = 10
    /// Shutter time (s).
    public var shutter: Float = 1.0 / 30.0
    /// Sensor sensitivity (ISO).
    public var iso: Float = 1600
    /// Exposure compensation in stops (positive = brighter).
    public var exposureCompensation: Float = 0
    /// Near clip plane (m). The far plane is at infinity.
    public var nearPlane: Float = 0.05

    public init(position: SIMD3<Float> = .zero, orientation: simd_quatf = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))) {
        self.position = position
        self.orientation = orientation
    }

    /// A camera at `eye` looking at `target`.
    public static func lookingAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float> = SIMD3(0, 1, 0)) -> Camera {
        var camera = Camera(position: eye)
        camera.look(at: target, up: up)
        return camera
    }

    public mutating func look(at target: SIMD3<Float>, up: SIMD3<Float> = SIMD3(0, 1, 0)) {
        let view = Projection.lookAt(eye: position, target: target, up: up)
        orientation = simd_quatf(view.upperLeft3x3.transpose)
    }

    /// Orientation from yaw (about +Y, radians, 0 looks down -Z) and pitch (radians, positive looks up).
    public mutating func setYawPitch(yaw: Float, pitch: Float) {
        orientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
    }

    /// Yaw and pitch of the current orientation (inverse of `setYawPitch`).
    public var yawPitch: (yaw: Float, pitch: Float) {
        let f = forward
        return (atan2(-f.x, -f.z), asin(simd_clamp(f.y, -1, 1)))
    }

    public var forward: SIMD3<Float> { orientation.act(SIMD3(0, 0, -1)) }
    public var right: SIMD3<Float> { orientation.act(SIMD3(1, 0, 0)) }
    public var up: SIMD3<Float> { orientation.act(SIMD3(0, 1, 0)) }

    /// Camera-to-world transform.
    public var worldMatrix: simd_float4x4 {
        simd_float4x4(translation: position) * simd_float4x4(orientation)
    }

    /// World-to-view transform.
    public var viewMatrix: simd_float4x4 {
        let r = simd_float4x4(orientation.inverse)
        return r * simd_float4x4(translation: -position)
    }

    /// Height (mm) of the part of the sensor the image of the given aspect ratio (width / height)
    /// covers: the sensor height, or less when the image is wider than the sensor and the sensor
    /// width is fitted (36 × 24 mm at 16:9: 20.25 mm). Equals 2 · focalLength · tan(fovY / 2).
    public func imageHeight(aspect: Float) -> Float {
        let sensorAspect = sensorSize.x / sensorSize.y
        // Image is wider than the sensor: fit the sensor width.
        return aspect >= sensorAspect ? sensorSize.x / aspect : sensorSize.y
    }

    /// Vertical field of view (radians) for an image of the given aspect ratio (width / height).
    public func verticalFOV(aspect: Float) -> Float {
        2 * atan(imageHeight(aspect: aspect) * 0.5 / focalLength)
    }

    /// Reverse-Z infinite projection, without jitter.
    public func projectionMatrix(aspect: Float) -> simd_float4x4 {
        Projection.reverseZInfinite(fovY: verticalFOV(aspect: aspect), aspect: aspect, near: nearPlane)
    }

    // MARK: Exposure

    /// EV100 of the camera settings (before compensation): log2(N² / t · 100 / S).
    public var ev100FromSettings: Float {
        Exposure.ev100(aperture: aperture, shutter: shutter, iso: iso)
    }

    /// EV100 used for rendering: settings minus compensation (positive compensation brightens),
    /// clamped to `Exposure.ev100Range` (a non-finite compensation counts as 0).
    public var ev100: Float {
        let compensation = exposureCompensation.isFinite ? exposureCompensation : 0
        return simd_clamp(ev100FromSettings - compensation, Exposure.ev100Range.lowerBound, Exposure.ev100Range.upperBound)
    }

    /// Multiplier applied to scene luminance (nits) so that the image is exposed like the camera would.
    public var exposure: Float { Exposure.exposure(ev100: ev100) }

    /// Diameter of the circle of confusion (mm, on the sensor) for an object at `distance` metres.
    public func circleOfConfusion(distance: Float) -> Float {
        let f = focalLength
        let s = max(focusDistance * 1000, f * 1.001)
        let d = max(distance * 1000, 1e-3)
        return abs(f * f * (d - s) / (Exposure.sane(aperture, Exposure.apertureRange, fallback: 2) * d * (s - f)))
    }
}

/// Photometric exposure helpers (Lagarde & de Rousiers, "Moving Frostbite to PBR").
///
/// Invalid camera settings never produce inf or NaN: an f-number of 0 would
/// give an exposure of +inf, a negative shutter or ISO a NaN, and one such
/// frame would stay in the temporal history. Settings are clamped to
/// physical ranges (NaN takes the default) and EV100 to `ev100Range`.
public enum Exposure {
    /// The EV100 range rendering accepts (starlight is about −6, noon sun 15). Mirrors
    /// NF_EV100_MIN / NF_EV100_MAX in ColorScience.h.
    public static let ev100Range: ClosedRange<Float> = -20...40
    /// f-number: f/0.5 is the limit for a lens in air.
    public static let apertureRange: ClosedRange<Float> = 0.5...512
    /// Shutter time (s).
    public static let shutterRange: ClosedRange<Float> = 1e-6...3600
    public static let isoRange: ClosedRange<Float> = 1...1e7

    /// `x` clamped to `range`; NaN becomes `fallback` (±inf clamps to the nearer end).
    static func sane(_ x: Float, _ range: ClosedRange<Float>, fallback: Float) -> Float {
        x.isNaN ? fallback : simd_clamp(x, range.lowerBound, range.upperBound)
    }

    public static func ev100(aperture: Float, shutter: Float, iso: Float) -> Float {
        let n = sane(aperture, apertureRange, fallback: 2)
        let t = sane(shutter, shutterRange, fallback: 1.0 / 30.0)
        let s = sane(iso, isoRange, fallback: 1600)
        return simd_clamp(log2((n * n) / t * 100 / s), ev100Range.lowerBound, ev100Range.upperBound)
    }

    /// Saturation-based exposure: 1 / (1.2 · 2^EV100). A luminance of 1/exposure maps to 1.0.
    /// EV100 is clamped to `ev100Range` (NaN counts as 0), so the result is finite and positive.
    public static func exposure(ev100: Float) -> Float {
        1 / (1.2 * pow(2, sane(ev100, ev100Range, fallback: 0)))
    }

    /// EV100 that puts a scene of average luminance `nits` at middle grey (K = 12.5).
    public static func ev100(averageLuminance nits: Float) -> Float {
        log2(max(nits, 1e-6) * 100 / 12.5)
    }
}
