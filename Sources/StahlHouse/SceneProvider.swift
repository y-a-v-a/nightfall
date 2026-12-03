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
}

extension SceneProvider {
    func update(scene: Scene, time: Double) {}
}
