import Metal
import simd

public struct MaterialID: Hashable, Sendable {
    public let index: Int
    public init(_ index: Int) { self.index = index }
}

public struct TextureID: Hashable, Sendable {
    public let index: Int
    public init(_ index: Int) { self.index = index }
}

/// Shading model ids (stored in gbufferAlbedo.a). Values match `NFShadingModel`.
public enum ShadingModel: UInt32, Sendable {
    case defaultLit = 0
    case skin = 1
    /// Forward-shaded by TransparentPass.
    case glass = 2
    case water = 3
    case foliage = 4
    /// Emission only, no lighting.
    case unlitEmissive = 5
    /// Airless, dusty soil (the Moon's regolith): bright towards the light source (the
    /// opposition surge), a full moon that looks flat (lunar-Lambert), no specular highlight.
    /// `baseColor` is the directional-hemispherical albedo (the same number as a Lambert
    /// surface's; lunar maria 0.07-0.12, highlands 0.15-0.25). `metallic` and `specular` are
    /// ignored; `roughness` is not used by the BRDF (the photometric function is measured, not
    /// derived from a slope distribution) but still sets how blurry ray-traced reflections would
    /// be, and those are skipped for regolith. BRDF.h has the formula and its sources.
    case regolith = 6
}

public enum AlphaMode: UInt32, Sendable {
    case opaque = 0
    /// Alpha tested against `alphaCutoff` in the G-buffer.
    case mask = 1
    /// Drawn by TransparentPass, not the G-buffer.
    case blend = 2
}

/// Building facades: windows generated in the shader from the uv layout, so
/// a skyline does not need textures. Interpreted by the G-buffer shader
/// (cells along u and v; a seeded fraction of cells is lit).
public struct ProceduralWindows: Equatable, Sendable {
    /// Window cells per metre of uv along u and v (uvs in metres).
    public var cellsPerMetre: SIMD2<Float> = SIMD2(0.33, 0.28)
    /// Fraction of lit windows.
    public var litFraction: Float = 0.3
    public var seed: Float = 0
    /// Luminance of a lit window (nits).
    public var luminance: Float = 40
    public var color: SIMD3<Float> = SIMD3(1, 0.8, 0.55)
    /// Width of the frame between windows as a fraction of the cell.
    public var frameFraction: Float = 0.2

    public init() {}
}

/// A PBR material (metal/roughness). Emission is in nits (cd/m²).
public struct Material: Sendable {
    public var name: String
    /// Linear base colour.
    public var baseColor: SIMD3<Float> = SIMD3(0.8, 0.8, 0.8)
    public var opacity: Float = 1
    public var metallic: Float = 0
    /// Perceptual roughness [0, 1].
    public var roughness: Float = 0.5
    /// Linear emission colour (normalised) and luminance in nits.
    public var emissiveColor: SIMD3<Float> = SIMD3(1, 1, 1)
    public var emissiveLuminance: Float = 0
    public var normalScale: Float = 1
    public var occlusionStrength: Float = 1

    public var baseColorTexture: TextureID?
    public var normalTexture: TextureID?
    /// r = occlusion, g = roughness, b = metallic (multiplied with the constants).
    public var ormTexture: TextureID?
    public var emissiveTexture: TextureID?

    public var shadingModel: ShadingModel = .defaultLit
    public var alphaMode: AlphaMode = .opaque
    public var alphaCutoff: Float = 0.5
    public var doubleSided = false
    /// Tint of light passing through (glass) and how much passes.
    public var transmissionTint: SIMD3<Float> = SIMD3(1, 1, 1)
    public var transmission: Float = 0
    public var ior: Float = 1.5
    /// Use a planar mirror instead of traced reflections (ReflectionPass).
    public var planarMirror = false
    public var proceduralWindows: ProceduralWindows?
    /// Skin only (`shadingModel == .skin`): how far light spreads under the surface, in metres. This is the
    /// width of the widest lobe of the skin diffusion profile; SkinPass blurs diffuse light over about this
    /// distance. Human skin ≈ 0.012 (1.2 cm). 0 means "use `RenderSettings.skin.defaultScatterWidth`".
    /// Ignored by every other shading model. Read on the CPU per draw; it does not change `NFMaterial`.
    public var subsurfaceWidth: Float = 0

    public init(name: String, baseColor: SIMD3<Float> = SIMD3(0.8, 0.8, 0.8), metallic: Float = 0, roughness: Float = 0.5) {
        self.name = name
        self.baseColor = baseColor
        self.metallic = metallic
        self.roughness = roughness
    }

    public static func emissive(name: String, color: SIMD3<Float>, nits: Float) -> Material {
        var m = Material(name: name, baseColor: SIMD3(repeating: 0.05))
        m.emissiveColor = color
        m.emissiveLuminance = nits
        m.shadingModel = .unlitEmissive
        return m
    }

    public static func glass(name: String, tint: SIMD3<Float> = SIMD3(0.95, 0.97, 0.96), roughness: Float = 0.02) -> Material {
        var m = Material(name: name, baseColor: tint, roughness: roughness)
        m.shadingModel = .glass
        m.alphaMode = .blend
        m.opacity = 0.1
        m.transmission = 1
        m.transmissionTint = tint
        m.doubleSided = true
        return m
    }

    var gpu: NFMaterial {
        var g = NFMaterial()
        g.baseColor = SIMD4(baseColor, opacity)
        g.emissive = SIMD4(emissiveColor * emissiveLuminance, 0)
        g.transmission = SIMD4(transmissionTint, transmission)
        g.roughness = roughness
        g.metallic = metallic
        g.normalScale = normalScale
        g.occlusionStrength = occlusionStrength
        g.alphaCutoff = alphaCutoff
        g.ior = ior
        g.baseColorTexture = Int32(baseColorTexture?.index ?? -1)
        g.normalTexture = Int32(normalTexture?.index ?? -1)
        g.ormTexture = Int32(ormTexture?.index ?? -1)
        g.emissiveTexture = Int32(emissiveTexture?.index ?? -1)
        g.shadingModel = shadingModel.rawValue
        g.alphaMode = alphaMode.rawValue
        var flags: UInt32 = 0
        if doubleSided { flags |= 1 << 0 }
        if let w = proceduralWindows {
            flags |= 1 << 1
            g.windowParams = SIMD4(w.cellsPerMetre.x, w.cellsPerMetre.y, w.litFraction, w.seed)
            g.windowEmission = SIMD4(w.color * w.luminance, w.frameFraction)
        }
        if planarMirror { flags |= 1 << 2 }
        g.flags = flags
        return g
    }
}

/// Texture data for materials and lights. Either pixels (uploaded to a
/// private texture, mipmapped if asked) or an existing texture.
public struct TextureAsset {
    public enum Source {
        /// Tightly packed rows of `format` pixels.
        case pixels([UInt8])
        case texture(MTLTexture)
    }

    public var name: String
    public var width: Int
    public var height: Int
    /// e.g. `.rgba8Unorm_srgb` for colour, `.rgba8Unorm` for normal/ORM, `.rgba16Float` for HDR emission.
    public var format: MTLPixelFormat
    public var source: Source
    public var generateMipmaps: Bool

    public init(name: String, width: Int, height: Int, format: MTLPixelFormat = .rgba8Unorm_srgb,
                pixels: [UInt8], generateMipmaps: Bool = true) {
        self.name = name
        self.width = width
        self.height = height
        self.format = format
        self.source = .pixels(pixels)
        self.generateMipmaps = generateMipmaps
    }

    public init(name: String, texture: MTLTexture) {
        self.name = name
        self.width = texture.width
        self.height = texture.height
        self.format = texture.pixelFormat
        self.source = .texture(texture)
        self.generateMipmaps = false
    }
}
