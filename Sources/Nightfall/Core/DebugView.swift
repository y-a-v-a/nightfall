/// What OutputPass shows. Raw values match `NFDebugView` in ShaderTypes.h.
///
/// Texture views are read straight from frame textures by OutputPass.
/// Pass-written views (`isPassWritten`) are drawn into the `debug` texture by
/// the pass that owns them, only when that view is active.
public enum DebugView: UInt32, CaseIterable, Sendable {
    case final = 0
    case albedo = 1
    case normal = 2
    case roughness = 3
    case metallic = 4
    case depth = 5
    case velocity = 6
    case emissive = 7
    case direct = 8
    case gi = 9
    case reflections = 10
    case shadows = 11
    case clusters = 12
    case fog = 13
    case rayTracedAlbedo = 14
    case rayTracedNormal = 15
    case sceneColor = 16

    /// Name used by `--view` and shown in the window title.
    public var name: String {
        switch self {
        case .final: return "final"
        case .albedo: return "albedo"
        case .normal: return "normal"
        case .roughness: return "roughness"
        case .metallic: return "metallic"
        case .depth: return "depth"
        case .velocity: return "velocity"
        case .emissive: return "emissive"
        case .direct: return "direct"
        case .gi: return "gi"
        case .reflections: return "reflections"
        case .shadows: return "shadows"
        case .clusters: return "clusters"
        case .fog: return "fog"
        case .rayTracedAlbedo: return "rt-albedo"
        case .rayTracedNormal: return "rt-normal"
        case .sceneColor: return "scenecolor"
        }
    }

    public init?(name: String) {
        guard let match = DebugView.allCases.first(where: { $0.name == name.lowercased() }) else { return nil }
        self = match
    }

    /// Drawn into the `debug` texture by the owning pass.
    public var isPassWritten: Bool {
        switch self {
        case .clusters, .fog, .rayTracedAlbedo, .rayTracedNormal: return true
        default: return false
        }
    }

    public func next() -> DebugView {
        let all = DebugView.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    public func previous() -> DebugView {
        let all = DebugView.allCases
        return all[(all.firstIndex(of: self)! + all.count - 1) % all.count]
    }
}
