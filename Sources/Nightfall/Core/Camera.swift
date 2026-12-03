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

    /// Vertical field of view (radians) for an image of the given aspect ratio (width / height).
    public func verticalFOV(aspect: Float) -> Float {
        let sensorAspect = sensorSize.x / sensorSize.y
        let halfHeight: Float
        if aspect >= sensorAspect {
            // Image is wider than the sensor: fit the sensor width.
            halfHeight = sensorSize.x / aspect * 0.5
        } else {
            halfHeight = sensorSize.y * 0.5
        }
        return 2 * atan(halfHeight / focalLength)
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

    /// EV100 used for rendering: settings minus compensation (positive compensation brightens).
    public var ev100: Float { ev100FromSettings - exposureCompensation }

    /// Multiplier applied to scene luminance (nits) so that the image is exposed like the camera would.
    public var exposure: Float { Exposure.exposure(ev100: ev100) }

    /// Diameter of the circle of confusion (mm, on the sensor) for an object at `distance` metres.
    public func circleOfConfusion(distance: Float) -> Float {
        let f = focalLength
        let s = max(focusDistance * 1000, f * 1.001)
        let d = max(distance * 1000, 1e-3)
        return abs(f * f * (d - s) / (aperture * d * (s - f)))
    }
}

/// Photometric exposure helpers (Lagarde & de Rousiers, "Moving Frostbite to PBR").
public enum Exposure {
    public static func ev100(aperture: Float, shutter: Float, iso: Float) -> Float {
        log2((aperture * aperture) / shutter * 100 / iso)
    }

    /// Saturation-based exposure: 1 / (1.2 · 2^EV100). A luminance of 1/exposure maps to 1.0.
    public static func exposure(ev100: Float) -> Float {
        1 / (1.2 * pow(2, ev100))
    }

    /// EV100 that puts a scene of average luminance `nits` at middle grey (K = 12.5).
    public static func ev100(averageLuminance nits: Float) -> Float {
        log2(max(nits, 1e-6) * 100 / 12.5)
    }
}
