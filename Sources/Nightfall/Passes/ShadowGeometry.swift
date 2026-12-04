import Metal
import simd

/// Shadow-only copy of the caster geometry, built once per scene upload.
///
/// - `positions`: one packed float3 per vertex of the scene's vertex buffer
///   (same numbering), so depth-only draws fetch 12 bytes per vertex
///   instead of the full 64-byte `NFVertex`.
/// - `indices`: the indices of every caster submesh, reordered so each
///   submesh is a run of spatial chunks of about `targetTriangles`
///   triangles. Each chunk has its own object-space bounds, so a cascade or
///   a light face draws only the chunks it can see. Without this, a 900 m
///   hillside mesh is one draw that every cascade and every light touches.
///
/// Index values are unchanged (mesh-local), so a chunk is drawn with the
/// submesh's `vertexOffset` as base vertex, by any pipeline.
final class ShadowGeometry {
    struct Chunk {
        var indexOffset: UInt32   // first index in `indices`
        var indexCount: UInt32
        var bounds: AABB          // object space
    }

    let positions: MTLBuffer
    let indices: MTLBuffer
    private(set) var chunks: [Chunk] = []
    /// GPU submesh index → its chunks.
    private(set) var chunkRanges: [Int: Range<Int>] = [:]
    let triangleCount: Int

    init(context: RenderContext, scene gpu: SceneGPU, submeshes: [Int], targetTriangles: Int = 4096) throws {
        let vertexCount = gpu.vertexBuffer.length / MemoryLayout<NFVertex>.stride
        let verts = gpu.vertexBuffer.contents().bindMemory(to: NFVertex.self, capacity: vertexCount)
        var packed = [Float](repeating: 0, count: vertexCount * 3)
        for v in 0..<vertexCount {
            let p = verts[v].position
            packed[3 * v] = p.x; packed[3 * v + 1] = p.y; packed[3 * v + 2] = p.z
        }
        positions = try context.makeBuffer(array: packed, label: "Shadow.positions")

        let built = Self.buildChunks(scene: gpu, submeshes: submeshes, targetTriangles: targetTriangles)
        chunks = built.chunks
        chunkRanges = built.ranges
        triangleCount = built.triangles
        indices = try context.makeBuffer(array: built.indices, label: "Shadow.indices")
    }

    /// The indices of `submeshes`, reordered so each submesh is a run of
    /// spatial chunks of about `targetTriangles` triangles, with the chunks'
    /// object-space bounds. Also used by GBufferPass for its large meshes.
    static func buildChunks(scene gpu: SceneGPU, submeshes: [Int], targetTriangles: Int)
        -> (indices: [UInt32], chunks: [Chunk], ranges: [Int: Range<Int>], triangles: Int) {
        let vertexCount = gpu.vertexBuffer.length / MemoryLayout<NFVertex>.stride
        let verts = gpu.vertexBuffer.contents().bindMemory(to: NFVertex.self, capacity: vertexCount)
        let indexTotal = gpu.indexBuffer.length / 4
        let src = gpu.indexBuffer.contents().bindMemory(to: UInt32.self, capacity: indexTotal)
        var out: [UInt32] = []
        var chunks: [Chunk] = []
        var ranges: [Int: Range<Int>] = [:]
        var tris = 0
        for sub in submeshes where ranges[sub] == nil {
            let s = gpu.submeshes[sub]
            let first = chunks.count
            split(source: src, first: Int(s.indexOffset), count: Int(s.indexCount), base: Int(s.vertexOffset),
                  verts: verts, target: targetTriangles, out: &out, chunks: &chunks)
            ranges[sub] = first..<chunks.count
            tris += Int(s.indexCount) / 3
        }
        return (out, chunks, ranges, tris)
    }

    func chunks(ofSubmesh sub: Int) -> ArraySlice<Chunk> {
        guard let r = chunkRanges[sub] else { return [] }
        return chunks[r]
    }

    /// Splits one submesh into chunks: a 2-D grid over the two longest axes of
    /// the triangle centroids, with about one cell per `target` triangles;
    /// cells that come out much fuller than that are split again.
    private static func split(source: UnsafePointer<UInt32>, first: Int, count: Int, base: Int,
                              verts: UnsafePointer<NFVertex>, target: Int,
                              out: inout [UInt32], chunks: inout [Chunk]) {
        let triCount = count / 3
        guard triCount > 0 else { return }
        func position(_ i: Int) -> SIMD3<Float> { verts[base + Int(source[first + i])].position }
        func emit(_ list: UnsafeBufferPointer<Int32>?) {
            var b = AABB.empty
            let start = out.count
            if let list {
                for t in list {
                    for k in 0..<3 {
                        let idx = source[first + 3 * Int(t) + k]
                        out.append(idx)
                        b.extend(verts[base + Int(idx)].position)
                    }
                }
            } else {
                for i in 0..<(3 * triCount) {
                    let idx = source[first + i]
                    out.append(idx)
                    b.extend(verts[base + Int(idx)].position)
                }
            }
            chunks.append(Chunk(indexOffset: UInt32(start), indexCount: UInt32(out.count - start), bounds: b))
        }
        if triCount <= target * 2 { emit(nil); return }

        var centroids = [SIMD3<Float>](repeating: .zero, count: triCount)
        for t in 0..<triCount {
            centroids[t] = (position(3 * t) + position(3 * t + 1) + position(3 * t + 2)) / 3
        }
        var all = [Int32](0..<Int32(triCount))
        func recurse(_ list: inout [Int32], depth: Int) {
            if list.count <= target * 2 || depth > 6 {
                list.withUnsafeBufferPointer { emit($0) }
                return
            }
            var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
            for t in list { lo = simd_min(lo, centroids[Int(t)]); hi = simd_max(hi, centroids[Int(t)]) }
            let ext = hi - lo
            // The two longest axes.
            let order = [0, 1, 2].sorted { ext[$0] > ext[$1] }
            let a = order[0], b = order[1]
            guard ext[a] > 1e-6 else { list.withUnsafeBufferPointer { emit($0) }; return }
            let cells = (list.count + target - 1) / target
            let ratio = ext[b] > 1e-6 ? ext[a] / ext[b] : Float(cells)
            let nx = max(1, min(cells, Int((Float(cells) * ratio).squareRoot().rounded())))
            let ny = max(1, (cells + nx - 1) / nx)
            let sx = Float(nx) / ext[a], sy = ext[b] > 1e-6 ? Float(ny) / ext[b] : 0
            func cell(_ t: Int32) -> Int {
                let c = centroids[Int(t)]
                let x = min(nx - 1, max(0, Int((c[a] - lo[a]) * sx)))
                let y = min(ny - 1, max(0, Int((c[b] - lo[b]) * sy)))
                return y * nx + x
            }
            // Counting sort into cells.
            var counts = [Int](repeating: 0, count: nx * ny + 1)
            for t in list { counts[cell(t) + 1] += 1 }
            for k in 1..<counts.count { counts[k] += counts[k - 1] }
            var sorted = [Int32](repeating: 0, count: list.count)
            var fill = counts
            for t in list { let c = cell(t); sorted[fill[c]] = t; fill[c] += 1 }
            for c in 0..<(nx * ny) {
                let n = counts[c + 1] - counts[c]
                guard n > 0 else { continue }
                if n == list.count {   // no progress (all centroids in one cell)
                    list.withUnsafeBufferPointer { emit($0) }
                    return
                }
                var sub = Array(sorted[counts[c]..<counts[c + 1]])
                if n > target * 4 { recurse(&sub, depth: depth + 1) } else { sub.withUnsafeBufferPointer { emit($0) } }
            }
        }
        recurse(&all, depth: 0)
    }
}
