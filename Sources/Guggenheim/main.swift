import DemoKit

// Guggenheim — the rotunda of the Solomon R. Guggenheim Museum in New York at
// night, hung with fluorescent light in the manner of Dan Flavin. The window,
// headless stills, benchmark and video modes come from DemoKit (flags: see
// Sources/DemoKit/Options.swift).

/// Scenes selectable with `--scene name`. One entry per line.
let sceneRegistry: [String: DemoApp.SceneFactory] = [
    "guggenheim": { GuggenheimScene() },
]

DemoApp(name: "Guggenheim", scenes: sceneRegistry, defaultScene: "guggenheim").run()
