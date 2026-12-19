import Foundation
import Metal
import simd

/// Stage 2 of the article: direct lighting of the G-buffer.
///
/// For each opaque pixel: the moon (a directional light with the moon's real
/// angular size, cascaded PCSS shadows) plus every area light in the pixel's
/// cluster. Area lights use linearly transformed cosines (AreaLights.h):
/// rect, disk, spot, sphere and tube lights become polygons, integrated
/// analytically against the GGX lobe and the diffuse lobe, unshadowed; each
/// light's visibility (Shadows.h, tinted by coloured glass) is multiplied in
/// afterwards. Rect lights can carry a texture, prefiltered here.
///
/// Inputs:  depth, gbufferAlbedo, gbufferNormal, gbufferMaterial, scene area
///          lights, environment (moon), lightClusterGrid/Indices, shadow maps.
/// Outputs: directDiffuse (diffuse radiance, albedo applied), directSpecular,
///          shadowMask (r = moon visibility, luminance of it when tinted),
///          and the `lightingResources` argument buffer that forward passes
///          bind to light surfaces the same way (LightingResources.h).
///
/// Debug: set `mode` (or `Renderer.diagnostics.lighting`) to
/// `.reference(samples:)` to replace the LTC evaluation with a Monte Carlo
/// integration of the same lights, and to `.unshadowed` to render LTC
/// without shadows, for comparing the two.
public final class DeferredLightingPass: RenderPass {
    public let name = "DeferredLighting"
    public var isEnabled = true

    public enum Mode: Equatable, Sendable {
        case normal
        /// LTC without shadow maps (to compare against `reference`).
        case unshadowed
        /// Monte Carlo integration of every area light, `samples` per light per pixel, no shadows.
        case reference(samples: Int)
    }

    /// `.normal` follows `RenderDiagnostics.lighting`; any other value wins over it.
    public var mode: Mode = .normal

    /// Light textures are prefiltered into layers of this size.
    static let lightTextureSize = 256
    static let lightTextureMips = 9

    private let context: RenderContext
    private let kernel: ComputeKernel
    private let shadowKernel: ComputeKernel
    private let referenceKernel: ComputeKernel
    private let prefilterBase: ComputeKernel
    private let prefilterDown: ComputeKernel
    let ltcMatrix: MTLTexture
    let ltcAmplitude: MTLTexture

    // Prefiltered rect-light textures.
    private var lightTextures: MTLTexture
    private var lightTextureLayers: MTLBuffer
    private var lightTextureLayerCount = 0
    private var prefilteredSources: [Int: Int] = [:]       // scene texture index -> layer
    private weak var prefilteredScene: SceneGPU?
    private weak var translucentScene: SceneGPU?
    private var hasTranslucentCasters = false

    // Stand-ins when a producer's resources are missing (custom pass lists):
    // without LightClusterPass no area light is lit, without ShadowPass
    // nothing is shadowed.
    private let dummyDepth: MTLTexture
    private let dummyDepthArray: MTLTexture
    private let dummyColor: MTLTexture
    private let dummyColorArray: MTLTexture
    private let dummyBuffer: MTLBuffer

    private let residency: MTLResidencySet
    private var residentIDs = Set<ObjectIdentifier>()
    private var residentTextureIDs: [ObjectIdentifier] = []

    public init(context: RenderContext) throws {
        self.context = context
        kernel = try ComputeKernel(context, file: "DeferredLighting.metal", function: "deferred_lighting")
        shadowKernel = try ComputeKernel(context, file: "DeferredLighting.metal", function: "deferred_shadows")
        referenceKernel = try ComputeKernel(context, file: "DeferredLighting.metal", function: "deferred_lighting_reference")
        prefilterBase = try ComputeKernel(context, file: "DeferredLighting.metal", function: "light_texture_prefilter_base")
        prefilterDown = try ComputeKernel(context, file: "DeferredLighting.metal", function: "light_texture_prefilter_down")
        (ltcMatrix, ltcAmplitude) = try Self.makeLTCTextures(context)

        func texture(_ format: MTLPixelFormat, _ type: MTLTextureType, _ label: String) throws -> MTLTexture {
            let d = MTLTextureDescriptor()
            d.pixelFormat = format
            d.textureType = type
            d.width = 1
            d.height = 1
            d.usage = [.shaderRead, .renderTarget]
            d.storageMode = .private
            return try context.makeTexture(d, label: label)
        }
        dummyDepth = try texture(.depth32Float, .type2D, "DeferredLighting.dummyDepth")
        dummyDepthArray = try texture(.depth32Float, .type2DArray, "DeferredLighting.dummyDepthArray")
        dummyColor = try texture(.rgba8Unorm, .type2D, "DeferredLighting.dummyColor")
        dummyColorArray = try texture(.rgba8Unorm, .type2DArray, "DeferredLighting.dummyColorArray")
        // Zeros, as large as anything it stands in for: an empty cluster grid
        // (every count 0, so the index list is never read), no local shadow
        // entries (atlasRect.z = 0: "not rendered"), shadow data with
        // params.w = 0 (off).
        let standInLength = max(NFConstants.clusterCount * MemoryLayout<NFClusterEntry>.stride,
                                ShadowPass.maxLocalShadows * MemoryLayout<NFLocalShadow>.stride,
                                MemoryLayout<NFShadowData>.stride, 4096)
        dummyBuffer = try context.makeBuffer(length: standInLength, label: "DeferredLighting.dummyBuffer")
        memset(dummyBuffer.contents(), 0, dummyBuffer.length)
        lightTextures = try texture(.rgba16Float, .type2DArray, "DeferredLighting.noLightTextures")
        lightTextureLayers = try context.makeBuffer(length: 16, label: "DeferredLighting.lightTextureLayers")

        let desc = MTLResidencySetDescriptor()
        desc.label = "DeferredLighting"
        desc.initialCapacity = 64
        residency = try context.device.makeResidencySet(descriptor: desc)
        context.commandQueue.addResidencySet(residency)
    }

    deinit {
        context.commandQueue.removeResidencySet(residency)
    }

    /// Shadow visibility per pixel, written by `deferred_shadows` and read by
    /// `deferred_lighting`: RGBA8, 4 slices; the moon in slice 0 channel 0,
    /// shadow slot s in channel s + 1 (DeferredLighting.metal).
    public static let visibilityKey: TextureKey = "lighting.shadowVisibility"
    /// Per-frame light index -> shadow slot (-1: none).
    static let slotsKey: BufferKey = "lighting.shadowSlots"
    /// Shadowed lights that get their own visibility channel (and contact
    /// shadows); the lighting kernel samples the shadow maps of any beyond
    /// this itself.
    public static let maxShadowSlots = 15
    static let visibilitySlices = 4
    /// Lights with an entry in the slot buffer; the kernels treat lights past
    /// `Params.slotCount` as having no slot.
    static let maxSlotLights = 4096

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(.lightingResources, BufferSpec(length: MemoryLayout<LightingResourcesGPU>.stride, perFrame: true))
        let scale: Float = resources.settings.shadows.halfResolutionVisibility ? 0.5 : 1
        try resources.register(Self.visibilityKey, TextureSpec(.rgba8Unorm, .render(scale), kind: .texture2DArray(layers: Self.visibilitySlices),
                                                               usage: [.shaderRead, .shaderWrite], clear: .one))
        try resources.register(Self.slotsKey, BufferSpec(length: Self.maxSlotLights * 4, perFrame: true))
    }

    private struct Params {
        var shadows: UInt32
        var referenceSamples: UInt32
        var terms: UInt32 = 0xFFFF_FFFF
        var visScale: UInt32 = 1
        var visSlices: UInt32 = 1
        var contactLength: Float = 0
        var contactBudget: UInt32 = 1
        /// Entries written to the slot buffer; lights from here on have no slot.
        var slotCount: UInt32 = 0
        var directionalContact: UInt32 = 0
        var pad0: UInt32 = 0, pad1: UInt32 = 0, pad2: UInt32 = 0
    }

    /// Statistics of the last frame (tests, tuning).
    public struct Stats: Equatable {
        /// Lights with a shadow map (published by ShadowPass).
        public var shadowedLights = 0
        /// Of those, lights with a visibility slot (at most `maxShadowSlots`).
        public var slottedLights = 0
        /// Shadowed lights without a slot: the lighting kernel samples their
        /// shadow maps itself (no contact shadows).
        public var unslottedLights = 0
    }
    public private(set) var lastStats = Stats()

    /// Gives the `maxShadowSlots` shadowed lights that matter most on screen
    /// a slot (0, 1, 2...): brightness times emitting area over the squared
    /// distance to the camera, halved for lights outside the view. Returns
    /// how many slots are in use.
    private func writeShadowSlots(_ frame: FrameContext) -> Int {
        let count = min(frame.scene.areaLightCount, Self.maxSlotLights)
        let out = frame.buffer(Self.slotsKey).contents().bindMemory(to: Int32.self, capacity: Self.maxSlotLights)
        let lights = frame.scene.areaLightBuffer.contents().bindMemory(to: NFAreaLight.self, capacity: max(1, frame.scene.areaLightCount))
        let model = frame.sceneModel.areaLights
        let camera = frame.camera.position
        let frustum = frame.visibility.frustum
        var shadowed: [(importance: Float, light: Int)] = []
        var total = 0
        for i in 0..<frame.scene.areaLightCount where lights[i].shadowIndex >= 0 {
            total += 1
            guard i < count else { continue }
            var importance: Float = 0
            if i < model.count {
                let l = model[i]
                let p = l.transform.translation
                let d2 = max(simd_length_squared(p - camera), 0.25)
                importance = l.luminance * max(l.color.max(), 1e-3) * l.area / d2
                if !frustum.intersects(sphereCenter: p, radius: ShadowPass.penumbraSize(l)) { importance *= 0.5 }
            }
            shadowed.append((importance, i))
        }
        for i in 0..<count { out[i] = -1 }
        shadowed.sort { $0.importance > $1.importance || ($0.importance == $1.importance && $0.light < $1.light) }
        let used = min(shadowed.count, Self.maxShadowSlots)
        for (slot, s) in shadowed.prefix(used).enumerated() { out[s.light] = Int32(slot) }
        lastStats = Stats(shadowedLights: total, slottedLights: used, unslottedLights: total - used)
        return used
    }

    public func execute(frame: FrameContext) throws {
        try updateLightTextures(frame)
        writeLightingResources(frame)
        let r = frame.resources
        let size = r.renderSize
        let shadows: Bool
        let samples: Int
        let mode = self.mode == .normal ? frame.diagnostics.lighting : self.mode
        switch mode {
        case .normal: shadows = true; samples = 0
        case .unshadowed: shadows = false; samples = 0
        case .reference(let n): shadows = false; samples = n
        }
        let s = frame.settings.shadows
        // Profiling: RenderDiagnostics.lightingTerms turns parts of the kernels off.
        var params = Params(shadows: shadows ? 1 : 0, referenceSamples: UInt32(samples), terms: frame.diagnostics.lightingTerms)
        if case .reference = mode {
            lastStats = Stats()
            try referenceKernel.dispatch(frame, width: size.x, height: size.y) { enc in
                enc.setTextures([r.texture(.depth), r.texture(.gbufferAlbedo), r.texture(.gbufferNormal), r.texture(.gbufferMaterial),
                                 r.texture(.directDiffuse), r.texture(.directSpecular), r.texture(.shadowMask)], startingAt: 0)
                enc.setBuffer(frame.buffer(.lightingResources), offset: 0, index: NFBufferIndex.pass)
                enc.setValue(params, index: NFBufferIndex.pass + 1)
            }
            return
        }
        let slotsUsed = writeShadowSlots(frame)
        params.slotCount = UInt32(min(frame.scene.areaLightCount, Self.maxSlotLights))
        let vis = r.texture(Self.visibilityKey)
        params.visScale = s.halfResolutionVisibility ? 2 : 1
        let visSize = r.validSize(Self.visibilityKey)
        params.visSlices = UInt32((slotsUsed + 1 + 3) / 4)
        params.contactLength = s.contactShadows ? s.contactShadowLength : 0
        params.directionalContact = s.contactShadows && s.directionalContactShadows ? 1 : 0
        let slots = frame.buffer(Self.slotsKey)
        if shadows {
            try shadowKernel.dispatch(frame, width: visSize.x, height: visSize.y) { enc in
                enc.setTextures([r.texture(.depth), r.texture(.gbufferAlbedo), r.texture(.gbufferNormal), vis], startingAt: 0)
                enc.setBuffer(frame.buffer(.lightingResources), offset: 0, index: NFBufferIndex.pass)
                enc.setValue(params, index: NFBufferIndex.pass + 1)
                enc.setBuffer(slots, offset: 0, index: NFBufferIndex.pass + 2)
            }
        }
        try kernel.dispatch(frame, width: size.x, height: size.y) { enc in
            enc.setTextures([r.texture(.depth), r.texture(.gbufferAlbedo), r.texture(.gbufferNormal), r.texture(.gbufferMaterial),
                             r.texture(.directDiffuse), r.texture(.directSpecular), r.texture(.shadowMask), vis], startingAt: 0)
            enc.setBuffer(frame.buffer(.lightingResources), offset: 0, index: NFBufferIndex.pass)
            enc.setValue(params, index: NFBufferIndex.pass + 1)
            enc.setBuffer(slots, offset: 0, index: NFBufferIndex.pass + 2)
        }
    }

    /// Disabled: no direct light, moon fully visible, but the lighting
    /// resources stay valid for forward passes.
    public func writeNeutral(frame: FrameContext) throws {
        try updateLightTextures(frame)
        writeLightingResources(frame)
        let r = frame.resources
        let rp = MTLRenderPassDescriptor()
        for (i, (key, value)) in [(TextureKey.directDiffuse, 0.0), (.directSpecular, 0.0), (.shadowMask, 1.0)].enumerated() {
            rp.colorAttachments[i].texture = r.texture(key)
            rp.colorAttachments[i].loadAction = .clear
            rp.colorAttachments[i].storeAction = .store
            rp.colorAttachments[i].clearColor = MTLClearColor(red: value, green: value, blue: value, alpha: value)
        }
        try frame.makeRenderEncoder(rp, "neutral").endEncoding()
    }

    // MARK: - Lighting resources argument buffer

    private func writeLightingResources(_ frame: FrameContext) {
        let r = frame.resources
        func id(_ t: MTLTexture) -> UInt64 { unsafeBitCast(t.gpuResourceID, to: UInt64.self) }
        let cascades = r.textureIfPresent(.shadowCascades) ?? dummyDepthArray
        let cascadeTint = r.textureIfPresent(ShadowPass.cascadeTintKey) ?? dummyColorArray
        let cascadeTintDepth = r.textureIfPresent(ShadowPass.cascadeTintDepthKey) ?? dummyDepthArray
        let atlas = r.textureIfPresent(.shadowAtlas) ?? dummyDepth
        let atlasTint = r.textureIfPresent(ShadowPass.atlasTintKey) ?? dummyColor
        let atlasTintDepth = r.textureIfPresent(ShadowPass.atlasTintDepthKey) ?? dummyDepth
        let grid = r.bufferIfPresent(.lightClusterGrid) ?? dummyBuffer
        let indices = r.bufferIfPresent(.lightClusterIndices) ?? dummyBuffer
        let shadowData = r.bufferIfPresent(.shadowData)
        let localShadows = r.bufferIfPresent(.localShadows) ?? dummyBuffer

        var g = LightingResourcesGPU()
        g.ltcMatrix = id(ltcMatrix)
        g.ltcAmplitude = id(ltcAmplitude)
        g.lightTextures = id(lightTextures)
        g.lightTextureLayers = lightTextureLayers.gpuAddress
        g.clusterGrid = grid.gpuAddress
        g.clusterIndices = indices.gpuAddress
        g.shadowCascades = id(cascades)
        g.cascadeTint = id(cascadeTint)
        g.cascadeTintDepth = id(cascadeTintDepth)
        g.shadowAtlas = id(atlas)
        g.atlasTint = id(atlasTint)
        g.atlasTintDepth = id(atlasTintDepth)
        g.shadowData = (shadowData ?? dummyBuffer).gpuAddress
        g.localShadows = localShadows.gpuAddress
        g.lightTextureLayerCount = UInt32(lightTextureLayerCount)
        var flags: UInt32 = 0
        if shadowData != nil && frame.settings.shadows.enabled {
            flags |= LightingResourcesGPU.flagShadows
            // Tint lookups only when something translucent casts shadows.
            if translucentScene !== frame.scene {
                translucentScene = frame.scene
                hasTranslucentCasters = ShadowPass.hasTranslucentCasters(scene: frame.scene, model: frame.sceneModel)
            }
            if hasTranslucentCasters { flags |= LightingResourcesGPU.flagTranslucency }
            if frame.settings.shadows.pcss { flags |= LightingResourcesGPU.flagPCSS }
        }
        g.flags = flags
        frame.buffer(.lightingResources).contents().storeBytes(of: g, as: LightingResourcesGPU.self)

        let textures: [MTLTexture] = [ltcMatrix, ltcAmplitude, lightTextures, cascades, cascadeTint, cascadeTintDepth, atlas, atlasTint, atlasTintDepth]
        let buffers: [MTLBuffer] = [lightTextureLayers, grid, indices, shadowData ?? dummyBuffer, localShadows]
        keepResident(textures: textures, buffers: buffers)
        frame.useIndirectResources(textures: textures, buffers: buffers)
    }

    /// Everything the argument buffer points to must be resident. Textures
    /// change only on resize (rebuild the set then); per-frame buffer copies
    /// are added as they show up.
    private func keepResident(textures: [MTLTexture], buffers: [MTLBuffer]) {
        let textureIDs = textures.map { ObjectIdentifier($0) }
        var changed = false
        if textureIDs != residentTextureIDs {
            residency.removeAllAllocations()
            residentIDs.removeAll()
            residentTextureIDs = textureIDs
            for t in textures where residentIDs.insert(ObjectIdentifier(t)).inserted { residency.addAllocation(t) }
            changed = true
        }
        for b in buffers where residentIDs.insert(ObjectIdentifier(b)).inserted {
            residency.addAllocation(b)
            changed = true
        }
        if changed {
            residency.commit()
            residency.requestResidency()
        }
    }

    // MARK: - Light textures

    /// Prefilters the emission texture of every rect light into a layer of
    /// `lightTextures` (Heitz et al. 2016, 5.3): the texture in the middle 75%
    /// with a stretched border, each mip a wider Gaussian blur.
    private func updateLightTextures(_ frame: FrameContext) throws {
        var wanted = Set<Int>()
        for light in frame.sceneModel.areaLights {
            if case .rect = light.shape, let t = light.texture, t.index < frame.scene.textures.count { wanted.insert(t.index) }
        }
        let sameScene = prefilteredScene === frame.scene
        if sameScene && wanted.isSubset(of: Set(prefilteredSources.keys)) { return }
        prefilteredScene = frame.scene
        let sources = sameScene ? Set(prefilteredSources.keys).union(wanted).sorted() : wanted.sorted()

        // Layer map: one Int32 per scene texture.
        let textureCount = max(frame.scene.textures.count, 1)
        lightTextureLayers = try context.makeBuffer(length: textureCount * 4, label: "DeferredLighting.lightTextureLayers")
        let map = lightTextureLayers.contents().bindMemory(to: Int32.self, capacity: textureCount)
        for i in 0..<textureCount { map[i] = -1 }
        prefilteredSources = [:]
        for (layer, index) in sources.enumerated() {
            map[index] = Int32(layer)
            prefilteredSources[index] = layer
        }
        lightTextureLayerCount = frame.scene.textures.count

        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = .rgba16Float
        d.width = Self.lightTextureSize
        d.height = Self.lightTextureSize
        d.arrayLength = max(sources.count, 1)
        d.mipmapLevelCount = Self.lightTextureMips
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        lightTextures = try context.makeTexture(d, label: "DeferredLighting.lightTextures")
        guard !sources.isEmpty else { return }

        let enc = try frame.makeComputeEncoder("prefilterLightTextures")
        for (layer, index) in sources.enumerated() {
            let source = frame.scene.textures[index]
            var previous: MTLTexture?
            for level in 0..<Self.lightTextureMips {
                guard let view = lightTextures.makeTextureView(pixelFormat: .rgba16Float, textureType: .type2D,
                                                                levels: level..<(level + 1), slices: layer..<(layer + 1)) else {
                    throw NightfallError.resourceCreationFailed("light texture mip view")
                }
                if let previous {
                    enc.setTexture(previous, index: 0)
                    enc.setTexture(view, index: 1)
                    prefilterDown.encode(enc, width: view.width, height: view.height)
                } else {
                    enc.setTexture(source, index: 0)
                    enc.setTexture(view, index: 1)
                    prefilterBase.encode(enc, width: view.width, height: view.height)
                }
                enc.memoryBarrier(scope: .textures)
                previous = view
            }
        }
        enc.endEncoding()
    }

    // MARK: - LTC check (tests, tuning)

    /// One shading point lit by one light, for `checkLTC`.
    public struct LTCCheckCase {
        public var point: SIMD3<Float>
        public var normal: SIMD3<Float>
        /// Unit direction from the point towards the viewer.
        public var view: SIMD3<Float>
        public var roughness: Float
        public var light: AreaLight
        public init(point: SIMD3<Float>, normal: SIMD3<Float>, view: SIMD3<Float>, roughness: Float, light: AreaLight) {
            self.point = point
            self.normal = normal
            self.view = view
            self.roughness = roughness
            self.light = light
        }
    }

    /// Luminance of the light's diffuse and specular radiance, from the LTC
    /// code and from a Monte Carlo reference.
    public struct LTCCheckResult {
        public var ltcDiffuse: Float
        public var referenceDiffuse: Float
        public var ltcSpecular: Float
        public var referenceSpecular: Float
    }

    /// Evaluates each case on the GPU twice: with the LTC code the renderer
    /// uses (`nf_eval_area_light_ltc`) and by integrating the same BRDF over
    /// the light with 65,536 random samples. White surface, f0 = 1, no
    /// shadows, untextured lights.
    public static func checkLTC(context: RenderContext, cases: [LTCCheckCase]) throws -> [LTCCheckResult] {
        struct GPUCase {
            var position: SIMD4<Float>
            var normal: SIMD4<Float>
            var view: SIMD4<Float>
            var light: NFAreaLight
        }
        guard !cases.isEmpty else { return [] }
        let kernel = try ComputeKernel(context, file: "DeferredLighting.metal", function: "lighting_test_ltc_vs_reference")
        let (matrix, amplitude) = try makeLTCTextures(context)
        var resources = LightingResourcesGPU()
        resources.ltcMatrix = unsafeBitCast(matrix.gpuResourceID, to: UInt64.self)
        resources.ltcAmplitude = unsafeBitCast(amplitude.gpuResourceID, to: UInt64.self)
        let gpuCases = cases.map { c -> GPUCase in
            var light = c.light.gpu
            light.textureIndex = -1
            return GPUCase(position: SIMD4(c.point, c.roughness), normal: SIMD4(c.normal, 0), view: SIMD4(c.view, 0), light: light)
        }
        let caseBuffer = try context.makeBuffer(array: gpuCases, label: "LTCCheck.cases")
        let results = try context.makeBuffer(length: cases.count * 16, label: "LTCCheck.results")
        let resourceBuffer = try context.makeBuffer(array: [resources], label: "LTCCheck.resources")
        let dummyScene = try context.makeBuffer(length: 4096, label: "LTCCheck.scene")
        let cb = try context.makeCommandBuffer(label: "LTCCheck")
        guard let enc = cb.makeComputeCommandEncoder() else { throw NightfallError.resourceCreationFailed("LTCCheck encoder") }
        enc.setBuffer(caseBuffer, offset: 0, index: 0)
        enc.setBuffer(dummyScene, offset: 0, index: Int(NFBufferIndex.scene))
        enc.setBuffer(resourceBuffer, offset: 0, index: 2)
        var count = UInt32(cases.count)
        enc.setBytes(&count, length: 4, index: 3)
        enc.setBuffer(results, offset: 0, index: 4)
        enc.useResource(matrix, usage: .read)
        enc.useResource(amplitude, usage: .read)
        kernel.encode(enc, width: cases.count)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw NightfallError.unsupported("LTC check failed: \(error)") }
        let values = results.contents().bindMemory(to: SIMD4<Float>.self, capacity: cases.count)
        return (0..<cases.count).map {
            LTCCheckResult(ltcDiffuse: values[$0].x, referenceDiffuse: values[$0].y, ltcSpecular: values[$0].z, referenceSpecular: values[$0].w)
        }
    }

    // MARK: - LTC tables

    static func makeLTCTextures(_ context: RenderContext) throws -> (MTLTexture, MTLTexture) {
        let n = LTCTables.size
        func decode(_ base64: String) throws -> [Float] {
            guard let data = Data(base64Encoded: base64), data.count == n * n * 4 * 4 else {
                throw NightfallError.resourceCreationFailed("LTC table (corrupt data)")
            }
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        let filterable32 = context.device.supports32BitFloatFiltering
        func make(_ values: [Float], label: String) throws -> MTLTexture {
            let d = MTLTextureDescriptor()
            d.pixelFormat = filterable32 ? .rgba32Float : .rgba16Float
            d.width = n
            d.height = n
            d.usage = [.shaderRead]
            d.storageMode = .shared
            let t = try context.makeTexture(d, label: label)
            let region = MTLRegionMake2D(0, 0, n, n)
            if filterable32 {
                values.withUnsafeBytes { t.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n * 16) }
            } else {
                let halves = values.map { Float16($0) }
                halves.withUnsafeBytes { t.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n * 8) }
            }
            return t
        }
        return (try make(decode(LTCTables.matrixBase64), label: "LTC.matrix"),
                try make(decode(LTCTables.amplitudeBase64), label: "LTC.amplitude"))
    }
}

/// Swift mirror of `NFLightingResources` (LightingResources.h): resource IDs
/// and GPU addresses, 128 bytes.
public struct LightingResourcesGPU {
    public static let flagShadows: UInt32 = 1 << 0
    public static let flagPCSS: UInt32 = 1 << 1
    public static let flagTranslucency: UInt32 = 1 << 2

    var ltcMatrix: UInt64 = 0
    var ltcAmplitude: UInt64 = 0
    var lightTextures: UInt64 = 0
    var lightTextureLayers: UInt64 = 0
    var clusterGrid: UInt64 = 0
    var clusterIndices: UInt64 = 0
    var shadowCascades: UInt64 = 0
    var cascadeTint: UInt64 = 0
    var cascadeTintDepth: UInt64 = 0
    var shadowAtlas: UInt64 = 0
    var atlasTint: UInt64 = 0
    var atlasTintDepth: UInt64 = 0
    var shadowData: UInt64 = 0
    var localShadows: UInt64 = 0
    var lightTextureLayerCount: UInt32 = 0
    var flags: UInt32 = 0
    var pad0: UInt32 = 0
    var pad1: UInt32 = 0
}
