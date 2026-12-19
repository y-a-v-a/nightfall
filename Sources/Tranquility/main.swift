import DemoKit

// Tranquility — the Apollo 11 landing site on the Moon. The window, headless
// stills, benchmark and video modes come from DemoKit (flags: see
// Sources/DemoKit/Options.swift).

/// Scenes selectable with `--scene name`. One entry per line.
let sceneRegistry: [String: DemoApp.SceneFactory] = [
    "tranquility": { TranquilityScene() },
]

DemoApp(name: "Tranquility", scenes: sceneRegistry, defaultScene: "tranquility").run()
