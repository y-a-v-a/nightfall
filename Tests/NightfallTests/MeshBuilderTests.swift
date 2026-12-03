import XCTest
import simd
import Nightfall

final class MeshBuilderTests: XCTestCase {
    /// Every triangle's winding agrees with its vertex normals, tangents are
    /// unit and perpendicular to normals, and the bitangent sign points along +v.
    func checkConsistency(_ g: MeshGeometry, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(g.indices.isEmpty, name, file: file, line: line)
        XCTAssertEqual(g.indices.count % 3, 0, file: file, line: line)
        for t in stride(from: 0, to: g.indices.count, by: 3) {
            let v0 = g.vertices[Int(g.indices[t])], v1 = g.vertices[Int(g.indices[t + 1])], v2 = g.vertices[Int(g.indices[t + 2])]
            let face = simd_cross(v1.position - v0.position, v2.position - v0.position)
            guard simd_length(face) > 1e-8 else { continue }
            let avgN = v0.normal + v1.normal + v2.normal
            XCTAssertGreaterThan(simd_dot(face, avgN), 0, "\(name): triangle \(t / 3) winding disagrees with normals", file: file, line: line)
            // Tangent frame: +u along tangent, +v along cross(n, t) * w.
            let e1 = v1.position - v0.position, e2 = v2.position - v0.position
            let d1 = v1.uv0 - v0.uv0, d2 = v2.uv0 - v0.uv0
            let det = d1.x * d2.y - d2.x * d1.y
            if abs(det) > 1e-8 {
                let dpdu = (e1 * d2.y - e2 * d1.y) / det
                let dpdv = (e2 * d1.x - e1 * d2.x) / det
                let b = simd_cross(v0.normal, v0.tangent.xyz) * v0.tangent.w
                XCTAssertGreaterThan(simd_dot(dpdu, v0.tangent.xyz), 0, "\(name): tangent does not follow +u", file: file, line: line)
                XCTAssertGreaterThan(simd_dot(dpdv, b), 0, "\(name): bitangent does not follow +v", file: file, line: line)
            }
        }
        for v in g.vertices {
            XCTAssertEqual(simd_length(v.normal), 1, accuracy: 1e-3, name, file: file, line: line)
            XCTAssertEqual(simd_length(v.tangent.xyz), 1, accuracy: 1e-3, name, file: file, line: line)
            XCTAssertEqual(simd_dot(v.normal, v.tangent.xyz), 0, accuracy: 1e-3, name, file: file, line: line)
        }
    }

    func testPrimitives() {
        checkConsistency(MeshBuilder.box(size: SIMD3(1, 2, 3)), "box")
        checkConsistency(MeshBuilder.plane(size: SIMD2(4, 6), segments: SIMD2(3, 2)), "plane")
        checkConsistency(MeshBuilder.cylinder(radius: 0.5, height: 2, segments: 12), "cylinder")
        checkConsistency(MeshBuilder.sphere(radius: 1, segments: 16, rings: 8), "sphere")
        let l: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(2, 0), SIMD2(2, 0.5), SIMD2(0.5, 0.5), SIMD2(0.5, 2), SIMD2(0, 2)]
        checkConsistency(MeshBuilder.extrude(profile: l, depth: 1), "extrude L")
        checkConsistency(MeshBuilder.extrude(profile: l.reversed(), depth: 1), "extrude L clockwise")
    }

    func testBoxNormalsPointOutwards() {
        let g = MeshBuilder.box(size: SIMD3(2, 2, 2), center: SIMD3(5, 0, 0))
        XCTAssertEqual(g.vertices.count, 24)
        XCTAssertEqual(g.indices.count, 36)
        for v in g.vertices {
            XCTAssertGreaterThan(simd_dot(v.normal, v.position - SIMD3(5, 0, 0)), 0)
        }
        XCTAssertEqual(g.bounds.min, SIMD3(4, -1, -1))
    }

    func testExtrusionCapArea() {
        // An L of area 2*0.5 + 0.5*1.5 = 1.75 per cap.
        let l: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(2, 0), SIMD2(2, 0.5), SIMD2(0.5, 0.5), SIMD2(0.5, 2), SIMD2(0, 2)]
        let g = MeshBuilder.extrude(profile: l, depth: 1)
        var front: Float = 0
        for t in stride(from: 0, to: g.indices.count, by: 3) {
            let a = g.vertices[Int(g.indices[t])], b = g.vertices[Int(g.indices[t + 1])], c = g.vertices[Int(g.indices[t + 2])]
            if a.normal.z > 0.9 { front += simd_length(simd_cross(b.position - a.position, c.position - a.position)) / 2 }
        }
        XCTAssertEqual(front, 1.75, accuracy: 1e-4)
    }

    func testMirroredTransformKeepsWinding() {
        let g = MeshBuilder.box(size: SIMD3(1, 1, 1)).transformed(by: simd_float4x4(scale: SIMD3(-1, 1, 1)))
        checkConsistency(g, "mirrored box")
    }
}
