import Nightfall

/// Developer switches from the `NIGHTFALL_*` environment variables. The
/// library never reads the environment itself; the demo opts in here.
enum DevSwitches {
    static let diagnostics = RenderDiagnostics.fromEnvironment()

    /// A context that reads shaders from `NIGHTFALL_SHADER_DIR` when set and
    /// prints the renderer's log lines.
    static func makeContext() throws -> RenderContext {
        let context = try RenderContext(shaderDirectory: diagnostics.shaderDirectory)
        context.log = { print($0) }
        return context
    }
}
