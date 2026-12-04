import XCTest
import Metal
import Nightfall   // not @testable: these call the library the way another module does

final class BufferUploadTests: XCTestCase {
    /// `makeBuffer(array:options:)` accepts private storage.
    func testPrivateBufferFromArray() throws {
        let context = try RenderContext()
        let values: [UInt32] = (0..<1000).map { UInt32($0) * 7 + 3 }
        let buffer = try context.makeBuffer(array: values, label: "private", options: .storageModePrivate)
        XCTAssertEqual(buffer.storageMode, .private)
        let readback = try context.makeBuffer(length: values.count * 4, label: "readback")
        let cb = try context.makeCommandBuffer(label: "readback")
        let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
        blit.copy(from: buffer, sourceOffset: 0, to: readback, destinationOffset: 0, size: values.count * 4)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let out = readback.contents().bindMemory(to: UInt32.self, capacity: values.count)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: out, count: values.count)), values)
        XCTAssertEqual(try context.makeBuffer(array: [UInt32](), label: "empty", options: .storageModePrivate).length, 16)
    }

    /// Public generic helpers called from another module in a release build.
    /// `makeBuffer(array:)` used to report a garbage error here (and crash
    /// the caller) because of `Array.withUnsafeBytes` in its body.
    func testGenericHelpersWorkFromAnotherModule() throws {
        let context = try RenderContext()
        let shared = try context.makeBuffer(array: [Float(1), 2, 3], label: "shared")
        XCTAssertEqual(shared.contents().bindMemory(to: Float.self, capacity: 3)[2], 3)
        let cb = try context.makeCommandBuffer(label: "values")
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        enc.setValue(SIMD4<Float>(1, 2, 3, 4), index: 0)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
    }
}
