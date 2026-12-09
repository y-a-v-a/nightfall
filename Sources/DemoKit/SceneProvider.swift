import Nightfall

/// The content side of the demo. Implement this to supply a scene; the window
/// and headless modes only talk to the renderer and to this protocol.
///
/// `DemoScene.swift` holds a placeholder implementation. The real Stahl House
/// and Los Angeles content replaces that file with another type conforming to
/// `SceneProvider`, and changes the one line in `main.swift` that creates it.
///
/// Rules for implementers:
///   - Build everything procedurally in `makeScene` (no downloaded assets).
///   - Units: metres, +Y up, right-handed. Area-light emission in nits,
///     distant-light intensity in candela, moon illuminance in lux.
///   - Mark moving instances without `.isStatic` and move them in `update`;
///     the renderer tracks previous transforms for motion vectors.
///   - Every name in `cameras` is usable as `--camera name`; `defaultCamera`
///     must be one of them.
protocol SceneProvider {
    /// Shown in the window title.
    var name: String { get }

    /// Builds the scene. Called once at start-up.
    func makeScene() throws -> Scene

    /// Named viewpoints, including `defaultCamera`. Each carries its own
    /// exposure (aperture, shutter, ISO).
    var cameras: [String: Camera] { get }

    var defaultCamera: String { get }

    /// Animates the scene. `time` is in seconds since start. Only change
    /// transforms of non-static instances, area lights and the environment here.
    func update(scene: Scene, time: Double)

    /// The presentation settings that belong to a named camera (white balance,
    /// vignette, ...). Applied on top of the quality preset and before any
    /// `--set` overrides, in both the window and headless paths.
    func look(forCamera name: String) -> CameraLook
}

extension SceneProvider {
    func update(scene: Scene, time: Double) {}
    func look(forCamera name: String) -> CameraLook { CameraLook() }
}

/// Per-shot presentation settings, the way a photographer sets white balance
/// and lens character for each frame. Every field is optional: nil keeps the
/// renderer's default.
struct CameraLook {
    /// White balance (K): the light that should render as neutral.
    var whiteBalance: Float?
    /// Green-magenta tint (> 0 towards magenta).
    var tint: Float?
    var vignette: Float?
    var grain: Float?
    var bloomStrength: Float?
    /// Exposure compensation in stops, on top of the camera's own settings.
    var exposureCompensation: Float?
    /// Double exposure: extra stops for everything farther than about `farExposureStart` m
    /// (`RenderSettings.Post.farExposureOffset`).
    var farExposure: Float?
    var farExposureStart: Float?
    var farExposureEnd: Float?

    func apply(to settings: inout RenderSettings) {
        if let v = farExposure { settings.post.farExposureOffset = v }
        if let v = farExposureStart { settings.post.farExposureStart = v }
        if let v = farExposureEnd { settings.post.farExposureEnd = v }
        if let v = whiteBalance { settings.post.whiteBalance = v }
        if let v = tint { settings.post.whiteBalanceTint = v }
        if let v = vignette { settings.post.vignette = v }
        if let v = grain { settings.post.grain = v }
        if let v = bloomStrength { settings.post.bloomStrength = v }
        if let v = exposureCompensation { settings.post.exposureCompensation = v }
    }
}
