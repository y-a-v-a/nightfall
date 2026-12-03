import XCTest
import simd
import Nightfall

final class MathTests: XCTestCase {
    func ndc(_ m: simd_float4x4, _ p: SIMD3<Float>) -> SIMD3<Float> {
        let c = m * SIMD4(p, 1)
        return c.xyz / c.w
    }

    func testReverseZInfiniteProjection() {
        let near: Float = 0.1
        let p = Projection.reverseZInfinite(fovY: 1.0, aspect: 16.0 / 9.0, near: near)
        XCTAssertEqual(ndc(p, SIMD3(0, 0, -near)).z, 1, accuracy: 1e-6, "near plane maps to depth 1")
        XCTAssertEqual(ndc(p, SIMD3(0, 0, -1000)).z, near / 1000, accuracy: 1e-7)
        XCTAssertLessThan(ndc(p, SIMD3(0, 0, -1e7)).z, 1e-7, "far away tends to 0")
        // A point at infinity (w = 0 direction) lands exactly on depth 0.
        let inf = p * SIMD4<Float>(0, 0, -1, 0)
        XCTAssertEqual(inf.z, 0, accuracy: 1e-9)
        // Closer is larger: reverse-Z uses compare `greater`.
        XCTAssertGreaterThan(ndc(p, SIMD3(0, 0, -1)).z, ndc(p, SIMD3(0, 0, -2)).z)
        // Field of view: the top edge at distance 1 is at tan(fov/2).
        XCTAssertEqual(ndc(p, SIMD3(0, tan(0.5), -1)).y, 1, accuracy: 1e-5)
    }

    func testFiniteAndOrthographicReverseZ() {
        let p = Projection.reverseZ(fovY: 1, aspect: 1, near: 0.5, far: 50)
        XCTAssertEqual(ndc(p, SIMD3(0, 0, -0.5)).z, 1, accuracy: 1e-5)
        XCTAssertEqual(ndc(p, SIMD3(0, 0, -50)).z, 0, accuracy: 1e-5)
        let o = Projection.reverseZOrthographic(left: -10, right: 10, bottom: -5, top: 5, near: 1, far: 101)
        XCTAssertEqual(ndc(o, SIMD3(10, 5, -1)), SIMD3(1, 1, 1), "near corner")
        XCTAssertEqual(ndc(o, SIMD3(-10, -5, -101)).z, 0, accuracy: 1e-6)
    }

    func testJitterShiftsEveryPointByTheSameNDCOffset() {
        let p = Projection.reverseZInfinite(fovY: 1.1, aspect: 1.5, near: 0.05)
        let offset = Projection.ndcJitter(pixels: SIMD2(0.25, -0.4), size: SIMD2(1920, 1080))
        let j = Projection.jittered(p, ndcOffset: offset)
        for point in [SIMD3<Float>(0, 0, -1), SIMD3(3, -2, -10), SIMD3(-50, 20, -400)] {
            let a = ndc(p, point), b = ndc(j, point)
            XCTAssertEqual(b.x - a.x, offset.x, accuracy: 1e-5)
            XCTAssertEqual(b.y - a.y, offset.y, accuracy: 1e-5)
            XCTAssertEqual(b.z, a.z, accuracy: 1e-7, "jitter must not change depth")
        }
        // Pixel convention: +x right, +y down → NDC y goes negative.
        XCTAssertGreaterThan(offset.x, 0)
        XCTAssertGreaterThan(offset.y, 0)
    }

    func testLookAtAndCamera() {
        let eye = SIMD3<Float>(3, 2, 5), target = SIMD3<Float>(-1, 0.5, -2)
        let v = Projection.lookAt(eye: eye, target: target)
        let t = v.transformPoint(target)
        XCTAssertEqual(t.x, 0, accuracy: 1e-5)
        XCTAssertEqual(t.y, 0, accuracy: 1e-5)
        XCTAssertEqual(t.z, -simd_distance(eye, target), accuracy: 1e-4, "camera looks down -Z")
        let cam = Camera.lookingAt(eye: eye, target: target)
        let diff = cam.viewMatrix - v
        for c in [diff.columns.0, diff.columns.1, diff.columns.2, diff.columns.3] {
            XCTAssertLessThan(simd_length(c), 1e-4)
        }
        XCTAssertEqual(simd_dot(cam.forward, simd_normalize(target - eye)), 1, accuracy: 1e-5)
        // Yaw/pitch round trip.
        var c2 = Camera()
        c2.setYawPitch(yaw: 0.7, pitch: -0.3)
        XCTAssertEqual(c2.yawPitch.yaw, 0.7, accuracy: 1e-5)
        XCTAssertEqual(c2.yawPitch.pitch, -0.3, accuracy: 1e-5)
        // +Y stays up for a level camera.
        XCTAssertEqual(Camera.lookingAt(eye: .zero, target: SIMD3(0, 0, -1)).up.y, 1, accuracy: 1e-6)
    }

    func testAreaLightTransformFacesItsDirection() {
        for dir in [SIMD3<Float>(0, -1, 0), SIMD3(1, -1, 0), SIMD3(0, 0, 1)] {
            let m = AreaLight.transform(at: SIMD3(1, 2, 3), facing: dir)
            let emission = simd_normalize(m.transformDirection(SIMD3(0, 0, -1)))
            XCTAssertEqual(simd_dot(emission, simd_normalize(dir)), 1, accuracy: 1e-5)
            XCTAssertEqual(m.translation, SIMD3(1, 2, 3))
        }
    }

    func testMatrixHelpers() {
        let m = simd_float4x4(translation: SIMD3(1, 2, 3), rotation: simd_quatf(angle: 0.4, axis: SIMD3(0, 1, 0)), scale: SIMD3(2, 3, 4))
        let n = m.normalMatrix
        // A normal stays perpendicular to a transformed surface tangent.
        let tangent = SIMD3<Float>(1, 0, 0), normal = SIMD3<Float>(0, 1, 0)
        let tt = m.transformDirection(tangent)
        let nn = n.transformDirection(normal)
        XCTAssertEqual(simd_dot(tt, nn), 0, accuracy: 1e-5)
        XCTAssertEqual(m.translation, SIMD3(1, 2, 3))
        let box = AABB(min: SIMD3(-1, -1, -1), max: SIMD3(1, 1, 1)).transformed(by: m)
        XCTAssertEqual(box.center.x, 1, accuracy: 1e-5)
        XCTAssertEqual(box.extent.y, 3, accuracy: 1e-5)
    }

    func testHaltonAndJitterSequence() {
        XCTAssertEqual(LowDiscrepancy.halton(1, 2), 0.5)
        XCTAssertEqual(LowDiscrepancy.halton(2, 2), 0.25)
        XCTAssertEqual(LowDiscrepancy.halton(3, 2), 0.75)
        XCTAssertEqual(LowDiscrepancy.halton(1, 3), 1.0 / 3.0, accuracy: 1e-7)
        XCTAssertEqual(LowDiscrepancy.halton(2, 3), 2.0 / 3.0, accuracy: 1e-7)
        XCTAssertEqual(LowDiscrepancy.halton(3, 3), 1.0 / 9.0, accuracy: 1e-7)
        XCTAssertEqual(LowDiscrepancy.halton(4, 3), 4.0 / 9.0, accuracy: 1e-7)
        var sum = SIMD2<Float>(0, 0)
        for f in 0..<8 {
            let j = LowDiscrepancy.jitter(frame: f, length: 8)
            XCTAssert(j.x >= -0.5 && j.x < 0.5 && j.y >= -0.5 && j.y < 0.5)
            sum += j
        }
        XCTAssertLessThan(simd_length(sum / 8), 0.1, "jitter sequence is roughly centred")
        XCTAssertEqual(LowDiscrepancy.jitter(frame: 3), LowDiscrepancy.jitter(frame: 11), "sequence repeats")
    }

    func testExposure() {
        XCTAssertEqual(Exposure.ev100(aperture: 1, shutter: 1, iso: 100), 0, accuracy: 1e-6)
        XCTAssertEqual(Exposure.ev100(aperture: 16, shutter: 1.0 / 100, iso: 100), log2(25600), accuracy: 1e-4)
        XCTAssertEqual(Exposure.exposure(ev100: 0), 1 / 1.2, accuracy: 1e-6)
        var c = Camera()
        c.aperture = 2; c.shutter = 1.0 / 30; c.iso = 3200
        XCTAssertEqual(c.ev100, log2(4.0 * 30 * 100 / 3200), accuracy: 1e-4)
        c.exposureCompensation = 1
        XCTAssertEqual(c.ev100, log2(4.0 * 30 * 100 / 3200) - 1, accuracy: 1e-4, "+1 stop brightens")
        XCTAssertEqual(c.circleOfConfusion(distance: c.focusDistance), 0, accuracy: 1e-6, "in focus at the focus distance")
    }

    func testOctahedralRoundTrip() {
        var rng = SystemRandomNumberGenerator()
        var worst: Float = 0
        for i in 0..<20000 {
            var n: SIMD3<Float>
            switch i {
            case 0: n = SIMD3(0, 0, 1)
            case 1: n = SIMD3(0, 0, -1)
            case 2: n = SIMD3(1, 0, 0)
            case 3: n = SIMD3(0, -1, 0)
            case 4: n = simd_normalize(SIMD3(1, 1, -1))
            default:
                n = simd_normalize(SIMD3(Float.random(in: -1...1, using: &rng), Float.random(in: -1...1, using: &rng), Float.random(in: -1...1, using: &rng)))
            }
            let e = Octahedral.encode(n)
            XCTAssert(abs(e.x) <= 1.0001 && abs(e.y) <= 1.0001)
            let exact = Octahedral.decode(e)
            XCTAssertEqual(simd_dot(exact, n), 1, accuracy: 1e-5)
            let q = Octahedral.decode(Octahedral.quantizeSnorm16(e))
            worst = max(worst, acos(min(1, simd_dot(q, n))))
        }
        XCTAssertLessThan(worst, 1e-3, "rg16Snorm octahedral error under 0.06 degrees")
    }
}
