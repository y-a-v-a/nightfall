// ShaderTypes.h — structs and constants shared by Swift and Metal.
//
// Plain C with fixed-size simd types and explicit padding. Swift mirrors every
// struct in Core/ShaderTypes.swift; NightfallTests asserts that sizes, strides
// and alignments match. If you change a struct here, change the mirror and the
// expected sizes in the test in the same commit.
//
// Layout rules used throughout:
//   - simd_float3 is 16 bytes (same as simd_float4) on both sides; avoid it in
//     new structs and prefer simd_float4 with a documented w component.
//   - Every struct size is a multiple of 16 bytes.
//
// Units: metres, seconds, candela (cd), nits (cd/m^2), lux. Colours are linear
// Rec.709.

#ifndef NF_SHADER_TYPES_H
#define NF_SHADER_TYPES_H

#include <simd/simd.h>
#ifndef __METAL_VERSION__
#include <stdint.h>
#endif

// MARK: - Binding slots shared by every pass

enum NFBufferIndex {
    NFBufferIndexFrame = 0,   // constant NFFrameUniforms&
    NFBufferIndexScene = 1,   // constant NFSceneResources&  (argument buffer)
    NFBufferIndexPass  = 2,   // first slot free for pass-specific data
};

// MARK: - Constants

#define NF_FRAMES_IN_FLIGHT 3
#define NF_INVALID_INDEX 0xFFFFFFFFu

// Light clusters (LightClusterPass, read by lighting, fog and transparents).
#define NF_CLUSTER_X 16
#define NF_CLUSTER_Y 9
#define NF_CLUSTER_Z 24
#define NF_CLUSTER_COUNT (NF_CLUSTER_X * NF_CLUSTER_Y * NF_CLUSTER_Z)
#define NF_MAX_LIGHTS_PER_CLUSTER 128
#define NF_CLUSTER_NEAR 0.1f      // metres: start of slice 0
#define NF_CLUSTER_FAR 2000.0f    // metres: end of the last slice

#define NF_MAX_SHADOW_CASCADES 4

// Linear depth written for sky pixels in linearDepthPyramid.
#define NF_SKY_LINEAR_DEPTH 1.0e8f

// Choosing what a ray sees. Two mechanisms, at different levels:
//
//  1. TLAS instance masks (whole instances). SceneGPU sets one per instance
//     from its LOD 0 materials; a ray hits an instance when
//     (rayMask & instanceMask) != 0. An instance mixing kinds (a window frame
//     and its pane in one mesh) gets every bit that applies, so masking it out
//     removes all of it. Instances without the ray-traced flag, or excluded by
//     NIGHTFALL_RT_EXCLUDE, get mask 0 and are never hit.
//  2. BLAS geometry opacity (single submeshes). Alpha-blend (glass) and
//     alpha-tested (cutout) submeshes are built non-opaque, everything else
//     opaque. A query with opacity_cull_mode::non_opaque skips the glass
//     panes in one traversal (GI, cache and shadow rays do this); a query
//     with force_opacity(opaque) sees glass as ordinary geometry.
//
// Alpha-tested cutouts (foliage): an instance with any alpha-tested submesh
// gets NF_RT_MASK_CUTOUT and no other bit. The trace helpers in RayTracing.h
// and HitLighting.h trace the other instances with their usual fast query
// (cutout instances masked out), then, only when the scene has cutouts
// (NFSceneUniforms.flags & NF_SCENE_FLAG_CUTOUTS), run a second query over
// the cutout instances alone, up to the first hit, that reads the base-colour
// alpha at each candidate hit and keeps it only where it passes the cutoff
// (nf_rt_alpha_passes). Callers keep passing NF_RT_MASK_OPAQUE etc.: a mask
// with NF_RT_MASK_OPAQUE also sees the cutout instances.
//
// Use 2 to see through glass; use 1 to leave out whole kinds of instances.
//
// Shadows: an instance that is ray traced but does not cast shadows
// (InstanceFlags without .castsShadow; it is absent from the shadow maps too)
// carries its kind bits shifted up by NF_RT_MASK_NO_SHADOW_SHIFT (opaque 0x10,
// glass 0x20, water 0x40, cutout 0x80). Callers keep passing the kind bits
// above: the trace helpers widen them to both nibbles, except for shadow and
// visibility queries (nf_trace_occluded, rt_occluded, rt_visibility, or any
// helper given NF_RT_MASK_SHADOW_RAY), which see shadow casters only.
#define NF_RT_MASK_OPAQUE 0x01u   // opaque submeshes
#define NF_RT_MASK_GLASS  0x02u   // alpha-blend submeshes (glass, transmission tint)
#define NF_RT_MASK_WATER  0x04u   // water-proxy geometry (shading model water)
#define NF_RT_MASK_CUTOUT 0x08u   // instances with alpha-tested submeshes (only this bit)
#define NF_RT_MASK_ALL    0xFFu   // everything (the default of every trace helper)
#define NF_RT_MASK_KINDS  0x0Fu   // the kind bits of shadow-casting instances
#define NF_RT_MASK_NO_SHADOW_SHIFT 4u
#define NF_RT_MASK_NO_SHADOW 0xF0u   // the kind bits of instances that cast no shadow
// Not an instance bit: a trace-helper flag for shadow / visibility queries.
#define NF_RT_MASK_SHADOW_RAY 0x100u

// NFSceneUniforms.flags
#define NF_SCENE_FLAG_RAY_TRACING 1u   // the acceleration structure is bound
#define NF_SCENE_FLAG_CUTOUTS     2u   // some ray-traced instance has NF_RT_MASK_CUTOUT
#define NF_SCENE_FLAG_SUN_KEY     4u   // the directional light (directionalLight) is the sun, not the moon

// Shading model ids, stored in gbufferAlbedo.a as id / 255.
enum NFShadingModel {
    NFShadingModelDefaultLit   = 0,
    NFShadingModelSkin         = 1,
    NFShadingModelGlass        = 2,   // forward only (TransparentPass)
    NFShadingModelWater        = 3,
    NFShadingModelFoliage      = 4,
    NFShadingModelUnlitEmissive = 5,
    NFShadingModelRegolith     = 6,   // airless soil: lunar-Lambert, backscatter, opposition surge (BRDF.h), no specular
};

enum NFAlphaMode {
    NFAlphaModeOpaque = 0,
    NFAlphaModeMask   = 1,   // alpha tested in the G-buffer
    NFAlphaModeBlend  = 2,   // skipped by the G-buffer, drawn by TransparentPass
};

// NFMaterial.flags
enum NFMaterialFlags {
    NFMaterialFlagDoubleSided      = 1u << 0,
    NFMaterialFlagProceduralWindows = 1u << 1,
    NFMaterialFlagPlanarMirror     = 1u << 2,   // ReflectionPass planar mirror
};

// gbufferMaterial.a stores these flags as flags / 255.
enum NFGBufferFlags {
    NFGBufferFlagPlanarMirror = 1u << 0,
    NFGBufferFlagDynamic      = 1u << 1,   // pixel belongs to a moving instance
};

// NFInstance.flags
enum NFInstanceFlags {
    NFInstanceFlagCastsShadow = 1u << 0,
    NFInstanceFlagRayTraced   = 1u << 1,   // visible to rays (TLAS mask 0xFF, else 0)
    NFInstanceFlagStatic      = 1u << 2,   // transform never changes
    NFInstanceFlagVisible     = 1u << 3,   // drawn by the rasteriser
};

// NFAreaLight.shape
enum NFLightShape {
    NFLightShapeRect   = 0,
    NFLightShapeDisk   = 1,
    NFLightShapeTube   = 2,
    NFLightShapeSphere = 3,
    NFLightShapeSpot   = 4,
};

// NFAreaLight.flags
enum NFLightFlags {
    NFLightFlagVolumetric   = 1u << 0,
    NFLightFlagTwoSided     = 1u << 1,
    NFLightFlagShadowCached = 1u << 2,
    NFLightFlagShadowDynamic = 1u << 3,
};

// NFFrameUniforms.flags
enum NFFrameFlags {
    NFFrameFlagHistoryInvalid = 1u << 0,   // first frame, resize or camera cut
    NFFrameFlagRayTracing     = 1u << 1,   // scene acceleration structure is valid
    NFFrameFlagRenderSizeChanged = 1u << 2, // renderSize differs from prevRenderSize (dynamic resolution step)
};

// Debug views, NFFrameUniforms.debugView. Keep in sync with DebugView.swift.
enum NFDebugView {
    NFDebugViewFinal = 0,
    NFDebugViewAlbedo = 1,
    NFDebugViewNormal = 2,
    NFDebugViewRoughness = 3,
    NFDebugViewMetallic = 4,
    NFDebugViewDepth = 5,
    NFDebugViewVelocity = 6,
    NFDebugViewEmissive = 7,
    NFDebugViewDirect = 8,
    NFDebugViewGI = 9,
    NFDebugViewReflections = 10,
    NFDebugViewShadows = 11,
    NFDebugViewClusters = 12,      // pass-written into `debug`
    NFDebugViewFog = 13,           // pass-written into `debug`
    NFDebugViewRayTracedAlbedo = 14, // pass-written into `debug`
    NFDebugViewRayTracedNormal = 15, // pass-written into `debug`
    NFDebugViewSceneColor = 16,
};

// MARK: - Frame

typedef struct NFFrameUniforms {
    simd_float4x4 view;
    simd_float4x4 proj;                  // jittered
    simd_float4x4 viewProj;              // jittered
    simd_float4x4 invView;
    simd_float4x4 invProj;               // jittered
    simd_float4x4 invViewProj;           // jittered
    simd_float4x4 viewProjNoJitter;
    simd_float4x4 invViewProjNoJitter;
    simd_float4x4 prevView;
    simd_float4x4 prevViewProj;          // previous frame, jittered
    simd_float4x4 prevViewProjNoJitter;  // previous frame, un-jittered (motion vectors)
    simd_float4 cameraPosition;          // xyz world, w = near plane (m)
    simd_float4 prevCameraPosition;      // xyz world, w = 0
    simd_float2 jitter;                  // this frame's projection offset in NDC
    simd_float2 prevJitter;
    simd_float2 jitterPixels;            // this frame's offset in render pixels (MetalFX convention: +x right, +y down)
    simd_float2 renderSize;              // pixels: the valid region of every render-size texture
    simd_float2 invRenderSize;
    simd_float2 outputSize;
    simd_float2 invOutputSize;
    simd_float2 renderCapacity;          // pixels: allocated size of render-size textures (>= renderSize)
    float time;                          // seconds since renderer start
    float deltaTime;
    float exposure;                      // camera exposure multiplier: 1 / (1.2 * 2^EV100)
    float ev100;                         // camera EV100 after compensation
    float nearPlane;
    float tanHalfFovY;
    float aspect;                        // width / height
    float renderScale;                   // render size / output size
    uint32_t frameIndex;
    uint32_t debugView;                  // NFDebugView
    uint32_t flags;                      // NFFrameFlags
    uint32_t _pad1;
    simd_float2 invRenderCapacity;
    simd_float2 prevRenderSize;          // last frame's renderSize: the valid region of render-size histories
    simd_float4 farExposure;             // double exposure: x extra stops for the far field (0 = off),
                                         // y / z linear view depth (m) where it starts / is complete, w = 0
} NFFrameUniforms;

// MARK: - Scene

typedef struct NFVertex {
    simd_float3 position;   // object space (16 bytes, w unused)
    simd_float3 normal;     // object space, unit (16 bytes)
    simd_float4 tangent;    // xyz object-space tangent, w = bitangent sign (+1 / -1)
    simd_float2 uv0;
    uint32_t color;         // linear RGBA8, r in the low byte
    uint32_t _pad;
} NFVertex;

typedef struct NFSubmesh {
    uint32_t indexOffset;   // first index in the shared index buffer
    uint32_t indexCount;
    uint32_t vertexOffset;  // base vertex in the shared vertex buffer (indices are mesh-local)
    uint32_t materialIndex; // default material (instances may override)
} NFSubmesh;

typedef struct NFInstance {
    simd_float4x4 modelMatrix;
    simd_float4x4 prevModelMatrix;
    simd_float4x4 normalMatrix;    // inverse transpose of the model matrix (upper 3x3)
    simd_float4 boundsMin;         // world-space AABB, w = 0
    simd_float4 boundsMax;
    uint32_t firstSubmesh;         // submeshes[firstSubmesh + geometryIndex]
    uint32_t submeshCount;
    uint32_t materialOffset;       // instanceMaterials[materialOffset + geometryIndex]
    uint32_t flags;                // NFInstanceFlags
} NFInstance;

typedef struct NFMaterial {
    simd_float4 baseColor;          // linear rgb, a = opacity
    simd_float4 emissive;           // rgb = emitted luminance in nits (colour * nits), w = 0
    simd_float4 transmission;       // rgb = transmission tint (glass), a = transmission amount
    simd_float4 windowParams;       // procedural windows: x cells/m along u, y cells/m along v, z lit fraction, w seed
    simd_float4 windowEmission;     // rgb = lit-window luminance (nits), w = frame width as cell fraction
    float roughness;                // perceptual roughness
    float metallic;
    float normalScale;
    float occlusionStrength;
    float alphaCutoff;
    float ior;
    float _pad0;
    float _pad1;
    int32_t baseColorTexture;       // index into the scene texture table, -1 = none
    int32_t normalTexture;          // tangent-space normal map (rg used), -1 = none
    int32_t ormTexture;             // r = occlusion, g = roughness, b = metallic, -1 = none
    int32_t emissiveTexture;        // multiplies emissive.rgb, -1 = none
    uint32_t shadingModel;          // NFShadingModel
    uint32_t alphaMode;             // NFAlphaMode
    uint32_t flags;                 // NFMaterialFlags
    uint32_t _pad2;
} NFMaterial;

typedef struct NFAreaLight {
    simd_float4 position;   // xyz world centre, w = range (m) beyond which the light contributes nothing
    simd_float4 right;      // xyz unit axis; w = half width (rect), radius (disk/sphere/spot), half length (tube)
    simd_float4 up;         // xyz unit axis; w = half height (rect), radius (tube), 0 otherwise
    simd_float4 forward;    // xyz unit emission direction (the light's local -Z); w = cos(outer cone) for spot, -1 otherwise
    simd_float4 luminance;  // rgb = colour * nits (cd/m^2); w = cos(inner cone) for spot, -1 otherwise
    uint32_t shape;         // NFLightShape
    int32_t textureIndex;   // emission texture in the scene texture table, -1 = none
    int32_t shadowIndex;    // index into localShadows, -1 = no shadow
    uint32_t flags;         // NFLightFlags
} NFAreaLight;

typedef struct NFDistantLight {
    simd_float4 positionSize;   // xyz world position, w = emitter radius (m), the size class
    simd_float4 colorSeed;      // rgb = colour * intensity (candela), w = flicker seed in [0, 1)
} NFDistantLight;

typedef struct NFDistantLightTile {
    simd_float4 boundsMin;      // world AABB of the lights in the tile
    simd_float4 boundsMax;
    uint32_t firstLight;        // distantLights[firstLight ..< firstLight + lightCount]
    uint32_t lightCount;
    uint32_t _pad0;
    uint32_t _pad1;
} NFDistantLightTile;

typedef struct NFWaterSurface {
    simd_float4x4 transform;    // plane: local XZ plane at y = 0; mesh: the mesh's object-to-world transform
    simd_float4 extent;         // xy = half size along local X and Z (plane); z = 0 plane / 1 mesh; w = mesh index or -1
    simd_float4 waves;          // x amplitude (m), y dominant wavelength (m), z choppiness, w speed multiplier
    simd_float4 waveDirection;  // xy = direction in world XZ, z = directional spread [0, 1], w = 0
    simd_float4 absorption;     // rgb absorption coefficient (1/m), w = surface roughness
    simd_float4 scattering;     // rgb scattering coefficient (1/m), w = index of refraction
} NFWaterSurface;

typedef struct NFSceneUniforms {
    simd_float4 moonDirection;      // xyz unit vector towards the moon, w = illuminance at ground (lux)
    simd_float4 moonColor;          // rgb normalised colour, w = phase [0 new, 1 full]
    simd_float4 sunDirection;       // xyz towards the sun, w = illuminance at the top of the atmosphere (lux), 0 = no sun
    simd_float4 skyGlow;            // rgb horizon luminance of urban sky glow (nits), w = falloff exponent
    simd_float4 ambient;            // rgb = ambient irradiance / pi (what a white Lambertian reflects), w = 0. Fallback for GI misses, glass and water.
    simd_float4 fogParams;          // x density at base height (1/m), y height falloff (1/m), z base height (m), w phase g
    simd_float4 fogAlbedo;          // rgb single-scattering albedo, w = froxel range (m)
    simd_float4 atmosphere;         // x planet radius (m), y atmosphere thickness (m), z Rayleigh scale, w Mie scale
    simd_float4 clouds;             // x coverage [0,1], y base altitude (m), z thickness (m), w density
    simd_float4 wind;               // xy direction in world XZ, z speed (m/s), w gustiness
    simd_float4 stars;              // x luminance scale (nits), y density, z seed, w twinkle amount
    simd_float4 cityEmissionBounds; // xy = world XZ min, zw = world XZ max of the city emission map
    // The one directional light that lights surfaces and casts the cascaded
    // shadows: the sun when it is up, else the moon (Environment.directionalLight).
    // At night it equals the moon fields above exactly.
    simd_float4 directionalLight;   // xyz unit vector towards it, w = illuminance at the ground (lux), 0 = none
    simd_float4 directionalColor;   // rgb normalised colour, w = angular radius (radians)
    float cityEmissionScale;        // nits per unit of the emission map
    int32_t cityEmissionTexture;    // scene texture table index, -1 = none
    float moonAngularRadius;        // radians
    float time;                     // seconds, same as NFFrameUniforms.time
    uint32_t areaLightCount;
    uint32_t distantLightCount;
    uint32_t distantLightTileCount;
    uint32_t instanceCount;
    uint32_t materialCount;
    uint32_t waterSurfaceCount;
    uint32_t textureCount;
    uint32_t flags;                 // NF_SCENE_FLAG_*
    // The planet in the sky (Environment.planet), as reflection and GI rays that miss see it:
    // a disc of its mean radiance.
    simd_float4 planetDirection;    // xyz unit vector towards its centre, w = angular radius (rad)
    simd_float4 planetRadiance;     // rgb mean radiance of the disc (nits), w = 1 when rays see it (0: none,
                                    // or its light is already the directional light)
    simd_float4 sceneExtent;        // x = highest point of any geometry (world y, m), y = 1 when x is valid, zw = 0
} NFSceneUniforms;

// Per-draw data for rasterised scene geometry, set with setVertexBytes /
// setFragmentBytes at NFBufferIndexPass.
typedef struct NFDrawData {
    uint32_t instanceIndex;
    uint32_t submeshIndex;      // global submesh index
    uint32_t materialIndex;     // resolved material (instance override applied)
    uint32_t flags;             // NFGBufferFlags for this draw
} NFDrawData;

// MARK: - Cross-pass data

// Written by ShadowPass into the per-frame buffer `shadowData`.
typedef struct NFShadowData {
    simd_float4x4 cascadeViewProj[NF_MAX_SHADOW_CASCADES];  // world -> cascade clip (reverse-Z ortho)
    simd_float4 cascadeSplits;   // view-space far distance of each cascade (m)
    simd_float4 cascadeTexelWorldSize; // world-space size of one shadow texel per cascade (m)
    simd_float4 params;          // x light angular radius (rad, PCSS), y depth bias, z normal bias (m), w = 1 enabled / 0 disabled
    uint32_t cascadeCount;
    uint32_t localShadowCount;
    float rayHitBias;            // m towards the light, for cascade lookups at ray hits (RenderSettings.Shadows.rayHitBias)
    uint32_t flags;              // NFShadowFlags
} NFShadowData;

// NFShadowData.flags
enum NFShadowFlags {
    NFShadowFlagNarrowFilterWithoutBlockers = 1u << 0,   // RenderSettings.Shadows.narrowFilterWithoutBlockers
    NFShadowFlagFittedHeight                = 1u << 1,   // cascades may be taller than wide in uv (fitCascadeHeight)
};

// One entry of the local-light shadow atlas, buffer `localShadows`,
// indexed by NFAreaLight.shadowIndex.
typedef struct NFLocalShadow {
    simd_float4x4 viewProj;      // world -> light clip (reverse-Z perspective)
    simd_float4 atlasRect;       // xy = uv offset, zw = uv scale inside shadowAtlas
    simd_float4 params;          // x near plane (m), y depth bias, z normal bias, w light radius (PCSS)
} NFLocalShadow;

// Written by ExposurePass into buffer `exposure`; read by OutputPass.
typedef struct NFExposure {
    float exposure;              // multiplier applied to scene luminance before tone mapping
    float ev100;
    float averageLuminance;      // nits, 0 when manual
    float _pad;
} NFExposure;

// Light cluster grid entry, buffer `lightClusterGrid` (NF_CLUSTER_COUNT entries).
typedef struct NFClusterEntry {
    uint32_t offset;             // into `lightClusterIndices`
    uint32_t count;
} NFClusterEntry;

// MARK: - Argument buffer with every scene resource

#ifdef __METAL_VERSION__
struct NFTextureEntry {
    metal::texture2d<float> texture;
};

typedef struct NFSceneResources {
    constant NFSceneUniforms* uniforms;
    device const NFVertex* vertices;
    device const uint32_t* indices;
    device const NFSubmesh* submeshes;
    device const NFInstance* instances;
    device const uint32_t* instanceMaterials;
    device const NFMaterial* materials;
    device const NFAreaLight* areaLights;
    device const NFDistantLight* distantLights;
    device const NFDistantLightTile* distantLightTiles;
    device const NFWaterSurface* waterSurfaces;
    device const NFTextureEntry* textures;
    metal::raytracing::instance_acceleration_structure accelerationStructure;
    uint64_t _pad;
} NFSceneResources;
#else
typedef struct NFSceneResources {
    uint64_t uniforms;
    uint64_t vertices;
    uint64_t indices;
    uint64_t submeshes;
    uint64_t instances;
    uint64_t instanceMaterials;
    uint64_t materials;
    uint64_t areaLights;
    uint64_t distantLights;
    uint64_t distantLightTiles;
    uint64_t waterSurfaces;
    uint64_t textures;
    uint64_t accelerationStructure;  // MTLResourceID
    uint64_t _pad;
} NFSceneResources;
#endif

#endif // NF_SHADER_TYPES_H
