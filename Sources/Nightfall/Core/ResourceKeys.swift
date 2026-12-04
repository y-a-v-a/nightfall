import Metal

// Well-known frame resource names.
//
// The contract textures (docs/ARCHITECTURE.md, "Named frame textures") are
// registered by the renderer before any pass runs. Cross-pass resources that
// are not in that table are registered by the pass that produces them, in its
// `resize`, with a neutral clear value, so a consumer finds them even when the
// producer is disabled. The comment on each key names its producer.

public extension TextureKey {
    // MARK: Contract textures (registered by the renderer)

    /// depth32Float, render size. Reverse-Z, cleared to 0. GBufferPass.
    static let depth: TextureKey = "depth"
    /// rgba8Unorm_srgb, render. rgb = base colour, a = shading model id / 255.
    static let gbufferAlbedo: TextureKey = "gbufferAlbedo"
    /// rg16Snorm, render. Octahedral world-space normal (`nf_oct_decode`).
    static let gbufferNormal: TextureKey = "gbufferNormal"
    /// rgba8Unorm, render. r = roughness, g = metallic, b = ambient occlusion, a = NFGBufferFlags / 255.
    static let gbufferMaterial: TextureKey = "gbufferMaterial"
    /// rg11b10Float, render. Emitted luminance in nits.
    static let gbufferEmissive: TextureKey = "gbufferEmissive"
    /// rg16Float, render. Un-jittered motion in UV units, current − previous. Sky pixels included.
    static let velocity: TextureKey = "velocity"
    /// r32Float with full mips, render. Linear view depth (−z_view, metres), min pyramid. Sky = NF_SKY_LINEAR_DEPTH. DepthPyramidPass.
    static let linearDepthPyramid: TextureKey = "linearDepthPyramid"
    /// rg11b10Float, render. Outgoing diffuse radiance from direct lights (albedo applied). DeferredLightingPass.
    static let directDiffuse: TextureKey = "directDiffuse"
    /// rg11b10Float, render. Outgoing specular radiance from direct lights. DeferredLightingPass.
    static let directSpecular: TextureKey = "directSpecular"
    /// rgba8Unorm, render. r = visibility of the directional light (sun or moon), gba reserved. Cleared to 1. DeferredLightingPass (using Shadows.h).
    static let shadowMask: TextureKey = "shadowMask"
    /// rgba16Float, render. rgb = indirect irradiance / pi, a = AO. DiffuseGIPass.
    static let giDiffuse: TextureKey = "giDiffuse"
    /// rgba16Float, render. rgb = specular radiance arriving along the reflection, a = confidence. ReflectionPass.
    static let reflections: TextureKey = "reflections"
    /// rgba16Float, render. HDR scene: sky, lit opaque, transparents, fog.
    static let sceneColor: TextureKey = "sceneColor"
    /// rgba16Float, output. Previous frame's `resolved` (history pair with `resolved`, swapped every frame).
    static let sceneColorHistory: TextureKey = "sceneColorHistory"
    /// rgba16Float, output. TemporalResolvePass output.
    static let resolved: TextureKey = "resolved"
    /// rg11b10Float with mips, output/2. BloomPass. Mip 0 is added by OutputPass.
    static let bloomPyramid: TextureKey = "bloomPyramid"
    /// The presented image (drawable or off-screen target). Set by the renderer each frame.
    static let final: TextureKey = "final"

    // MARK: Additional shared textures registered by the renderer

    /// rgba16Float, output. Post chain working colour: DepthOfFieldPass writes it from `resolved`;
    /// BloomPass, LensPass and OutputPass read it.
    static let postColor: TextureKey = "postColor"
    /// rgba16Float, render. Written by whichever pass owns the active pass-written debug view
    /// (clusters, fog, ray-traced views). Displayed as-is by OutputPass.
    static let debug: TextureKey = "debug"

    // MARK: Cross-pass textures registered by their producer

    /// depth32Float 2D array (one layer per cascade). ShadowPass. Reverse-Z ortho, cleared to 0.
    static let shadowCascades: TextureKey = "shadowCascades"
    /// depth32Float. Local-light shadow atlas. ShadowPass.
    static let shadowAtlas: TextureKey = "shadowAtlas"
    /// rgba16Float 256×64. Atmosphere transmittance LUT. SkyPass.
    static let skyTransmittanceLUT: TextureKey = "skyTransmittanceLUT"
    /// rgba16Float 32×32. Multiple-scattering LUT. SkyPass.
    static let skyMultiScatteringLUT: TextureKey = "skyMultiScatteringLUT"
    /// rgba16Float 192×108. Sky radiance by direction (see Sky.h `nf_sample_sky`). SkyPass.
    static let skyViewLUT: TextureKey = "skyViewLUT"
    /// rgba16Float 3D 160×88×64. rgb = in-scattered radiance, a = transmittance, integrated
    /// front to back (see Fog.h). VolumetricFogPass. Cleared to (0,0,0,1).
    static let fogVolume: TextureKey = "fogVolume"
    /// rg11b10Float, output/2. Lens streaks, ghosts and glare, added by OutputPass. LensPass.
    static let lensFlare: TextureKey = "lensFlare"

    // Added by the atmosphere group (SkyPass, CloudPass, VolumetricFogPass).
    /// rgba16Float 512×512, full mips. City emission map resampled to nits (texel × cityEmissionScale);
    /// coarser mips are what a point higher above the city sees. SkyPass. Zero without a map.
    static let cityLightPyramid: TextureKey = "cityLightPyramid"
    /// rgba16Float, render/4 (render/2 without quarterResolution). The clouds along each view ray,
    /// temporally resolved: rgb = cloud radiance (nits, already dimmed by the air in front),
    /// a = transmittance. Written by CloudPass. VolumetricFogPass upsamples it depth-aware and
    /// composites it under the fog. Cleared to (0,0,0,1).
    static let cloudLayer: TextureKey = "cloudLayer"
    /// rg32Float, same size as cloudLayer: x = mean distance to the clouds along the ray (m),
    /// y = linear scene depth the trace stopped at (NF_SKY_LINEAR_DEPTH for sky). CloudPass.
    static let cloudLayerDepth: TextureKey = "cloudLayerDepth"
    /// rgba16Float, render/2. Far fog beyond the froxel range up to the opaque surface (or
    /// Environment.fog.maxDistance for sky): rgb = in-scattered radiance (nits), a = segment end
    /// (linear depth, m; negated for sky pixels). VolumetricFogPass. Cleared to (0,0,0,0). Use Fog.h `nf_apply_fog`.
    static let fogFarScatter: TextureKey = "fogFarScatter"
    /// rgba16Float, render/2. Transmittance of the same far segment: rgb (chromatic, includes
    /// aerial perspective of the air for geometry), a = grey. VolumetricFogPass. Cleared to 1.
    static let fogFarTransmittance: TextureKey = "fogFarTransmittance"
    /// rgba16Float 2048×1024, equirectangular around the camera: u = atan2(x, −z) / 2π + 0.5 (−Z is the centre
    /// column, the seam is at +Z), v = polar angle from +Y / π (0 = straight up). Radiance (nits) of the distant
    /// city lights with their own haze extinction, drawn every frame; zero when the pass is off. For reflections
    /// that leave the screen (`fw_distant_light_panorama` in ForwardPanorama.h). DistantLightsPass.
    static let distantLightsPanorama: TextureKey = "distantLightsPanorama"
    /// rg16Float, render size, not jittered, temporally resolved (history pair). Where flat glass in one of this
    /// frame's mirror planes (`Visibility.planarMirrors`) is the front-most surface: r = what fraction of a
    /// mirrored light reaches the eye (the pane's slab reflectance × the share of the reflection ray that left the
    /// house; the haze is added per light), g = the plane's id (`PlanarMirrors.Selection.id`), 0 = no mirror.
    /// Cleared to 0. Layout in PlanarMirrors.h. ForwardReflectionsPass; DistantLightsPass draws the mirrored city
    /// lights with it.
    static let mirrorMask: TextureKey = "mirrorMask"
}

public extension BufferKey {
    /// NFClusterEntry × NF_CLUSTER_COUNT. LightClusterPass.
    static let lightClusterGrid: BufferKey = "lightClusterGrid"
    /// UInt32 light indices, NF_CLUSTER_COUNT × NF_MAX_LIGHTS_PER_CLUSTER. LightClusterPass.
    static let lightClusterIndices: BufferKey = "lightClusterIndices"
    /// NFShadowData, one copy per frame in flight. ShadowPass.
    static let shadowData: BufferKey = "shadowData"
    /// NFLocalShadow array, one copy per frame in flight. ShadowPass.
    static let localShadows: BufferKey = "localShadows"
    /// NFExposure, written on the GPU every frame. ExposurePass; read by OutputPass.
    static let exposure: BufferKey = "exposure"
    /// NFLightingResources argument buffer (LightingResources.h), one copy per frame in flight:
    /// LTC tables, prefiltered light textures, cluster lists and shadow maps, kept resident.
    /// Bind it in forward passes to light surfaces like DeferredLightingPass. DeferredLightingPass
    /// (also written when that pass is disabled).
    static let lightingResources: BufferKey = "lightingResources"
}

extension FrameResources {
    /// Registers the contract textures. Called by the renderer on start-up and
    /// whenever sizes or settings change.
    func registerStandardTextures() throws {
        try register(.depth, TextureSpec(.depth32Float, usage: [.shaderRead], clear: .depth(0)))
        try register(.gbufferAlbedo, TextureSpec(.rgba8Unorm_srgb, usage: [.shaderRead]))
        try register(.gbufferNormal, TextureSpec(.rg16Snorm, usage: [.shaderRead]))
        try register(.gbufferMaterial, TextureSpec(.rgba8Unorm, usage: [.shaderRead]))
        try register(.gbufferEmissive, TextureSpec(.rg11b10Float, usage: [.shaderRead]))
        try register(.velocity, TextureSpec(.rg16Float, usage: [.shaderRead]))
        try register(.linearDepthPyramid, TextureSpec(.r32Float, mips: .full, clear: .color(Double(NFConstants.skyLinearDepth), 0, 0, 0)))
        try register(.directDiffuse, TextureSpec(.rg11b10Float))
        try register(.directSpecular, TextureSpec(.rg11b10Float))
        try register(.shadowMask, TextureSpec(.rgba8Unorm, clear: .one))
        try register(.giDiffuse, TextureSpec(.rgba16Float, clear: .color(0, 0, 0, 1)))
        try register(.reflections, TextureSpec(.rgba16Float))
        try register(.sceneColor, TextureSpec(.rgba16Float))
        try registerHistory(.resolved, history: .sceneColorHistory, TextureSpec(.rgba16Float, .output()))
        try register(.bloomPyramid, TextureSpec(.rg11b10Float, .output(0.5), mips: .count(6)))
        try register(.postColor, TextureSpec(.rgba16Float, .output()))
        try register(.debug, TextureSpec(.rgba16Float))
    }

    /// Registers the shared buffers whose producer always exists.
    func registerStandardBuffers() throws {
        try register(.exposure, BufferSpec(length: MemoryLayout<NFExposure>.stride, storage: .shared))
    }
}
