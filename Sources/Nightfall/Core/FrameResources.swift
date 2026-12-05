import Foundation
import Metal

/// Name of a frame texture. Well-known keys live in `ResourceKeys.swift`;
/// a pass may use any other string for its private textures (prefix it with
/// the pass name, e.g. `"gi.halfResNormal"`).
public struct TextureKey: Hashable, RawRepresentable, ExpressibleByStringLiteral, CustomStringConvertible, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
}

/// Name of a frame buffer (light lists, per-frame cross-pass data).
public struct BufferKey: Hashable, RawRepresentable, ExpressibleByStringLiteral, CustomStringConvertible, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
}

/// Size of a frame texture, re-evaluated on resize.
public enum TextureSize: Equatable, Sendable {
    /// Fraction of the internal render resolution (rounded up, at least 1).
    case render(Float = 1)
    /// Fraction of the output (display) resolution.
    case output(Float = 1)
    /// Fixed size in texels, independent of resolution.
    case fixed(width: Int, height: Int)
}

public enum MipLevels: Equatable, Sendable {
    case one
    /// Full chain down to 1×1.
    case full
    /// At most this many levels (clamped to the full chain).
    case count(Int)
}

public enum TextureKind: Equatable, Sendable {
    case texture2D
    case texture2DArray(layers: Int)
    case texture3D(depth: Int)
    case cube
}

/// Value a texture holds right after it is created or recreated. Choose the
/// neutral value of the texture so readers behave when the producer is off.
public enum ClearValue: Equatable, Sendable {
    case zero
    case one
    case color(Double, Double, Double, Double)
    /// For depth formats.
    case depth(Double)
}

/// Description of a frame texture. `.renderTarget` is always added to `usage`
/// so the texture can be cleared on creation.
public struct TextureSpec: Equatable {
    public var format: MTLPixelFormat
    public var size: TextureSize
    public var kind: TextureKind
    public var mips: MipLevels
    public var usage: MTLTextureUsage
    public var clear: ClearValue

    public init(_ format: MTLPixelFormat, _ size: TextureSize = .render(), kind: TextureKind = .texture2D,
                mips: MipLevels = .one, usage: MTLTextureUsage = [.shaderRead, .shaderWrite], clear: ClearValue = .zero) {
        self.format = format
        self.size = size
        self.kind = kind
        self.mips = mips
        self.usage = usage
        self.clear = clear
    }
}

public struct BufferSpec: Equatable {
    public var length: Int
    /// One copy per frame in flight. Use this for buffers the CPU writes every
    /// frame; `buffer(_:)` returns the copy for the frame being encoded.
    public var perFrame: Bool
    public var storage: MTLStorageMode

    public init(length: Int, perFrame: Bool = false, storage: MTLStorageMode = .shared) {
        self.length = length
        self.perFrame = perFrame
        self.storage = storage
    }
}

/// Two textures that swap roles. Used for history (swapped by the renderer at
/// the end of every frame) and for intra-frame ping-pong (swapped by the pass).
public final class TexturePair {
    public private(set) var current: MTLTexture
    public private(set) var previous: MTLTexture
    /// False until a full frame has been written into `current` and swapped.
    public internal(set) var isHistoryValid = false
    /// Set by `FrameResources.discardHistory`: `current` was not written this
    /// frame, so it must not become valid history at the swap.
    var discarded = false
    /// Set by `FrameResources.markHistoryWritten`. For pairs registered with
    /// `explicitWrites`, only a frame that set it makes the history valid.
    var written = false

    init(current: MTLTexture, previous: MTLTexture) {
        self.current = current
        self.previous = previous
    }

    public func swap() {
        let t = current
        current = previous
        previous = t
    }
}

/// Named textures and buffers shared between passes, recreated on resize.
///
/// Textures are private, cleared to their spec's `clear` value when created,
/// and keep their contents between frames. Registering a key again with the
/// same spec keeps the texture; a different spec recreates it.
public final class FrameResources {
    public let context: RenderContext
    public var device: MTLDevice { context.device }

    /// This frame's render size: the valid top-left region of every
    /// render-size texture (docs/ARCHITECTURE.md, "Render-size textures").
    public private(set) var renderSize = SIMD2<Int>(1, 1)
    /// Last frame's render size: the valid region of render-size histories.
    public private(set) var previousRenderSize = SIMD2<Int>(1, 1)
    /// Size render-size textures are allocated at (at least `renderSize`):
    /// the largest render size dynamic resolution may pick, so a scale step
    /// changes only the valid region and never reallocates.
    public private(set) var renderCapacity = SIMD2<Int>(1, 1)
    public private(set) var outputSize = SIMD2<Int>(1, 1)
    /// Settings in effect; passes may read them in `resize`.
    public internal(set) var settings: RenderSettings
    /// Diagnostics in effect (`Renderer.diagnostics`); passes may read them in `resize`.
    public internal(set) var diagnostics = RenderDiagnostics()
    /// Index of the frame-in-flight slot being encoded (0 ..< NF_FRAMES_IN_FLIGHT).
    public internal(set) var frameSlot = 0

    private struct TextureEntry {
        var spec: TextureSpec
        var texture: MTLTexture
    }

    private struct PairEntry {
        var spec: TextureSpec
        var pair: TexturePair
        var currentKey: TextureKey
        var previousKey: TextureKey?   // nil for ping-pong pairs
        var autoSwap: Bool
        /// History becomes valid only in frames that call `markHistoryWritten`.
        var explicitWrites = false
    }

    private struct BufferEntry {
        var spec: BufferSpec
        var buffers: [MTLBuffer]
    }

    private var textures: [TextureKey: TextureEntry] = [:]
    private var pairs: [TextureKey: PairEntry] = [:]          // keyed by currentKey
    private var pairAliases: [TextureKey: TextureKey] = [:]   // previousKey -> currentKey
    private var external: [TextureKey: MTLTexture] = [:]
    private var buffers: [BufferKey: BufferEntry] = [:]
    private var mipViews: [MipViewKey: MTLTexture] = [:]
    private var pendingClears: [(MTLTexture, ClearValue)] = []

    private struct MipViewKey: Hashable {
        var texture: ObjectIdentifier
        var level: Int
        var slice: Int
    }

    init(context: RenderContext, settings: RenderSettings) {
        self.context = context
        self.settings = settings
    }

    // MARK: Sizes

    /// Sets this frame's sizes. Textures are recreated only when their
    /// allocated size changes: render-size ones when `capacity` changes,
    /// output-size ones when `output` changes. Moving `render` inside the
    /// capacity recreates nothing (dynamic resolution steps).
    func setSizes(render: SIMD2<Int>, capacity: SIMD2<Int>, output: SIMD2<Int>) throws {
        let capacity = SIMD2(max(capacity.x, render.x), max(capacity.y, render.y))
        let capacityChanged = capacity != renderCapacity
        let outputChanged = output != outputSize
        renderSize = render
        renderCapacity = capacity
        outputSize = output
        guard capacityChanged || outputChanged else { return }
        func affected(_ spec: TextureSpec) -> Bool {
            switch spec.size {
            case .render: return capacityChanged
            case .output: return outputChanged
            case .fixed: return false
            }
        }
        for (key, entry) in textures where affected(entry.spec) {
            textures[key] = TextureEntry(spec: entry.spec, texture: try makeTexture(key, entry.spec))
        }
        for (key, entry) in pairs where affected(entry.spec) {
            pairs[key] = try makePair(entry.spec, currentKey: entry.currentKey, previousKey: entry.previousKey, autoSwap: entry.autoSwap,
                                      explicitWrites: entry.explicitWrites)
        }
        if capacityChanged { previousRenderSize = render }
        mipViews.removeAll()
    }

    /// Called by the renderer after each frame: this frame's render size
    /// becomes the valid region of the histories.
    func endFrame() { previousRenderSize = renderSize }

    /// Allocated pixel size a spec resolves to (render-size specs use the
    /// capacity). Use `validSize(of:)` for the part that is used this frame.
    public func pixelSize(of size: TextureSize) -> SIMD2<Int> {
        switch size {
        case .render(let s): return Self.scaled(renderCapacity, s)
        case .output(let s): return Self.scaled(outputSize, s)
        case .fixed(let w, let h): return SIMD2(max(1, w), max(1, h))
        }
    }

    /// The valid region of a texture of this size this frame, from its
    /// top-left corner: `ceil(renderSize * s)` for `.render(s)`, the whole
    /// texture otherwise. Dispatch and draw over this, never over the
    /// texture's width and height.
    public func validSize(of size: TextureSize) -> SIMD2<Int> {
        if case .render(let s) = size { return Self.scaled(renderSize, s) }
        return pixelSize(of: size)
    }

    /// Last frame's valid region (for reading a history).
    public func previousValidSize(of size: TextureSize) -> SIMD2<Int> {
        if case .render(let s) = size { return Self.scaled(previousRenderSize, s) }
        return pixelSize(of: size)
    }

    /// The valid region of a registered texture (the whole texture for
    /// external and unknown ones).
    public func validSize(_ key: TextureKey) -> SIMD2<Int> {
        if let spec = spec(key), external[key] == nil { return validSize(of: spec.size) }
        let t = texture(key)
        return SIMD2(t.width, t.height)
    }

    /// The valid region of a texture this frame, found by identity, when it
    /// is a registered render-size texture (nil otherwise: use all of it).
    public func validRenderRegion(of texture: MTLTexture) -> SIMD2<Int>? {
        let id = ObjectIdentifier(texture)
        var spec: TextureSpec?
        if let e = textures.values.first(where: { ObjectIdentifier($0.texture) == id }) {
            spec = e.spec
        } else if let e = pairs.values.first(where: { ObjectIdentifier($0.pair.current) == id || ObjectIdentifier($0.pair.previous) == id }) {
            spec = e.spec
        }
        guard let spec, case .render = spec.size else { return nil }
        return validSize(of: spec.size)
    }

    static func scaled(_ base: SIMD2<Int>, _ s: Float) -> SIMD2<Int> {
        SIMD2(max(1, Int((Float(base.x) * s).rounded(.up))), max(1, Int((Float(base.y) * s).rounded(.up))))
    }

    // MARK: Registration

    /// Registers (or updates) a texture. Safe to call from every `resize`.
    public func register(_ key: TextureKey, _ spec: TextureSpec) throws {
        if let existing = textures[key], existing.spec == spec { return }
        guard pairs[key] == nil && pairAliases[key] == nil else {
            throw NightfallError.invalidResource("texture key '\(key)' is already a history/ping-pong pair")
        }
        textures[key] = TextureEntry(spec: spec, texture: try makeTexture(key, spec))
        dropMipViews()
    }

    /// Registers a history pair: `key` is written this frame, `history` holds
    /// last frame's contents. The renderer swaps all history pairs at the end of
    /// every frame. Check `isHistoryValid(key)` (or the frame's
    /// `historyInvalid` flag) before trusting `history`.
    ///
    /// By default every swap makes the history valid unless the producer
    /// called `discardHistory` that frame. With `explicitWrites`, validity is
    /// opt-in instead: only a frame in which the producer called
    /// `markHistoryWritten(key)` makes it valid, so a code path that forgets
    /// to write the pair can never leave stale contents marked valid.
    public func registerHistory(_ key: TextureKey, history: TextureKey, _ spec: TextureSpec, explicitWrites: Bool = false) throws {
        if let existing = pairs[key], existing.spec == spec, existing.previousKey == history {
            pairs[key]?.explicitWrites = explicitWrites
            return
        }
        guard textures[key] == nil && textures[history] == nil else {
            throw NightfallError.invalidResource("history keys '\(key)'/'\(history)' clash with plain textures")
        }
        pairs[key] = try makePair(spec, currentKey: key, previousKey: history, autoSwap: true, explicitWrites: explicitWrites)
        pairAliases[history] = key
        dropMipViews()
    }

    /// Registers an intra-frame ping-pong pair under `key`. Get it with
    /// `pair(_:)`, read `previous`, write `current`, call `swap()`. Not swapped
    /// by the renderer.
    public func registerPingPong(_ key: TextureKey, _ spec: TextureSpec) throws {
        if let existing = pairs[key], existing.spec == spec, existing.previousKey == nil { return }
        guard textures[key] == nil else {
            throw NightfallError.invalidResource("ping-pong key '\(key)' clashes with a plain texture")
        }
        pairs[key] = try makePair(spec, currentKey: key, previousKey: nil, autoSwap: false)
        dropMipViews()
    }

    public func unregister(_ key: TextureKey) {
        textures[key] = nil
        if let entry = pairs.removeValue(forKey: key), let prev = entry.previousKey { pairAliases[prev] = nil }
        dropMipViews()
    }

    /// Binds a texture owned by someone else (the drawable for `final`).
    public func setExternal(_ key: TextureKey, _ texture: MTLTexture?) {
        external[key] = texture
    }

    public func register(_ key: BufferKey, _ spec: BufferSpec) throws {
        if let existing = buffers[key], existing.spec == spec { return }
        let copies = spec.perFrame ? NFConstants.framesInFlight : 1
        var list: [MTLBuffer] = []
        for i in 0..<copies {
            let options: MTLResourceOptions = spec.storage == .private ? .storageModePrivate : .storageModeShared
            let buffer = try context.makeBuffer(length: spec.length, label: spec.perFrame ? "\(key)[\(i)]" : key.rawValue, options: options)
            if spec.storage == .shared { memset(buffer.contents(), 0, buffer.length) }
            list.append(buffer)
        }
        buffers[key] = BufferEntry(spec: spec, buffers: list)
    }

    // MARK: Lookup

    /// The texture for `key`. A missing key is a programming error and traps
    /// with the key name; use `textureIfPresent` for optional inputs.
    public func texture(_ key: TextureKey) -> MTLTexture {
        guard let texture = textureIfPresent(key) else {
            fatalError("Nightfall: frame texture '\(key)' is not registered. Registered: \(registeredTextureKeys.map(\.rawValue).sorted())")
        }
        return texture
    }

    public func textureIfPresent(_ key: TextureKey) -> MTLTexture? {
        if let t = external[key] { return t }
        if let e = textures[key] { return e.texture }
        if let p = pairs[key] { return p.pair.current }
        if let owner = pairAliases[key], let p = pairs[owner] { return p.pair.previous }
        return nil
    }

    public subscript(key: TextureKey) -> MTLTexture { texture(key) }

    public func spec(_ key: TextureKey) -> TextureSpec? {
        if let e = textures[key] { return e.spec }
        if let p = pairs[key] { return p.spec }
        if let owner = pairAliases[key] { return pairs[owner]?.spec }
        return nil
    }

    /// The pair for `key`, or nil when it is not a pair (tests).
    func pairIfPresent(_ key: TextureKey) -> TexturePair? {
        (pairs[key] ?? pairAliases[key].flatMap { pairs[$0] })?.pair
    }

    /// The pair registered with `registerHistory` or `registerPingPong`. A
    /// missing key is a programming error and traps with the key name.
    public func pair(_ key: TextureKey) -> TexturePair {
        guard let entry = pairs[key] ?? pairAliases[key].flatMap({ pairs[$0] }) else {
            fatalError("Nightfall: '\(key)' is not a registered texture pair")
        }
        return entry.pair
    }

    public func isHistoryValid(_ key: TextureKey) -> Bool {
        (pairs[key] ?? pairAliases[key].flatMap({ pairs[$0] }))?.pair.isHistoryValid ?? false
    }

    /// A view of one mip level (and slice) of a texture, cached until resize.
    /// Small textures have short mip chains: check `mipmapLevelCount` (a level
    /// outside the chain throws).
    public func mipView(_ key: TextureKey, level: Int, slice: Int = 0) throws -> MTLTexture {
        try mipView(texture(key), level: level, slice: slice)
    }

    public func mipView(_ texture: MTLTexture, level: Int, slice: Int = 0) throws -> MTLTexture {
        let viewKey = MipViewKey(texture: ObjectIdentifier(texture), level: level, slice: slice)
        if let view = mipViews[viewKey] { return view }
        let slices: Int
        switch texture.textureType {
        case .type2DArray: slices = texture.arrayLength
        case .typeCube: slices = 6
        case .typeCubeArray: slices = 6 * texture.arrayLength
        default: slices = 1
        }
        guard (0..<texture.mipmapLevelCount).contains(level), (0..<slices).contains(slice) else {
            throw NightfallError.invalidResource("mip \(level) slice \(slice) of \(texture.label ?? "texture"), which has \(texture.mipmapLevelCount) mips and \(slices) slices")
        }
        let type: MTLTextureType = texture.textureType == .type3D ? .type3D : .type2D
        guard let view = texture.makeTextureView(pixelFormat: texture.pixelFormat, textureType: type,
                                                 levels: level..<(level + 1), slices: slice..<(slice + 1)) else {
            throw NightfallError.resourceCreationFailed("mip view \(level) of \(texture.label ?? "texture")")
        }
        view.label = "\(texture.label ?? "texture").mip\(level)"
        mipViews[viewKey] = view
        return view
    }

    /// The buffer for `key` (this frame's copy if it is per frame). A missing
    /// key is a programming error and traps with the key name; use
    /// `bufferIfPresent` for optional inputs.
    public func buffer(_ key: BufferKey) -> MTLBuffer {
        guard let entry = buffers[key] else {
            fatalError("Nightfall: frame buffer '\(key)' is not registered. Registered: \(buffers.keys.map(\.rawValue).sorted())")
        }
        return entry.spec.perFrame ? entry.buffers[frameSlot] : entry.buffers[0]
    }

    public func bufferIfPresent(_ key: BufferKey) -> MTLBuffer? {
        guard let entry = buffers[key] else { return nil }
        return entry.spec.perFrame ? entry.buffers[frameSlot] : entry.buffers[0]
    }

    public var registeredTextureKeys: [TextureKey] {
        Array(textures.keys) + Array(pairs.keys) + Array(pairAliases.keys) + Array(external.keys)
    }

    public var registeredBufferKeys: [BufferKey] { Array(buffers.keys) }

    // MARK: Frame lifecycle

    /// Swaps every history pair and marks its history valid, except pairs
    /// discarded this frame (`discardHistory`) and `explicitWrites` pairs
    /// not marked written this frame (`markHistoryWritten`).
    public func swapHistory() {
        for entry in pairs.values where entry.autoSwap {
            entry.pair.swap()
            entry.pair.isHistoryValid = !entry.pair.discarded && (!entry.explicitWrites || entry.pair.written)
            entry.pair.discarded = false
            entry.pair.written = false
        }
    }

    /// Says that the producer of history pair `key` wrote all of it this frame
    /// (needed for pairs registered with `explicitWrites`; harmless for the
    /// others). Unknown keys are ignored.
    public func markHistoryWritten(_ key: TextureKey) {
        guard let entry = pairs[key] ?? pairAliases[key].flatMap({ pairs[$0] }) else { return }
        entry.pair.written = true
    }

    /// Marks one history pair invalid now (its producer changed how it lays
    /// out the pair, e.g. a different trace grid in the same textures). Unlike
    /// `discardHistory` this frame's write still becomes valid history.
    public func invalidateHistory(_ key: TextureKey) {
        guard let entry = pairs[key] ?? pairAliases[key].flatMap({ pairs[$0] }) else { return }
        entry.pair.isHistoryValid = false
    }

    /// Says that the producer of history pair `key` did not write it this
    /// frame (it was switched off and wrote neutral output instead), so the
    /// pair is not valid history next frame. Call it from the producer's
    /// neutral path; unknown keys are ignored.
    public func discardHistory(_ key: TextureKey) {
        guard let entry = pairs[key] ?? pairAliases[key].flatMap({ pairs[$0] }) else { return }
        entry.pair.discarded = true
        entry.pair.isHistoryValid = false
    }

    /// Marks every history as invalid (camera cut).
    public func invalidateHistory() {
        for entry in pairs.values { entry.pair.isHistoryValid = false }
    }

    /// Encodes clears for textures created since the last call.
    func encodePendingClears(_ commandBuffer: MTLCommandBuffer) {
        guard !pendingClears.isEmpty else { return }
        commandBuffer.pushDebugGroup("FrameResources.clear")
        for (texture, value) in pendingClears { Self.encodeClear(texture, value, commandBuffer) }
        commandBuffer.popDebugGroup()
        pendingClears.removeAll()
    }

    // MARK: Unused-region fill (RenderDiagnostics.unusedRegionFill)

    private var fillSources: [String: MTLTexture] = [:]

    /// Fills the part of every render-size texture outside its valid region
    /// (and of every mip level, by the pyramid rule: each level halves,
    /// rounding down) with the fill's value. History textures read this
    /// frame keep last frame's region; everything else keeps this frame's.
    func encodeUnusedRegionFill(_ commandBuffer: MTLCommandBuffer, fill: RenderDiagnostics.UnusedRegionFill, historyInvalid: Bool) {
        var jobs: [(MTLTexture, TextureSpec, SIMD2<Int>)] = []
        for entry in textures.values { jobs.append((entry.texture, entry.spec, renderSize)) }
        for entry in pairs.values {
            jobs.append((entry.pair.current, entry.spec, renderSize))
            // The previous half of a history pair holds last frame's region.
            let prev = entry.previousKey != nil && !historyInvalid ? previousRenderSize : renderSize
            jobs.append((entry.pair.previous, entry.spec, prev))
        }
        commandBuffer.pushDebugGroup("FrameResources.fillUnused")
        defer { commandBuffer.popDebugGroup() }
        jobs = jobs.filter { texture, spec, _ in
            guard case .render = spec.size else { return false }
            return texture.textureType == .type2D || texture.textureType == .type2DArray
        }
        // The fill sources first: making one encodes a clear, which cannot
        // happen while the blit encoder is open.
        var sources: [MTLPixelFormat: MTLTexture] = [:]
        for (texture, _, _) in jobs where sources[texture.pixelFormat] == nil {
            sources[texture.pixelFormat] = fillSource(texture.pixelFormat, fill: fill, commandBuffer: commandBuffer)
        }
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.label = "fillUnused"
        for (texture, spec, render) in jobs {
            guard case .render(let s) = spec.size, let source = sources[texture.pixelFormat] else { continue }
            let valid0 = Self.scaled(render, s)
            let slices = texture.textureType == .type2DArray ? texture.arrayLength : 1
            for level in 0..<texture.mipmapLevelCount {
                let w = max(1, texture.width >> level), h = max(1, texture.height >> level)
                let vw = min(w, max(1, valid0.x >> level)), vh = min(h, max(1, valid0.y >> level))
                // Right strip (full height) and bottom strip (valid width).
                var rects: [(Int, Int, Int, Int)] = []
                if vw < w { rects.append((vw, 0, w - vw, h)) }
                if vh < h { rects.append((0, vh, vw, h - vh)) }
                for (x, y, rw, rh) in rects {
                    for slice in 0..<slices {
                        blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                                  sourceSize: MTLSize(width: rw, height: rh, depth: 1),
                                  to: texture, destinationSlice: slice, destinationLevel: level,
                                  destinationOrigin: MTLOrigin(x: x, y: y, z: 0))
                    }
                }
            }
        }
        blit.endEncoding()
    }

    /// A capacity-sized texture of `format` holding the fill value (made once).
    private func fillSource(_ format: MTLPixelFormat, fill: RenderDiagnostics.UnusedRegionFill,
                            commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        let size = SIMD2(max(renderCapacity.x, 1), max(renderCapacity.y, 1))
        let key = "\(format.rawValue).\(fill.rawValue)"
        if let t = fillSources[key], t.width >= size.x, t.height >= size.y { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.x, height: size.y, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.label = "fillUnused.\(key)"
        let value: ClearValue
        let isDepth = format == .depth32Float || format == .depth16Unorm || format == .depth32Float_stencil8
        switch (fill, isDepth) {
        case (.loud, true): value = .depth(1)          // reverse-Z: nearest possible
        case (.alternate, true): value = .depth(0)     // farthest (sky)
        case (.loud, false):
            let big = Self.isFloatFormat(format) ? 60000.0 : 1.0
            let low = Self.isSnormFormat(format) ? -1.0 : 0.0
            value = .color(big, low, big, big)
        case (.alternate, false): value = .zero
        }
        Self.encodeClear(t, value, commandBuffer)
        fillSources[key] = t
        return t
    }

    private static func isFloatFormat(_ f: MTLPixelFormat) -> Bool {
        [.r16Float, .rg16Float, .rgba16Float, .r32Float, .rg32Float, .rgba32Float, .rg11b10Float, .rgb9e5Float].contains(f)
    }

    private static func isSnormFormat(_ f: MTLPixelFormat) -> Bool {
        [.r8Snorm, .rg8Snorm, .rgba8Snorm, .r16Snorm, .rg16Snorm, .rgba16Snorm].contains(f)
    }

    // MARK: Creation

    private func dropMipViews() { mipViews.removeAll() }

    private func makePair(_ spec: TextureSpec, currentKey: TextureKey, previousKey: TextureKey?, autoSwap: Bool,
                          explicitWrites: Bool = false) throws -> PairEntry {
        let a = try makeTexture(TextureKey("\(currentKey).A"), spec)
        let b = try makeTexture(TextureKey("\(currentKey).B"), spec)
        return PairEntry(spec: spec, pair: TexturePair(current: a, previous: b), currentKey: currentKey, previousKey: previousKey,
                         autoSwap: autoSwap, explicitWrites: explicitWrites)
    }

    private func makeTexture(_ key: TextureKey, _ spec: TextureSpec) throws -> MTLTexture {
        let size = pixelSize(of: spec.size)
        let d = MTLTextureDescriptor()
        d.pixelFormat = spec.format
        d.width = size.x
        d.height = size.y
        d.storageMode = .private
        d.usage = spec.usage.union(.renderTarget)
        switch spec.kind {
        case .texture2D: d.textureType = .type2D
        case .texture2DArray(let layers): d.textureType = .type2DArray; d.arrayLength = max(1, layers)
        case .texture3D(let depth): d.textureType = .type3D; d.depth = max(1, depth)
        case .cube: d.textureType = .typeCube; d.height = size.x
        }
        let fullChain = Int(log2(Double(max(d.width, d.height, d.depth)))) + 1
        switch spec.mips {
        case .one: d.mipmapLevelCount = 1
        case .full: d.mipmapLevelCount = fullChain
        case .count(let n): d.mipmapLevelCount = max(1, min(n, fullChain))
        }
        let texture = try context.makeTexture(d, label: key.rawValue)
        pendingClears.append((texture, spec.clear))
        return texture
    }

    static func encodeClear(_ texture: MTLTexture, _ value: ClearValue, _ commandBuffer: MTLCommandBuffer) {
        let isDepth = texture.pixelFormat == .depth32Float || texture.pixelFormat == .depth16Unorm
            || texture.pixelFormat == .depth32Float_stencil8
        let color: MTLClearColor
        var depth = 0.0
        switch value {
        case .zero: color = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        case .one: color = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1); depth = 1
        case .color(let r, let g, let b, let a): color = MTLClearColor(red: r, green: g, blue: b, alpha: a)
        case .depth(let d): color = MTLClearColor(red: d, green: d, blue: d, alpha: 1); depth = d
        }
        let slices: Int
        switch texture.textureType {
        case .type2DArray: slices = texture.arrayLength
        case .typeCube: slices = 6
        default: slices = 1
        }
        for level in 0..<texture.mipmapLevelCount {
            let planes = texture.textureType == .type3D ? max(1, texture.depth >> level) : 1
            for slice in 0..<slices {
                for plane in 0..<planes {
                    let rp = MTLRenderPassDescriptor()
                    if isDepth {
                        rp.depthAttachment.texture = texture
                        rp.depthAttachment.level = level
                        rp.depthAttachment.slice = slice
                        rp.depthAttachment.loadAction = .clear
                        rp.depthAttachment.storeAction = .store
                        rp.depthAttachment.clearDepth = depth
                    } else {
                        let a = rp.colorAttachments[0]!
                        a.texture = texture
                        a.level = level
                        a.slice = slice
                        a.depthPlane = plane
                        a.loadAction = .clear
                        a.storeAction = .store
                        a.clearColor = color
                    }
                    if texture.textureType == .type2DArray || texture.textureType == .typeCube {
                        rp.renderTargetArrayLength = 0
                    }
                    commandBuffer.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
                }
            }
        }
    }
}
