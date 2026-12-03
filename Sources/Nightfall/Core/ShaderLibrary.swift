import Foundation
import Metal

/// Function constant values for specialising a shader function.
public struct FunctionConstants: Hashable {
    public enum Value: Hashable {
        case bool(Bool)
        case int(Int32)
        case uint(UInt32)
        case float(Float)
    }

    public var values: [Int: Value]

    public init(_ values: [Int: Value] = [:]) { self.values = values }

    public var isEmpty: Bool { values.isEmpty }

    func metalValues() -> MTLFunctionConstantValues {
        let result = MTLFunctionConstantValues()
        for (index, value) in values {
            switch value {
            case .bool(var v): result.setConstantValue(&v, type: .bool, index: index)
            case .int(var v): result.setConstantValue(&v, type: .int, index: index)
            case .uint(var v): result.setConstantValue(&v, type: .uint, index: index)
            case .float(var v): result.setConstantValue(&v, type: .float, index: index)
            }
        }
        return result
    }
}

/// How a colour attachment blends with what is already there.
public enum BlendMode: Hashable, Sendable {
    case opaque
    /// dst + src (light accumulation).
    case additive
    /// src.a * src + (1 - src.a) * dst.
    case alpha
    /// src + (1 - src.a) * dst.
    case premultipliedAlpha
    /// src * dst (transmittance).
    case multiply
}

/// Everything needed to build (and cache) a render pipeline. All vertex data
/// is pulled from buffers, so there is no vertex descriptor.
public struct RenderPipelineDescription: Hashable {
    public var file: String
    public var vertexFunction: String
    public var fragmentFunction: String?
    public var colorFormats: [MTLPixelFormat]
    public var blending: [BlendMode]
    /// Per-attachment write masks (`MTLColorWriteMask.rawValue`); missing entries mean `.all`.
    public var writeMasks: [UInt]
    public var depthFormat: MTLPixelFormat
    public var stencilFormat: MTLPixelFormat
    public var sampleCount: Int
    public var constants: FunctionConstants
    public var topology: MTLPrimitiveTopologyClass
    public var label: String?

    public init(file: String, vertex: String, fragment: String?,
                colorFormats: [MTLPixelFormat], blending: [BlendMode] = [], writeMasks: [UInt] = [],
                depthFormat: MTLPixelFormat = .invalid, stencilFormat: MTLPixelFormat = .invalid,
                sampleCount: Int = 1, constants: FunctionConstants = .init(),
                topology: MTLPrimitiveTopologyClass = .triangle, label: String? = nil) {
        self.file = file
        self.vertexFunction = vertex
        self.fragmentFunction = fragment
        self.colorFormats = colorFormats
        self.blending = blending
        self.writeMasks = writeMasks
        self.depthFormat = depthFormat
        self.stencilFormat = stencilFormat
        self.sampleCount = sampleCount
        self.constants = constants
        self.topology = topology
        self.label = label
    }
}

/// Loads `.metal` and `.h` sources, resolves `#include "…"` itself, compiles at
/// runtime and caches libraries and pipeline states.
///
/// Each `.metal` file is its own translation unit. Quoted includes are resolved
/// relative to the shader directory (subfolders allowed). A header with an
/// include guard (`#ifndef X` / `#define X` as its first directives) or
/// `#pragma once` is inlined at most once per translation unit. `#line`
/// directives are emitted so compiler errors name the original file and line.
public final class ShaderLibrary {
    public let device: MTLDevice
    public let directory: URL

    private var libraries: [String: MTLLibrary] = [:]
    private var computeCache: [ComputeKey: MTLComputePipelineState] = [:]
    private var renderCache: [RenderPipelineDescription: MTLRenderPipelineState] = [:]
    private var sourceCache: [String: String] = [:]
    private let lock = NSRecursiveLock()

    private struct ComputeKey: Hashable {
        var file: String
        var function: String
        var constants: FunctionConstants
    }

    public init(device: MTLDevice, directory: URL? = nil) throws {
        self.device = device
        if let directory {
            self.directory = directory
        } else if let env = ProcessInfo.processInfo.environment["NIGHTFALL_SHADER_DIR"], !env.isEmpty {
            self.directory = URL(fileURLWithPath: env, isDirectory: true)
        } else if let bundled = Bundle.module.url(forResource: "Shaders", withExtension: nil) {
            self.directory = bundled
        } else {
            throw NightfallError.shaderDirectoryNotFound("Shaders/ in \(Bundle.module.bundlePath)")
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: self.directory.path, isDirectory: &isDir), isDir.boolValue else {
            throw NightfallError.shaderDirectoryNotFound(self.directory.path)
        }
    }

    /// All `.metal` files (relative paths), sorted.
    public var shaderFiles: [String] { files(withExtension: "metal") }

    /// All `.h` files (relative paths), sorted.
    public var headerFiles: [String] { files(withExtension: "h") }

    private func files(withExtension ext: String) -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        let base = directory.standardizedFileURL.path
        var result: [String] = []
        for case let url as URL in enumerator where url.pathExtension == ext {
            var path = url.standardizedFileURL.path
            if path.hasPrefix(base) { path.removeFirst(base.count) }
            while path.hasPrefix("/") { path.removeFirst() }
            result.append(path)
        }
        return result.sorted()
    }

    /// Drops every cached library and pipeline (for live shader editing with
    /// `NIGHTFALL_SHADER_DIR`). Passes holding pipeline states keep the old ones
    /// until they rebuild them.
    public func invalidate() {
        lock.lock(); defer { lock.unlock() }
        libraries.removeAll()
        computeCache.removeAll()
        renderCache.removeAll()
        sourceCache.removeAll()
    }

    // MARK: - Preprocessing

    /// Returns the translation unit for `file` with all quoted includes inlined.
    public func preprocess(file: String) throws -> String {
        lock.lock(); defer { lock.unlock() }
        if let cached = sourceCache[file] { return cached }
        var state = IncludeState()
        var output = ""
        try expand(file: file, includedFrom: nil, line: 0, state: &state, output: &output)
        sourceCache[file] = output
        return output
    }

    private struct IncludeState {
        var onceFiles: Set<String> = []   // #pragma once files already inlined
        var definedGuards: Set<String> = []
        var stack: [String] = []
    }

    private func readSource(_ file: String) throws -> String {
        let url = directory.appendingPathComponent(file)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw NightfallError.shaderNotFound(file)
        }
        return text
    }

    /// Detects `#ifndef X` followed by `#define X` as the first two directives.
    private static func includeGuard(in lines: [Substring]) -> String? {
        var directives: [String] = []
        var inBlockComment = false
        for raw in lines {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if inBlockComment {
                if let end = line.range(of: "*/") { line = String(line[end.upperBound...]); inBlockComment = false } else { continue }
            }
            if line.hasPrefix("/*") {
                if let end = line.range(of: "*/") { line = String(line[end.upperBound...]).trimmingCharacters(in: .whitespaces) } else { inBlockComment = true; continue }
            }
            if line.isEmpty || line.hasPrefix("//") { continue }
            directives.append(line)
            if directives.count == 2 { break }
        }
        guard directives.count == 2 else { return nil }
        let first = directives[0].split(whereSeparator: { $0 == " " || $0 == "\t" })
        let second = directives[1].split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard first.count >= 2, second.count >= 2,
              first[0] == "#ifndef", second[0] == "#define", first[1] == second[1] else { return nil }
        return String(first[1])
    }

    private static func quotedInclude(_ line: Substring) -> String? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard trimmed.hasPrefix("#") else { return nil }
        let afterHash = trimmed.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
        guard afterHash.hasPrefix("include") else { return nil }
        let rest = afterHash.dropFirst("include".count).drop(while: { $0 == " " || $0 == "\t" })
        guard rest.first == "\"" else { return nil }
        let body = rest.dropFirst()
        guard let close = body.firstIndex(of: "\"") else { return nil }
        return String(body[..<close])
    }

    private func expand(file: String, includedFrom: String?, line: Int, state: inout IncludeState, output: inout String) throws {
        if state.stack.contains(file) { throw NightfallError.includeCycle(state.stack + [file]) }
        if state.onceFiles.contains(file) { return }
        let text: String
        do {
            text = try readSource(file)
        } catch {
            if let includedFrom { throw NightfallError.includeNotFound(name: file, includedFrom: includedFrom, line: line) }
            throw error
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if let guardName = Self.includeGuard(in: lines) {
            if state.definedGuards.contains(guardName) { return }
            state.definedGuards.insert(guardName)
        }
        state.stack.append(file)
        defer { state.stack.removeLast() }

        output += "#line 1 \"\(file)\"\n"
        let directoryOfFile = (file as NSString).deletingLastPathComponent
        for (index, line) in lines.enumerated() {
            let lineNumber = index + 1
            if let include = Self.quotedInclude(line) {
                // Resolve relative to the including file first, then the shader root.
                var candidate = directoryOfFile.isEmpty ? include : (directoryOfFile as NSString).appendingPathComponent(include)
                if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
                    candidate = include
                }
                try expand(file: candidate, includedFrom: file, line: lineNumber, state: &state, output: &output)
                output += "#line \(lineNumber + 1) \"\(file)\"\n"
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "#pragma once" {
                state.onceFiles.insert(file)
                output += "\n"
                continue
            }
            output += line
            output += "\n"
        }
    }

    // MARK: - Libraries and functions

    public static func compileOptions() -> MTLCompileOptions {
        let options = MTLCompileOptions()
        options.mathMode = .fast
        if #available(macOS 26.0, *) {
            options.languageVersion = .version4_0
        } else {
            options.languageVersion = .version3_2
        }
        return options
    }

    /// Compiles (once) and returns the library for one `.metal` file.
    public func library(file: String) throws -> MTLLibrary {
        lock.lock(); defer { lock.unlock() }
        if let library = libraries[file] { return library }
        let source = try preprocess(file: file)
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: source, options: Self.compileOptions())
        } catch {
            throw NightfallError.shaderCompilationFailed(file: file, log: Self.cleanLog(error))
        }
        library.label = file
        libraries[file] = library
        return library
    }

    private static func cleanLog(_ error: Error) -> String {
        let ns = error as NSError
        let text = (ns.userInfo[NSLocalizedDescriptionKey] as? String) ?? "\(error)"
        // Keep the useful part: errors and the lines that follow them.
        return text.split(separator: "\n").prefix(60).joined(separator: "\n")
    }

    public func function(_ name: String, file: String, constants: FunctionConstants = .init()) throws -> MTLFunction {
        let library = try self.library(file: file)
        if constants.isEmpty {
            guard let function = library.makeFunction(name: name) else {
                throw NightfallError.functionNotFound(name: name, file: file, available: library.functionNames)
            }
            return function
        }
        guard library.functionNames.contains(name) else {
            throw NightfallError.functionNotFound(name: name, file: file, available: library.functionNames)
        }
        do {
            return try library.makeFunction(name: name, constantValues: constants.metalValues())
        } catch {
            throw NightfallError.pipelineCreationFailed(name: "\(file):\(name)", reason: "\(error)")
        }
    }

    // MARK: - Pipelines

    public func computePipeline(file: String, function name: String, constants: FunctionConstants = .init()) throws -> MTLComputePipelineState {
        lock.lock(); defer { lock.unlock() }
        let key = ComputeKey(file: file, function: name, constants: constants)
        if let cached = computeCache[key] { return cached }
        let function = try self.function(name, file: file, constants: constants)
        let descriptor = MTLComputePipelineDescriptor()
        descriptor.computeFunction = function
        descriptor.label = "\(file):\(name)"
        let state: MTLComputePipelineState
        do {
            state = try device.makeComputePipelineState(descriptor: descriptor, options: [], reflection: nil)
        } catch {
            throw NightfallError.pipelineCreationFailed(name: "\(file):\(name)", reason: "\(error)")
        }
        computeCache[key] = state
        return state
    }

    public func renderPipeline(_ desc: RenderPipelineDescription) throws -> MTLRenderPipelineState {
        lock.lock(); defer { lock.unlock() }
        if let cached = renderCache[desc] { return cached }
        let name = desc.label ?? "\(desc.file):\(desc.vertexFunction)/\(desc.fragmentFunction ?? "-")"
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = name
        descriptor.vertexFunction = try function(desc.vertexFunction, file: desc.file, constants: desc.constants)
        if let fragment = desc.fragmentFunction {
            descriptor.fragmentFunction = try function(fragment, file: desc.file, constants: desc.constants)
        }
        for (i, format) in desc.colorFormats.enumerated() {
            let attachment = descriptor.colorAttachments[i]!
            attachment.pixelFormat = format
            if i < desc.writeMasks.count { attachment.writeMask = MTLColorWriteMask(rawValue: desc.writeMasks[i]) }
            let blend = i < desc.blending.count ? desc.blending[i] : .opaque
            Self.configure(attachment, blend)
        }
        descriptor.depthAttachmentPixelFormat = desc.depthFormat
        descriptor.stencilAttachmentPixelFormat = desc.stencilFormat
        descriptor.rasterSampleCount = desc.sampleCount
        descriptor.inputPrimitiveTopology = desc.topology
        let state: MTLRenderPipelineState
        do {
            state = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw NightfallError.pipelineCreationFailed(name: name, reason: "\(error)")
        }
        renderCache[desc] = state
        return state
    }

    private static func configure(_ a: MTLRenderPipelineColorAttachmentDescriptor, _ blend: BlendMode) {
        switch blend {
        case .opaque:
            a.isBlendingEnabled = false
        case .additive:
            a.isBlendingEnabled = true
            a.rgbBlendOperation = .add; a.alphaBlendOperation = .add
            a.sourceRGBBlendFactor = .one; a.destinationRGBBlendFactor = .one
            a.sourceAlphaBlendFactor = .one; a.destinationAlphaBlendFactor = .one
        case .alpha:
            a.isBlendingEnabled = true
            a.rgbBlendOperation = .add; a.alphaBlendOperation = .add
            a.sourceRGBBlendFactor = .sourceAlpha; a.destinationRGBBlendFactor = .oneMinusSourceAlpha
            a.sourceAlphaBlendFactor = .one; a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .premultipliedAlpha:
            a.isBlendingEnabled = true
            a.rgbBlendOperation = .add; a.alphaBlendOperation = .add
            a.sourceRGBBlendFactor = .one; a.destinationRGBBlendFactor = .oneMinusSourceAlpha
            a.sourceAlphaBlendFactor = .one; a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .multiply:
            a.isBlendingEnabled = true
            a.rgbBlendOperation = .add; a.alphaBlendOperation = .add
            a.sourceRGBBlendFactor = .destinationColor; a.destinationRGBBlendFactor = .zero
            a.sourceAlphaBlendFactor = .destinationAlpha; a.destinationAlphaBlendFactor = .zero
        }
    }
}
