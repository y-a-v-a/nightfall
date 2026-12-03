import simd

/// Handle to a mesh in a `Scene`.
public struct MeshID: Hashable, Sendable {
    public let index: Int
    public init(_ index: Int) { self.index = index }
}

/// The interleaved vertex shared with shaders (`NFVertex`, 64 bytes).
public typealias Vertex = NFVertex

/// A range of a mesh's index buffer drawn with one material.
public struct Submesh: Sendable {
    public var indexStart: Int
    public var indexCount: Int
    public var material: MaterialID

    public init(indexStart: Int, indexCount: Int, material: MaterialID) {
        self.indexStart = indexStart
        self.indexCount = indexCount
        self.material = material
    }
}

/// A lower-detail version of a mesh, used when the mesh's bounding sphere
/// covers less than `screenFraction` of the image height.
public struct MeshLOD {
    public var mesh: Mesh
    public var screenFraction: Float

    public init(mesh: Mesh, screenFraction: Float) {
        self.mesh = mesh
        self.screenFraction = screenFraction
    }
}

/// Triangle mesh: counter-clockwise front faces, indices local to this mesh.
public struct Mesh {
    public var name: String
    public var vertices: [Vertex]
    public var indices: [UInt32]
    public var submeshes: [Submesh]
    public var bounds: AABB
    /// Optional lower levels of detail, most detailed first. Ray tracing always
    /// uses this (level 0) mesh.
    public var lods: [MeshLOD] = []

    public init(name: String, vertices: [Vertex], indices: [UInt32], submeshes: [Submesh]) {
        self.name = name
        self.vertices = vertices
        self.indices = indices
        self.submeshes = submeshes
        var b = AABB.empty
        for v in vertices { b.extend(v.position) }
        bounds = b
    }

    /// One submesh covering every index, drawn with `material`.
    public init(name: String, geometry: MeshGeometry, material: MaterialID) {
        self.init(name: name, vertices: geometry.vertices, indices: geometry.indices,
                  submeshes: [Submesh(indexStart: 0, indexCount: geometry.indices.count, material: material)])
    }

    /// Builds a mesh from several pieces of geometry, one submesh (and material) each.
    public init(name: String, parts: [(MeshGeometry, MaterialID)]) {
        var vertices: [Vertex] = []
        var indices: [UInt32] = []
        var submeshes: [Submesh] = []
        for (geometry, material) in parts {
            let base = UInt32(vertices.count)
            let start = indices.count
            vertices.append(contentsOf: geometry.vertices)
            indices.append(contentsOf: geometry.indices.map { $0 + base })
            submeshes.append(Submesh(indexStart: start, indexCount: geometry.indices.count, material: material))
        }
        self.init(name: name, vertices: vertices, indices: indices, submeshes: submeshes)
    }

    public var triangleCount: Int { indices.count / 3 }
}
