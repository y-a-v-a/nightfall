// RTTypes.h — structs shared by Swift and the ray-tracing group's shaders
// (DiffuseGIPass, ReflectionPass, the irradiance cache). Owner: ray tracing
// group. Swift mirrors live in Passes/RTTypes.swift; NightfallTests checks the
// layouts. Same rules as ShaderTypes.h: plain C, fixed-size types, every
// struct a multiple of 16 bytes.

#ifndef NF_RT_TYPES_H
#define NF_RT_TYPES_H

#include "ShaderTypes.h"

// MARK: - Irradiance cache (camera-centred clipmap of L1 SH probes)

#define RT_CACHE_RES 32                     // probes per axis per cascade
#define RT_CACHE_CASCADES 3
#define RT_CACHE_PROBES_PER_CASCADE (RT_CACHE_RES * RT_CACHE_RES * RT_CACHE_RES)
#define RT_CACHE_RAYS 32                    // rays per probe update (one SIMD group)
#define RT_CACHE_VIS_RES 8                  // octahedral distance map per probe (8x8 texels)
#define RT_CACHE_VIS_TEXELS (RT_CACHE_VIS_RES * RT_CACHE_VIS_RES)

#define RT_CACHE_RAY_CELLS 12.0f           // probe ray length in cells of its cascade
#define RT_PROBE_FAR_BIT 0x10              // in coord.w: no surface within 2.5 cells (rarely updated)
#define RT_PROBE_EMPTY 0
#define RT_PROBE_VALID 1
#define RT_PROBE_INSIDE 2                   // inside geometry: never sampled

// One probe slot. Probes are stored toroidally: the slot for world probe
// coordinate q is q mod RT_CACHE_RES on each axis. Each probe also owns
// RT_CACHE_VIS_TEXELS half2 texels (mean distance, mean squared distance) of an
// octahedral map in a separate buffer, at index probeIndex * RT_CACHE_VIS_TEXELS.
typedef struct RTCacheProbe {
    simd_float4 shR;        // radiance, L1 SH (Y00, x, y, z order), red
    simd_float4 shG;
    simd_float4 shB;
    simd_int4 coord;        // xyz = world probe coordinate; w: bits 0-3 RT_PROBE_*, bit 4 RT_PROBE_FAR_BIT,
                            // bits 8-15 update count, bits 16-23 light epoch of the last update (RTCacheUpdate.count.w)
} RTCacheProbe;

typedef struct RTCacheParams {
    simd_int4 base[RT_CACHE_CASCADES];  // xyz = smallest world probe coordinate of each cascade window
    simd_float4 spacing;                // xyz = probe spacing per cascade (m), w = unused
    simd_uint4 info;                    // x = 1 when the cache holds data, y = frame, z = probes updated this frame, w = bit 0: skyViewLUT bound, bit 1: scene has glass
    simd_float4 tuning;                 // x = hysteresis, y = normal bias, z = view bias (fractions of spacing), w = max ray distance (m)
} RTCacheParams;

// Which probes the update kernel processes this frame: cascade c updates the
// slots k * period[c] + phase[c] for k < count[c].
typedef struct RTCacheUpdate {
    simd_uint4 period;      // per cascade
    simd_uint4 phase;
    simd_uint4 count;       // xyz per cascade; w = RT_CACHE_EPOCH_MASK bits: light epoch, plus RT_CACHE_NO_IDLE
    simd_uint4 firstGroup;  // first probe (SIMD group) index of each cascade (x = 0)
} RTCacheUpdate;

// RTCacheUpdate.count.w. The light epoch counts lighting changes (mod 256).
// A far-from-surfaces probe last updated in an older epoch is refreshed on its
// next turn instead of idling; RT_CACHE_NO_IDLE refreshes far probes on every
// turn (cold start, light-change boost).
#define RT_CACHE_EPOCH_MASK 0xFFu
#define RT_CACHE_NO_IDLE 0x100u

// MARK: - Pass parameters

// RTPassParams.flags
#define RT_FLAG_SCREEN_TRACE   (1u << 0)   // screen trace enabled and the colour history is valid
#define RT_FLAG_RAY_TRACE      (1u << 1)   // BVH tracing available and enabled
#define RT_FLAG_CACHE          (1u << 2)   // irradiance cache holds data
#define RT_FLAG_SKY_LUT        (1u << 3)   // skyViewLUT is registered
#define RT_FLAG_HISTORY        (1u << 4)   // this pass's own temporal history is valid
#define RT_FLAG_DENOISE        (1u << 5)
#define RT_FLAG_GLASS          (1u << 6)   // the scene has glass (only mirror-like reflection rays trace it)
#define RT_FLAG_SHADOW_MAPS    (1u << 7)   // lightingResources is bound: light visibility from shadow maps
#define RT_FLAG_FOG            (1u << 8)   // fogVolume is bound: remove fog from screen-trace hits
#define RT_FLAG_PRIOR          (1u << 9)   // GI: the cache is the base, rays store only the difference
#define RT_FLAG_PANORAMA       (1u << 10)  // reflections: distantLightsPanorama is bound (city lights on misses)

// Shared by the GI and reflection kernels.
typedef struct RTPassParams {
    simd_uint2 traceSize;       // size of the trace / denoise grid (may be smaller than the textures)
    simd_uint2 scale;           // render pixels per trace pixel along x and y (block size: 1x1, 2x1, 2x2, 4x4)
    simd_uint2 pixelOffset;     // this frame's chosen pixel inside each block
    uint32_t flags;             // RT_FLAG_*
    uint32_t frame;
    uint32_t sampleCount;       // reference mode: frames accumulated so far
    float maxDistance;          // ray length (m)
    float aoRadius;             // GI: AO distance (m)
    float emissiveClamp;        // max emitted luminance a ray returns (nits)
    float maxRadiance;          // per-sample luminance clamp (nits)
    uint32_t _pad0, _pad1, _pad2;
    simd_float4 tuning;         // pass specific (see the kernels)
    simd_float4 tuning2;        // pass specific
} RTPassParams;

#endif // NF_RT_TYPES_H
