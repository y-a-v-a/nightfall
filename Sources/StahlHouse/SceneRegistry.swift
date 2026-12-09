import DemoKit

/// Scenes selectable with `--scene name` (or the NIGHTFALL_SCENE environment
/// variable). Add one line per scene; keep each entry on its own line so
/// parallel branches merge cleanly (this file uses the union merge driver).
let sceneRegistry: [String: DemoApp.SceneFactory] = [
    "demo": { DemoScene() },
    "atmosphere": { AtmosphereTestScene() },
    "rt": { RTTestScene() },
    "post": { PostTestScene() },
    "stahl": { StahlScene() },
    "stahl-dusk": { StahlDuskScene() },
    "lighting": { LightingTestScene() },
    "forward": { ForwardTestScene() },
]

/// The scene used when none is named.
let defaultSceneName = "stahl"
