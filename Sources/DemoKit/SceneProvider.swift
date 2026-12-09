import Nightfall

/// The content side of a demo app. Implement this to supply a scene and list
/// it in the app's scene registry (`DemoApp(scenes:)`); the window, headless,
/// benchmark and video modes only talk to the renderer and to this protocol.
///
/// Rules for implementers:
///   - Build everything procedurally in `makeScene` (no downloaded assets).
///   - Units: metres, +Y up, right-handed. Area-light emission in nits,
///     distant-light intensity in candela, moon illuminance in lux.
///   - Mark moving instances without `.isStatic` and move them in `update`;
///     the renderer tracks previous transforms for motion vectors.
///   - Every name in `cameras` is usable as `--camera name`; `defaultCamera`
///     must be one of them.
package protocol SceneProvider {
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
    package func update(scene: Scene, time: Double) {}
    package func look(forCamera name: String) -> CameraLook { CameraLook() }
}

/// Per-shot presentation settings, the way a photographer sets white balance
/// and lens character for each frame. Every field is optional: nil keeps the
/// renderer's default.
package struct CameraLook {
    /// White balance (K): the light that should render as neutral.
    package var whiteBalance: Float?
    /// Green-magenta tint (> 0 towards magenta).
    package var tint: Float?
    package var vignette: Float?
    package var grain: Float?
    package var bloomStrength: Float?
    /// Exposure compensation in stops, on top of the camera's own settings.
    package var exposureCompensation: Float?
    /// Double exposure: extra stops for everything farther than about `farExposureStart` m
    /// (`RenderSettings.Post.farExposureOffset`).
    package var farExposure: Float?
    package var farExposureStart: Float?
    package var farExposureEnd: Float?

    package init(whiteBalance: Float? = nil, tint: Float? = nil, vignette: Float? = nil, grain: Float? = nil,
                 bloomStrength: Float? = nil, exposureCompensation: Float? = nil, farExposure: Float? = nil,
                 farExposureStart: Float? = nil, farExposureEnd: Float? = nil) {
        self.whiteBalance = whiteBalance
        self.tint = tint
        self.vignette = vignette
        self.grain = grain
        self.bloomStrength = bloomStrength
        self.exposureCompensation = exposureCompensation
        self.farExposure = farExposure
        self.farExposureStart = farExposureStart
        self.farExposureEnd = farExposureEnd
    }

    package func apply(to settings: inout RenderSettings) {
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
