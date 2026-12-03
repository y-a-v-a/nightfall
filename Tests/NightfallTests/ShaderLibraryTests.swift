import XCTest
import Metal
import Nightfall

final class ShaderLibraryTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-shaderlib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func write(_ name: String, _ text: String) throws {
        try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func testIncludeGuardsPragmaOnceAndSubfolders() throws {
        try write("guarded.h", "// comment first\n#ifndef GUARDED_H\n#define GUARDED_H\nconstant int kGuarded = 1;\n#endif\n")
        try write("once.h", "#pragma once\nconstant int kOnce = 2;\n")
        try write("sub/nested.h", "#include \"sibling.h\"\nconstant int kNested = kSibling + 1;\n")
        try write("sub/sibling.h", "#pragma once\nconstant int kSibling = 3;\n")
        try write("main.metal", """
            #include <metal_stdlib>
            #include "guarded.h"
            #include "guarded.h"
            #include "once.h"
            #include "once.h"
            #include "sub/nested.h"
            using namespace metal;
            kernel void k(device int* o [[buffer(0)]]) { o[0] = kGuarded + kOnce + kNested; }
            """)
        let lib = try ShaderLibrary(device: MTLCreateSystemDefaultDevice()!, directory: dir)
        let source = try lib.preprocess(file: "main.metal")
        XCTAssertEqual(source.components(separatedBy: "kGuarded = 1").count - 1, 1, "guarded header inlined once")
        XCTAssertEqual(source.components(separatedBy: "kOnce = 2").count - 1, 1, "#pragma once header inlined once")
        XCTAssertTrue(source.contains("#line 1 \"sub/sibling.h\""), "relative include resolved next to the includer")
        XCTAssertNoThrow(try lib.computePipeline(file: "main.metal", function: "k"))
        XCTAssertEqual(lib.shaderFiles, ["main.metal"])
    }

    func testErrorsNameTheOriginalFileAndLine() throws {
        try write("broken.h", "#pragma once\n\nconstant int kBroken = undefined_symbol;\n")
        try write("user.metal", "#include <metal_stdlib>\n#include \"broken.h\"\nkernel void k() {}\n")
        let lib = try ShaderLibrary(device: MTLCreateSystemDefaultDevice()!, directory: dir)
        XCTAssertThrowsError(try lib.library(file: "user.metal")) { error in
            let text = "\(error)"
            XCTAssertTrue(text.contains("user.metal"), text)
            XCTAssertTrue(text.contains("broken.h:3:"), "error should point at broken.h line 3: \(text)")
        }
    }

    func testMissingIncludeAndCycle() throws {
        try write("missing.metal", "#include \"nope.h\"\n")
        try write("a.h", "#include \"b.h\"\n")
        try write("b.h", "#include \"a.h\"\n")
        try write("cycle.metal", "#include \"a.h\"\n")
        let lib = try ShaderLibrary(device: MTLCreateSystemDefaultDevice()!, directory: dir)
        XCTAssertThrowsError(try lib.preprocess(file: "missing.metal")) { error in
            XCTAssertTrue("\(error)".contains("missing.metal:1"), "\(error)")
        }
        XCTAssertThrowsError(try lib.preprocess(file: "cycle.metal")) { error in
            XCTAssertTrue("\(error)".contains("cycle"), "\(error)")
        }
    }

    func testFunctionNotFoundListsAvailableFunctions() throws {
        try write("f.metal", "#include <metal_stdlib>\nkernel void present_kernel() {}\n")
        let lib = try ShaderLibrary(device: MTLCreateSystemDefaultDevice()!, directory: dir)
        XCTAssertThrowsError(try lib.computePipeline(file: "f.metal", function: "absent")) { error in
            XCTAssertTrue("\(error)".contains("present_kernel"), "\(error)")
        }
        // Pipelines are cached.
        let a = try lib.computePipeline(file: "f.metal", function: "present_kernel")
        let b = try lib.computePipeline(file: "f.metal", function: "present_kernel")
        XCTAssertTrue(a === b)
    }
}
