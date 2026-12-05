// DistantLights.metal — DistantLightsPass. Not in the article: modelled on
// GTA V's distant light LODs, needed for a city at night.
//
// Millions of city lights (scene distantLights, sorted into 250 m tiles,
// distantLightTiles) are drawn as energy-conserving HDR points.
//
// Energy model. A light of luminous intensity I (cd) at distance d delivers
// illuminance E = I * T / d^2 (lux) at the camera, T being haze
// transmittance. A pixel stores radiance, which is the illuminance landing in
// it divided by the pixel's solid angle. Each light spreads E over a Gaussian
// footprint whose weights sum to 1 over the pixel grid, and every fragment
// divides by its own pixel's solid angle. The total light in the picture is
// therefore independent of render resolution and of footprint size.
//
// Frame:
//   dl_reset            zero the indirect draw arguments
//   dl_cull_tiles       one thread per tile: frustum and distance cull, choose
//                       how many of the tile's lights to draw (thinning), emit
//                       32-light chunks for the view and for the panorama
//   dl_view_vertex      one point per light, vertex-pulled from the chunks:
//                       project (un-jittered, at OUTPUT resolution: the pass
//                       runs after the temporal resolve), near fade,
//                       twinkle/flicker, 2x2 depth test, fog
//   dl_point_fragment   the light's Gaussian integrated over each pixel's
//                       square (weights sum to exactly 1 at any sub-pixel
//                       position and width) / pixel solid angle, added onto
//                       `lit` (a copy of resolved); alpha carries the
//                       luminance of the haze aureole around each light
//   dl_star_*           the diffraction star of each light bright enough to
//                       show one (GlareModel.swift): dl_view_vertex appends
//                       the light to a list, then one thin quad per spike
//                       line is drawn per star (instanced, indirect). Spikes
//                       fall like 1/r^2, are stronger in red than in blue,
//                       and take their light from the light's core
//   dl_halo_*           the aureole: 4x4 downsample, separable blur
//   (the blurred aureole is added by OutputPass, see DistantLightsPass)
//   dl_panorama_vertex  the same lights, thinned for a 2048x1024
//                       equirectangular map around the camera, read by water
//                       and glass when a reflection leaves the screen. Built
//                       from a fixed position over 16 frames (1/16 of the
//                       tiles each) and only when the camera has moved.
//   dl_mirror_vertex    the same lights again, reflected across each flat
//                       glass plane (up to 4). dl_cull_tiles keeps a tile
//                       for a plane when its mirror image falls on that
//                       pane's part of the screen and works out its haze
//                       from the mirrored camera (the eye -> pane -> light
//                       path has the same length). Each point is weighted by
//                       mirrorMask (reflectance x the share that escapes the
//                       house, only where the pixel's plane id matches), so the
//                       pane's edges, the frame and anything in front of the
//                       glass cut it off. Drawn in the same render pass as
//                       the view, with the same fragment shader, so stars and
//                       glare follow from the dimmer light by themselves.
//
// Fog. Each light is dimmed by the haze between the camera and its tile, from
// the same medium the fog pass integrates, in closed form (Atmosphere.h
// atmo_view_transmittance), once per tile in the cull, as for the panorama
// and the mirrors. It used to read the fog pass's textures at the light's
// pixel, but those are drawn with this frame's jitter and the far raymarch
// is dithered along the ray every frame; the lights are drawn after the
// temporal resolve, so nothing averaged that out and the city flickered.
//
// Scattered light is split by angle. The fog owns the city light the haze
// scatters at large angles (the glow over the city, from the emission map).
// Each light's aureole owns what its own beam scatters forward into a small
// cone around it (halo.w: albedo x the fog phase function's share of that
// cone, worked out on the CPU), plus the optional artistic haloStrength. The
// cone is tiny next to the city, so the two hardly overlap.
//
// Inputs:  distantLights, distantLightTiles, depth, AtmosphereParams (in the
//          cull), mirrorMask, cloudLayer + cloudLayerDepth (view: cloud in front of a light)
// Outputs: sceneColor (additive), distantLightsPanorama

#include "Common.h"
#include "Fullscreen.h"
#include "Fog.h"
#include "Atmosphere.h"
#include "ForwardPanorama.h"

#define DL_CHUNK 32u

// Keep in sync with DistantLightsPass.swift (DLParams).
struct DLParams {
    float4 planes[6];      // frustum planes (xyz normal pointing inside, w distance), un-jittered
    float4 camera;         // xyz camera position, w = radians per render pixel at the image centre
    float4 thinning;       // x thinning start (m), y thinning fully on (m), z max lights per pixel, w pixel solid angle at centre (sr)
    float4 fade;           // x near fade start (m), y near fade end (m), z max distance (m), w smallest footprint sigma (px)
    float4 twinkle;        // x amount, y start distance (m), z full distance (m), w flicker fraction
    float4 misc;           // x largest point size (px), y fog range (m), z time (s), w halo strength
    float4 panorama;       // xy panorama size (texels), z max lights per texel, w 1 = panorama enabled
    float4 halo;           // xy halo target size (texels), z halo blur sigma (texels), w aureole fraction (see Fog above)
    uint4 counts;          // x tile count, y chunk capacity per list, z 1 = fw.front valid, w light capacity of the mirror list
    float4 panoCamera;     // xyz position the panorama is being built from, w = 0
    uint4 panoSlice;       // x slice drawn this frame, y slice count (tiles with index % y == x are drawn),
                           // z render pixels per cloudLayer texel (view: 0 = no cloud layer to dim the lights by), w = 0
    float4 star;           // x spike strength k (green, see GlareModel.spikeCoefficient), y lines (spikes / 2),
                           // z rotation (rad), w shortest star drawn (px; 0 = no stars)
    float4 starColor;      // rgb k per channel / k green (red spreads furthest), w longest spike (px)
    float4 starLimits;     // x radiance after exposure at which a spike fades out, y star capacity,
                           // z spike count, w peak radiance above which a light's footprint is widened
};

// Indirect argument layout (uint words): four draw-primitives argument blocks and counters.
#define DL_ARG_VIEW 0u     // vertexCount, instanceCount, vertexStart, baseInstance
#define DL_ARG_PANO 4u
#define DL_STAT_VIEW 8u    // lights kept (statistics): view, panorama, mirrors
#define DL_STAT_PANO 9u
#define DL_STAT_MIRROR 10u
#define DL_ARG_STAR 12u    // the diffraction stars (instanceCount = stars appended by dl_view_vertex)
#define DL_ARG_MIRROR 16u  // the lights mirrored in flat glass

// Mirrored lights (PlanarMirrors.h). A light L seen in a flat mirror is the point L mirrored
// across the plane, seen from the real camera. Keep in sync with DistantLightsPass.swift (DLMirrors).
#define DL_MAX_MIRRORS 4
struct DLMirror {
    float4 plane;          // xyz unit normal facing the camera, w offset
    float4 camera;         // xyz the camera mirrored across the plane, w = plane id (mirrorMask.g)
    float4 frustum[6];     // culling planes in world space (inside: dot >= 0): the frustum of the plane's
                           // screen rectangle carried across the mirror, then the mirror plane itself
};
struct DLMirrors {
    uint4 count;           // x = mirrors, y = density of the mirrored lights relative to the view (float bits), zw = 0
    DLMirror mirrors[DL_MAX_MIRRORS];
};

// Diffraction stars (GlareModel.swift). Each spike is a thin line of light falling like 1/r^2
// along its length, with a Gaussian cross-section of this width (output pixels).
#define DL_SPIKE_SIGMA 0.6f
#define DL_SPIKE_HALF_WIDTH 2.5f
#define DL_SPIKE_INNER 1.5f          // GlareModel.spikeInnerRadius
#define DL_SPIKE_SCALE 0.9670167f    // GlareModel.spikeProfileScale
#define DL_MAX_SPIKE_SHARE 0.5f      // GlareModel.maxSpikeShare

// A spike along its length, per unit of k (GlareModel.spikeProfile): about 1/r^2, faded in
// around the light's core and out over the last 40 % of its drawn length.
inline float dl_spike_radial(float along, float len) {
    float inner = smoothstep(0.6f * DL_SPIKE_INNER, 1.4f * DL_SPIKE_INNER, along);
    float outer = 1.0f - smoothstep(0.6f, 1.0f, along / max(len, 1e-3f));
    return DL_SPIKE_SCALE * inner * outer / max(along * along, 0.5f * DL_SPIKE_INNER * DL_SPIKE_INNER);
}

// Integral of dl_spike_radial over one spike (GlareModel.spikeProfileIntegral): the energy a
// spike carries, per unit of k. 32 midpoint steps in log r, within 0.1 %.
inline float dl_spike_integral(float len) {
    float a = log(0.6f * DL_SPIKE_INNER), b = log(max(len, 0.6f * DL_SPIKE_INNER));
    float h = (b - a) * (1.0f / 32.0f), sum = 0.0f;
    for (uint i = 0; i < 32u; ++i) {
        float r = exp(a + (float(i) + 0.5f) * h);
        sum += dl_spike_radial(r, len) * r;
    }
    return sum * h;
}

struct DLStar {
    float4 centreLength;   // xy centre (output pixels), z spike length (px), w unused
    float4 amplitude;      // rgb: radiance x px^2; a spike pixel at r px gets amplitude x cross-section / r^2
};

kernel void dl_reset(constant DLParams& p [[buffer(NFBufferIndexPass)]],
                     device uint* args [[buffer(NFBufferIndexPass + 1)]],
                     uint tid [[thread_position_in_grid]]) {
    if (tid != 0) return;
    args[0] = DL_CHUNK; args[1] = 0; args[2] = 0; args[3] = 0;
    args[4] = DL_CHUNK; args[5] = 0; args[6] = 0; args[7] = 0;
    args[DL_STAT_VIEW] = 0; args[DL_STAT_PANO] = 0; args[DL_STAT_MIRROR] = 0;
    args[DL_ARG_STAR + 0] = 6u * uint(p.star.y);   // one quad (two triangles) per spike line
    args[DL_ARG_STAR + 1] = 0; args[DL_ARG_STAR + 2] = 0; args[DL_ARG_STAR + 3] = 0;
    // Mirrors: one vertex per listed light (vertexCount grows in the cull), one instance.
    args[DL_ARG_MIRROR + 0] = 0; args[DL_ARG_MIRROR + 1] = 1; args[DL_ARG_MIRROR + 2] = 0; args[DL_ARG_MIRROR + 3] = 0;
}

// Number of a tile's lights to draw so that it puts at most `maxPerUnit` lights in each
// unit of solid angle `unitSolidAngle` (a pixel or a panorama texel). Returns a real
// number k: floor(k) lights are drawn fully, one more with weight frac(k), all boosted by n/k.
static float dl_tile_keep(NFDistantLightTile tile, float3 camera, float distance, float unitSolidAngle,
                          float maxPerUnit, float startDistance, float fullDistance) {
    float n = float(tile.lightCount);
    float3 extent = max(tile.boundsMax.xyz - tile.boundsMin.xyz, float3(1.0f));
    // Solid angle of the tile from the camera: ground area foreshortened by the elevation
    // angle, plus the vertical extent (towers) seen side-on.
    float3 centre = 0.5f * (tile.boundsMin.xyz + tile.boundsMax.xyz);
    float sinElevation = clamp(abs(camera.y - centre.y) / max(distance, 1.0f), 0.02f, 1.0f);
    float area = extent.x * extent.z * sinElevation + extent.y * max(extent.x, extent.z);
    float solidAngle = area / max(distance * distance, 1.0f);
    float perUnit = n * unitSolidAngle / max(solidAngle, 1e-12f);
    float keep = n * min(1.0f, maxPerUnit / max(perUnit, 1e-9f));
    float t = smoothstep(startDistance, fullDistance, distance);
    return max(mix(n, keep, t), min(n, 1.0f));
}

// `item` is what dl_fetch finds the tile by: the tile index (mirrors: tile | mirror << 24).
static void dl_emit_chunks(device uint* args, uint argBase, uint statWord, device uint2* work, uint capacity, uint item,
                           uint lightCount) {
    uint chunks = (lightCount + DL_CHUNK - 1u) / DL_CHUNK;
    if (chunks == 0u) return;
    atomic_fetch_add_explicit((device atomic_uint*)&args[statWord], lightCount, memory_order_relaxed);
    device atomic_uint* counter = (device atomic_uint*)&args[argBase + 1u];   // instanceCount
    uint base = atomic_fetch_add_explicit(counter, chunks, memory_order_relaxed);
    for (uint c = 0; c < chunks; ++c) {
        if (base + c < capacity) work[base + c] = uint2(item, c * DL_CHUNK);
    }
}

// Mirrors list single lights: work[s] = (tile | mirror << 24, index of the light in the tile), and
// the draw runs exactly one vertex per entry. Chunks of 32 would waste most of their vertices here:
// a far tile keeps only 1-3 lights, and each tile can be seen in up to four mirrors.
static void dl_emit_lights(device uint* args, uint argBase, uint statWord, device uint2* work, uint capacity, uint item,
                           uint lightCount) {
    if (lightCount == 0u) return;
    atomic_fetch_add_explicit((device atomic_uint*)&args[statWord], lightCount, memory_order_relaxed);
    device atomic_uint* counter = (device atomic_uint*)&args[argBase];   // vertexCount
    uint base = atomic_fetch_add_explicit(counter, lightCount, memory_order_relaxed);
    uint end = min(base + lightCount, capacity);
    for (uint s = base; s < end; ++s) work[s] = uint2(item, s - base);
}

// Nearest and farthest distance from `c` to the box [lo, hi].
static float2 dl_box_range(float3 c, float3 lo, float3 hi) {
    return float2(length(clamp(c, lo, hi) - c), length(select(lo, hi, c < 0.5f * (lo + hi)) - c));
}

// Three values in [0, 1] packed as 10-bit unorm into one word (panorama tile transmittance).
static uint dl_pack_unorm10(float3 v) {
    uint3 q = uint3(round(saturate(v) * 1023.0f));
    return q.x | (q.y << 10) | (q.z << 20);
}

static float3 dl_unpack_unorm10(uint w) {
    return float3(float(w & 1023u), float((w >> 10) & 1023u), float((w >> 20) & 1023u)) * (1.0f / 1023.0f);
}

// Mean transmittance of the cloud deck (CloudPass's slab, Environment.clouds) along the segment
// from -> to, for the panorama and the mirrors, whose directions the screen-space cloud layer does
// not cover: a fraction `coverage` of the lines of sight through the slab meet cloud, at about half
// the dense extinction (Cloud.metal: 0.12 /m x density) on average over the slab. Flat slab (the
// curvature offset is ignored). 1 when the segment does not reach the slab, which is the usual case
// of a camera and lights below the deck.
static float dl_cloud_mean_transmittance(constant AtmosphereParams& a, float3 from, float3 to) {
    if (a.clouds.x <= 0.0f || a.clouds.w <= 0.0f) return 1.0f;
    float base = a.clouds.y, top = a.clouds.y + a.clouds.z;
    float lo = min(from.y, to.y), hi = max(from.y, to.y);
    float crossed = min(hi, top) - max(lo, base);          // vertical extent inside the slab
    if (crossed <= 0.0f) return 1.0f;
    float len = length(to - from);
    float rise = hi - lo;
    float path = rise > 1e-3f * len ? crossed * len / rise : len;
    return 1.0f - saturate(a.clouds.x) * (1.0f - exp(-0.06f * a.clouds.w * path));
}

// tileInfo[i] = (lights to draw incl. the partial one, weight of the last one, energy boost,
//                view: 0, panorama: transmittance to the tile packed by dl_pack_unorm10).
kernel void dl_cull_tiles(constant DLParams& p [[buffer(NFBufferIndexPass)]],
                          device uint* args [[buffer(NFBufferIndexPass + 1)]],
                          device uint2* viewWork [[buffer(NFBufferIndexPass + 2)]],
                          device float4* viewTileInfo [[buffer(NFBufferIndexPass + 3)]],
                          device uint2* panoWork [[buffer(NFBufferIndexPass + 4)]],
                          device float4* panoTileInfo [[buffer(NFBufferIndexPass + 5)]],
                          constant AtmosphereParams& atmo [[buffer(NFBufferIndexPass + 6)]],
                          constant DLMirrors& mirrors [[buffer(NFBufferIndexPass + 7)]],
                          device uint2* mirrorWork [[buffer(NFBufferIndexPass + 8)]],
                          device float4* mirrorTileInfo [[buffer(NFBufferIndexPass + 9)]],
                          constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                          uint tid [[thread_position_in_grid]]) {
    if (tid >= p.counts.x) return;
    NFDistantLightTile tile = scene.distantLightTiles[tid];
    float3 lo = tile.boundsMin.xyz - 1.0f, hi = tile.boundsMax.xyz + 1.0f;
    float n = float(tile.lightCount);
    viewTileInfo[tid] = float4(0.0f);
    panoTileInfo[tid] = float4(0.0f);

    // Mirrors: the same test as the view below, against the mirrored frustum of each plane, with
    // distances (thinning, fade) from the mirrored camera. The reflection's haze is worked out per tile
    // from the mirrored camera, which is the length of the real path (eye -> pane -> light).
    // The reflection is 5-10 % as bright as the view, so it is thinned harder (fewer, brighter lights:
    // the same energy).
    uint mirrorCount = min(mirrors.count.x, uint(DL_MAX_MIRRORS));
    float mirrorPerUnit = p.thinning.z * as_type<float>(mirrors.count.y);
    for (uint m = 0; m < mirrorCount; ++m) {
        DLMirror mr = mirrors.mirrors[m];
        float3 mc = mr.camera.xyz;
        float2 range = dl_box_range(mc, lo, hi);
        if (range.x > p.fade.z || range.y < p.fade.x) continue;
        bool inside = true;
        for (uint i = 0; i < 6; ++i) {
            float4 pl = mr.frustum[i];
            if (dot(pl.xyz, select(lo, hi, pl.xyz >= 0.0f)) + pl.w < 0.0f) { inside = false; break; }
        }
        if (!inside) continue;
        float3 centre = 0.5f * (lo + hi);
        float mDistance = max(length(centre - mc), range.x);
        float keep = dl_tile_keep(tile, mc, mDistance, p.thinning.w, mirrorPerUnit, p.thinning.x, p.thinning.y);
        uint count = uint(ceil(keep));
        float3 t = atmo_view_transmittance(atmo, mc, centre) * dl_cloud_mean_transmittance(atmo, mc, centre);
        mirrorTileInfo[m * p.counts.x + tid] = float4(float(count), keep - float(count - 1u), n / keep,
                                                      as_type<float>(dl_pack_unorm10(t)));
        dl_emit_lights(args, DL_ARG_MIRROR, DL_STAT_MIRROR, mirrorWork, p.counts.w, tid | (m << 24), count);
    }

    // Panorama: every direction around panoCamera, this frame's slice of the tiles only.
    bool inSlice = p.panoSlice.y <= 1u || (tid % p.panoSlice.y) == p.panoSlice.x;
    if (p.panorama.w > 0.0f && inSlice) {
        float3 pc = p.panoCamera.xyz;
        float pNear = length(clamp(pc, lo, hi) - pc);
        float pFar = length(select(lo, hi, pc < 0.5f * (lo + hi)) - pc);
        if (pNear <= p.fade.z && pFar >= p.fade.x) {
            float pDistance = max(length(0.5f * (lo + hi) - pc), pNear);
            float texelSolidAngle = (2.0f * NF_PI / p.panorama.x) * (NF_PI / p.panorama.y);
            float keep = dl_tile_keep(tile, pc, pDistance, texelSolidAngle, p.panorama.z, 0.0f, 1.0f);
            uint count = uint(ceil(keep));
            // Fog and air between the camera and the tile centre (the same medium the fog pass
            // integrates); it hardly changes across a 250 m tile, so it is worked out once here.
            float3 t = atmo_view_transmittance(atmo, pc, 0.5f * (lo + hi)) * dl_cloud_mean_transmittance(atmo, pc, 0.5f * (lo + hi));
            panoTileInfo[tid] = float4(float(count), keep - float(count - 1u), n / keep, as_type<float>(dl_pack_unorm10(t)));
            dl_emit_chunks(args, DL_ARG_PANO, DL_STAT_PANO, panoWork, p.counts.y, tid, count);
        }
    }

    float3 camera = p.camera.xyz;
    float nearest = length(clamp(camera, lo, hi) - camera);
    float farthest = length(select(lo, hi, camera < 0.5f * (lo + hi)) - camera);
    if (nearest > p.fade.z || farthest < p.fade.x) return;
    float distance = max(length(0.5f * (lo + hi) - camera), nearest);

    // View: AABB against the frustum planes (the infinite far plane always passes).
    for (uint i = 0; i < 6; ++i) {
        float4 pl = p.planes[i];
        float3 v = select(lo, hi, pl.xyz >= 0.0f);
        if (dot(pl.xyz, v) + pl.w < 0.0f) return;
    }
    float keep = dl_tile_keep(tile, camera, distance, p.thinning.w, p.thinning.z, p.thinning.x, p.thinning.y);
    uint count = uint(ceil(keep));
    float3 t = atmo_view_transmittance(atmo, camera, 0.5f * (lo + hi));
    viewTileInfo[tid] = float4(float(count), keep - float(count - 1u), n / keep, as_type<float>(dl_pack_unorm10(t)));
    dl_emit_chunks(args, DL_ARG_VIEW, DL_STAT_VIEW, viewWork, p.counts.y, tid, count);
}

// Smooth, zero-mean noise in about [-1, 1]: three incommensurate sines per light.
static float dl_scintillation(float seed, float time) {
    float a = sin(6.2831853f * (0.9f + 1.7f * seed) * time + 40.0f * seed);
    float b = sin(6.2831853f * (2.3f + 1.3f * fract(seed * 7.13f)) * time + 17.0f * seed);
    float c = sin(6.2831853f * (0.37f + 0.4f * fract(seed * 3.71f)) * time + 5.0f * seed);
    return (a + 0.6f * b + 0.8f * c) * (1.0f / 2.4f);
}

// Intensity multiplier: twinkle growing with distance, and rare failing-lamp flicker.
static float dl_temporal(float seed, float distance, float time, constant DLParams& p) {
    float amount = p.twinkle.x * smoothstep(p.twinkle.y, p.twinkle.z, distance);
    float m = 1.0f + amount * dl_scintillation(seed, time);
    if (nf_random(uint(seed * 16777216.0f) ^ 0x5bd1e995u) < p.twinkle.w) {
        float s = sin(6.2831853f * 0.31f * time + 50.0f * seed) + 0.7f * sin(6.2831853f * 1.7f * time + 21.0f * seed);
        m *= mix(0.12f, 1.0f, smoothstep(-0.4f, 0.2f, s));
    }
    return max(m, 0.0f);
}

struct DLLight {
    float3 position;
    float3 intensity;     // cd, colour applied
    float size;           // emitter radius (m)
    float seed;
    float weight;         // thinning weight x boost
    float tileInfoW;      // tileInfo.w of the light's tile
    uint index;           // in scene.distantLights
};

static bool dl_fetch(constant NFSceneResources& scene, device const uint2* work, device const float4* tileInfo,
                     uint chunk, uint lane, uint capacity, thread DLLight& out) {
    if (chunk >= capacity) return false;
    uint2 item = work[chunk];
    float4 info = tileInfo[item.x];
    uint k = item.y + lane;
    uint count = uint(info.x);
    if (k >= count) return false;
    NFDistantLightTile tile = scene.distantLightTiles[item.x];
    NFDistantLight l = scene.distantLights[tile.firstLight + k];
    out.position = l.positionSize.xyz;
    out.size = l.positionSize.w;
    out.intensity = l.colorSeed.rgb;
    out.seed = l.colorSeed.w;
    out.weight = info.z * (k + 1u == count ? info.y : 1.0f);
    out.tileInfoW = info.w;
    out.index = tile.firstLight + k;
    return true;
}

// Solid angle (sr) of the OUTPUT pixel at pixel position `px`: pitch^2 * cos^3.
inline float dl_pixel_solid_angle(float2 px, constant NFFrameUniforms& frame) {
    float pitch = 2.0f * frame.tanHalfFovY * frame.invOutputSize.y;
    float2 ndc = nf_uv_to_ndc(px * frame.invOutputSize);
    float2 t = ndc * float2(frame.tanHalfFovY * frame.aspect, frame.tanHalfFovY);
    float cosTheta = rsqrt(1.0f + dot(t, t));
    return pitch * pitch * cosTheta * cosTheta * cosTheta;
}

struct DLPoint {
    float4 position [[position]];
    float size [[point_size]];
    float2 centre [[flat]];          // target pixels
    float invSqrt2Sigma [[flat]];    // 1 / (sqrt(2) sigma): the pixel-integrated kernel (view and panorama)
    float3 energy [[flat]];          // illuminance (lux) x footprint normalisation
    float haloRatio [[flat]];        // luminance of the haze-scattered light / luminance of the direct light
};

inline DLPoint dl_culled() {
    DLPoint o;
    o.position = float4(2.0f, 2.0f, -1.0f, 1.0f);     // outside the clip volume
    o.size = 1.0f;
    o.centre = 0.0f;
    o.invSqrt2Sigma = 0.0f;
    o.energy = 0.0f;
    o.haloRatio = 0.0f;
    return o;
}

static DLPoint dl_finish(DLLight l, float d, float2 px, float sigma, bool coreOnScreen, float3 T, float tLight, float factor,
                         constant DLParams& p, device atomic_uint* args, device DLStar* stars,
                         constant NFExposure& exposure, constant NFFrameUniforms& frame);

// How much of a light the opaque scene lets through, from the 4x4 render texels of depth
// around it (reverse-Z), weighted by a tent two texels wide. The texels split into two kinds:
//  - occluders: much nearer than the light (a mullion, the house, a near hill). They hide it,
//    weighted by their share of the tent, which gives soft silhouettes.
//  - background: about as far as the light: the ground or building it stands on, or a ridge in
//    front of it. The light sits on or above that surface, so it is hidden only when it is
//    behind the farthest of those texels (with 2 % to spare for the coarse terrain).
// The old test checked each of the 2x2 nearest texels on its own. On terrain seen at a grazing
// angle one render texel spans tens of metres of depth, so the texels in front of a street lamp
// hid it, and which ones those were changed with the jitter every frame: the city flickered
// with the camera standing still. The wide tent also makes silhouettes change smoothly as the
// jitter moves the footprint by up to half a texel.
//
// Returns x = the visibility, y and z = its lowest and highest value with the tent moved by
// half a texel each way (how far the jitter alone can move it), for the history clamp below.
inline float3 dl_depth_visibility(depth2d<float> depth, float2 rpx, float2 rsize, float lightDepth,
                                  constant NFFrameUniforms& frame) {
    // All 16 texels stay inside the valid region.
    float2 rpc = clamp(rpx, float2(2.0f), max(rsize - 2.0f, float2(2.0f)));
    float2 base = floor(rpc - 0.5f);                 // top-left texel of the central 2x2
    float2 corner = (base + 1.0f) * frame.invRenderCapacity;
    // Texel k (0..3) has its centre at base + k - 0.5; o = open (not an occluder).
    float4 g[4];
    float farthest = 1e30f;
    float4 o[4];
    for (int b = 0; b < 4; ++b) {
        int bx = b & 1, by = b >> 1;
        // gather order: (u0,v1) (u1,v1) (u1,v0) (u0,v0)
        g[b] = depth.gather(nf_point_clamp, corner, int2(2 * bx - 1, 2 * by - 1));
        bool4 occluder = g[b] > lightDepth * 1.5f;
        float4 background = select(g[b], float4(1e30f), occluder);
        farthest = min(farthest, min(min(background.x, background.y), min(background.z, background.w)));
        o[b] = select(float4(1.0f), float4(0.0f), occluder);
    }
    // A soft step over 5 % of depth, so a light just behind a ridge fades instead of popping.
    float behind = farthest < 1e30f ? saturate((lightDepth * 1.02f / max(farthest, 1e-30f) - 0.95f) / 0.05f) : 0.0f;
    float3 result = float3(0.0f, 1.0f, 0.0f);
    const float2 shifts[5] = { float2(0.0f), float2(-0.5f, -0.5f), float2(0.5f, -0.5f), float2(-0.5f, 0.5f), float2(0.5f, 0.5f) };
    for (int s = 0; s < 5; ++s) {
        float2 centre = rpc + shifts[s];
        float wx[4], wy[4];
        for (int k = 0; k < 4; ++k) {
            float2 dx = abs(base + float(k - 1) + 0.5f - centre);
            wx[k] = max(2.0f - dx.x, 0.0f);
            wy[k] = max(2.0f - dx.y, 0.0f);
        }
        float open = 0.0f, total = 0.0f;
        for (int b = 0; b < 4; ++b) {
            int bx = b & 1, by = b >> 1;
            float4 w = float4(wx[2 * bx] * wy[2 * by + 1], wx[2 * bx + 1] * wy[2 * by + 1],
                              wx[2 * bx + 1] * wy[2 * by], wx[2 * bx] * wy[2 * by]);
            open += dot(w, o[b]);
            total += dot(w, float4(1.0f));
        }
        float v = behind * open / max(total, 1e-6f);
        if (s == 0) result.x = v;
        result.y = min(result.y, v);
        result.z = max(result.z, v);
    }
    return result;
}

// Each light's visibility is averaged over frames, the way the temporal resolve averages the
// scene behind it: the depth buffer is drawn with a new jitter every frame, so near a
// silhouette (and behind trees) the visibility changes from frame to frame even with the
// camera still. The history is clamped to the range the jitter alone could give this frame,
// (plus a margin), so a light that a moving mullion covers or uncovers still follows quickly.
// One uint per scene light: high 16 bits = (frame index & 0x7fff) | 0x8000, low 16 = visibility.
#define DL_VIS_HISTORY_BLEND 0.2f
// Extra room around that range: trees and other fine geometry alias in the depth buffer
// itself, which moving the tent does not show.
#define DL_VIS_HISTORY_MARGIN 0.35f
inline float dl_visibility_history(device uint* history, uint index, float3 v, constant NFFrameUniforms& frame) {
    uint stored = history[index];
    uint stamp = (frame.frameIndex & 0x7fffu) | 0x8000u;
    uint expected = ((frame.frameIndex - 1u) & 0x7fffu) | 0x8000u;
    float result = v.x;
    if ((stored >> 16) == expected && (frame.flags & NFFrameFlagHistoryInvalid) == 0u) {
        float previous = clamp(float(stored & 0xffffu) * (1.0f / 65535.0f), v.y - DL_VIS_HISTORY_MARGIN, v.z + DL_VIS_HISTORY_MARGIN);
        result = mix(previous, v.x, DL_VIS_HISTORY_BLEND);
    }
    history[index] = (stamp << 16) | uint(saturate(result) * 65535.0f + 0.5f);
    return result;
}

// One point per light, vertex-pulled from the chunk list. Added onto `lit` (a copy of resolved
// whose alpha starts at 0): rgb = radiance, a = luminance of the haze-scattered (halo) light.
vertex DLPoint dl_view_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                              constant DLParams& p [[buffer(NFBufferIndexPass)]],
                              device const uint2* work [[buffer(NFBufferIndexPass + 1)]],
                              device const float4* tileInfo [[buffer(NFBufferIndexPass + 2)]],
                              depth2d<float> depth [[texture(0)]],
                              texture2d<float> glassFront [[texture(4)]],
                              depth2d<float> glassFrontDepth [[texture(5)]],
                              texture2d<float> cloudLayer [[texture(7)]],
                              texture2d<float> cloudLayerDepth [[texture(8)]],
                              device atomic_uint* args [[buffer(NFBufferIndexPass + 3)]],
                              device DLStar* stars [[buffer(NFBufferIndexPass + 4)]],
                              constant NFExposure& exposure [[buffer(NFBufferIndexPass + 5)]],
                              device uint* visHistory [[buffer(NFBufferIndexPass + 6)]],
                              constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                              constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    DLLight l;
    if (!dl_fetch(scene, work, tileInfo, iid, vid, p.counts.y, l)) return dl_culled();
    float d = length(l.position - p.camera.xyz);
    float nearFade = smoothstep(p.fade.x, p.fade.y, d);
    if (nearFade <= 0.0f || d > p.fade.z) return dl_culled();

    // Drawn at output resolution after the temporal resolve, with the
    // un-jittered projection, so a light sits still from frame to frame.
    float4 clip = frame.viewProjNoJitter * float4(l.position, 1.0f);
    if (clip.w <= frame.nearPlane) return dl_culled();
    float2 size = frame.outputSize;
    float2 px = nf_ndc_to_uv(clip.xy / clip.w) * size;
    // Footprint: never narrower than the minimum; wider when the emitter itself covers pixels.
    float sigma = min(max(p.fade.w, 0.5f * l.size / (d * p.camera.w)), p.misc.x / 6.0f);
    float margin = 3.0f * sigma + 1.0f;
    // A light just outside the frame can still reach into it with its star.
    bool starsOn = p.star.w > 0.0f;
    float starMargin = starsOn ? margin + p.starColor.w : margin;
    if (px.x < -starMargin || px.y < -starMargin || px.x > size.x + starMargin || px.y > size.y + starMargin) return dl_culled();
    bool coreOnScreen = px.x >= -margin && px.y >= -margin && px.x <= size.x + margin && px.y <= size.y + margin;

    // The depth and fog buffers are at render resolution and were drawn with
    // this frame's jitter: look the light up where they saw it.
    float4 clipJ = frame.viewProj * float4(l.position, 1.0f);
    float2 rsize = frame.renderSize;
    float2 rpx = nf_ndc_to_uv(clipJ.xy / clipJ.w) * rsize;
    float lightDepth = clipJ.z / clipJ.w;

    // Depth test against the opaque scene, soft at silhouettes, averaged over frames.
    float visibility = dl_visibility_history(visHistory, l.index,
                                             dl_depth_visibility(depth, rpx, rsize, lightDepth, frame), frame);
    if (visibility <= 0.0f) return dl_culled();

    // Haze between the camera and the light's tile (worked out in the cull).
    float3 T = dl_unpack_unorm10(as_type<uint>(l.tileInfoW));
    float tLight = max(nf_luminance(T), 1e-4f);
    // Glass between the camera and the light. The sprites are drawn after the glass was blended,
    // so they would skip its dimming: a clear pane lets through 1 - (its total reflectance),
    // which falls to ~40% when it is seen nearly edge-on. Front-most pane only.
    if (p.counts.z != 0u) {
        uint2 q = uint2(clamp(rpx, float2(0.0f), rsize - 1.0f));
        float reflectance = glassFront.read(q).w;
        if (reflectance > 0.0f && glassFrontDepth.read(q) > lightDepth) T *= saturate(1.0f - reflectance);
    }
    // Cloud between the camera and the light (CloudPass's resolved, un-jittered layer: a = its
    // transmittance up to the scene surface behind, cloudLayerDepth.x = the cloud's distance along
    // the ray). The lights are drawn after the fog composite put the clouds over the scene, so they
    // would sit on top of a deck in front of them: the camera above it, or lights on terrain above
    // its base. Only cloud nearer than the light dims it.
    if (p.panoSlice.z != 0u) {
        float2 cvalid = nf_render_valid(1.0f / float(p.panoSlice.z), frame);
        float2 cuv = nf_region_uv(px / size, cvalid, cloudLayer);
        float cloudT = cloudLayer.sample(nf_linear_clamp, cuv, level(0)).a;
        uint2 cq = uint2(clamp(px / size * cvalid, float2(0.0f), cvalid - 1.0f));
        float cloudDist = cloudLayerDepth.read(cq).x;
        float inFront = cloudDist > 0.0f ? saturate((d - cloudDist) / (0.05f * d)) : 0.0f;
        T *= mix(1.0f, saturate(cloudT), inFront);
    }
    // Double exposure: the lights are drawn after the temporal resolve, which applied it to the rest.
    T *= nf_far_exposure_gain(clip.w, frame);
    return dl_finish(l, d, px, sigma, coreOnScreen, T, tLight, nearFade * visibility, p, args, stars, exposure, frame);
}

// The lights seen in flat glass (PlanarMirrors.h): each light mirrored across a chosen plane and
// seen from the real camera, weighted by the mirror mask where it lands. Same chunk lists and
// thinning as the view; `work.x` is tile | mirror << 24, and `tileInfo` holds one row of tiles per
// mirror (w = the haze along the reflected path, from the mirrored camera).
vertex DLPoint dl_mirror_vertex(uint vid [[vertex_id]],
                                constant DLParams& p [[buffer(NFBufferIndexPass)]],
                                device const uint2* work [[buffer(NFBufferIndexPass + 1)]],
                                device const float4* tileInfo [[buffer(NFBufferIndexPass + 2)]],
                                device atomic_uint* args [[buffer(NFBufferIndexPass + 3)]],
                                device DLStar* stars [[buffer(NFBufferIndexPass + 4)]],
                                constant NFExposure& exposure [[buffer(NFBufferIndexPass + 5)]],
                                constant DLMirrors& mirrors [[buffer(NFBufferIndexPass + 6)]],
                                texture2d<float> mirrorMask [[texture(6)]],
                                constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    if (vid >= p.counts.w) return dl_culled();
    uint2 item = work[vid];
    uint tileIndex = item.x & 0xFFFFFFu, m = item.x >> 24;
    if (m >= min(mirrors.count.x, uint(DL_MAX_MIRRORS))) return dl_culled();
    float4 info = tileInfo[m * p.counts.x + tileIndex];
    uint k = item.y;
    uint count = uint(info.x);
    if (k >= count) return dl_culled();
    NFDistantLightTile tile = scene.distantLightTiles[tileIndex];
    NFDistantLight nl = scene.distantLights[tile.firstLight + k];
    DLLight l;
    l.position = nl.positionSize.xyz;
    l.size = nl.positionSize.w;
    l.intensity = nl.colorSeed.rgb;
    l.seed = nl.colorSeed.w;
    l.weight = info.z * (k + 1u == count ? info.y : 1.0f);

    DLMirror mr = mirrors.mirrors[m];
    float side = dot(mr.plane.xyz, l.position) + mr.plane.w;
    if (side <= 0.0f) return dl_culled();                 // behind the glass: not in this mirror
    float3 image = l.position - 2.0f * side * mr.plane.xyz;
    float d = length(image - p.camera.xyz);              // = eye -> pane -> light
    float nearFade = smoothstep(p.fade.x, p.fade.y, d);
    if (nearFade <= 0.0f || d > p.fade.z) return dl_culled();
    float4 clip = frame.viewProjNoJitter * float4(image, 1.0f);
    if (clip.w <= frame.nearPlane) return dl_culled();
    float2 size = frame.outputSize;
    float2 px = nf_ndc_to_uv(clip.xy / clip.w) * size;
    float sigma = min(max(p.fade.w, 0.5f * l.size / (d * p.camera.w)), p.misc.x / 6.0f);
    float margin = 3.0f * sigma + 1.0f;
    float starMargin = p.star.w > 0.0f ? margin + p.starColor.w : margin;
    if (px.x < -starMargin || px.y < -starMargin || px.x > size.x + starMargin || px.y > size.y + starMargin) return dl_culled();
    bool coreOnScreen = px.x >= -margin && px.y >= -margin && px.x <= size.x + margin && px.y <= size.y + margin;

    // The mirror mask (render size, un-jittered, resolved over frames): bilinear over the 2x2
    // around the image, counting only texels of this plane.
    float2 msize = frame.renderSize;                    // render-size texture: its valid region
    float2 mp = clamp(px * (msize / size), float2(1.0f), max(msize - 1.0f, float2(1.0f)));
    float2 muv = mp * frame.invRenderCapacity;
    float2 f = fract(mp - 0.5f);
    float4 mv = mirrorMask.gather(nf_point_clamp, muv, int2(0), component::x);   // (u0,v1) (u1,v1) (u1,v0) (u0,v0)
    float4 mid = mirrorMask.gather(nf_point_clamp, muv, int2(0), component::y);
    float4 w = float4((1.0f - f.x) * f.y, f.x * f.y, f.x * (1.0f - f.y), (1.0f - f.x) * (1.0f - f.y));
    float4 same = select(float4(0.0f), float4(1.0f), abs(mid - mr.camera.w) < 0.5f);
    float visibility = dot(w, mv * same);
    if (visibility <= 1e-5f) return dl_culled();

    float3 T = dl_unpack_unorm10(as_type<uint>(info.w));
    float tLight = max(nf_luminance(T), 1e-4f);
    // Double exposure, by the length of the reflected path (the mirror image is that far away).
    T *= nf_far_exposure_gain(clip.w, frame);
    return dl_finish(l, d, px, sigma, coreOnScreen, T, tLight, nearFade * visibility, p, args, stars, exposure, frame);
}

// The part both draws share: twinkle, energy, the diffraction star, and the point's footprint.
// `factor` scales the light (near fade x visibility); T is the haze in front of it.
static DLPoint dl_finish(DLLight l, float d, float2 px, float sigma, bool coreOnScreen, float3 T, float tLight, float factor,
                         constant DLParams& p, device atomic_uint* args, device DLStar* stars,
                         constant NFExposure& exposure, constant NFFrameUniforms& frame) {
    float2 size = frame.outputSize;
    bool starsOn = p.star.w > 0.0f;
    float temporal = dl_temporal(l.seed, d, p.misc.z, p);
    float3 e = l.intensity * T * (l.weight * factor * temporal / (d * d));
    float omega = dl_pixel_solid_angle(clamp(px, float2(0.0f), size), frame);

    // Diffraction star. Its strength follows the light's energy alone (never the pixels it lands
    // in), so it does not flicker as the light crosses pixel centres. Spikes are drawn out to where
    // they fade below what the exposure can show; stars shorter than p.star.w are not drawn, and
    // fade in between that length and 1.5x it. The light the spikes carry is taken from the core.
    if (starsOn) {
        float3 amplitude = e * (p.star.x / omega) * p.starColor.rgb;
        float ex = exposure.exposure > 0.0f ? exposure.exposure : frame.exposure;
        const float crossPeak = 0.39894228f / DL_SPIKE_SIGMA;      // the Gaussian cross-section at its centre
        float len = sqrt(max(nf_luminance(amplitude) * crossPeak * ex / p.starLimits.x, 0.0f));
        float fadeIn = smoothstep(p.star.w, 1.5f * p.star.w, len);
        if (fadeIn > 0.0f) {
            len = min(len, p.starColor.w);
            uint index = atomic_fetch_add_explicit(&args[DL_ARG_STAR + 1u], 1u, memory_order_relaxed);
            if (index < uint(p.starLimits.y)) {
                // The spikes' share of the light, from the profile as drawn. Over the cap,
                // the spikes are scaled down together with what they take from the core.
                float3 share = fadeIn * p.star.x * p.starColor.rgb * p.starLimits.z * dl_spike_integral(len);
                float most = max(share.r, max(share.g, share.b));
                float cap = most > DL_MAX_SPIKE_SHARE ? DL_MAX_SPIKE_SHARE / most : 1.0f;
                stars[index].centreLength = float4(px, len, 0.0f);
                stars[index].amplitude = float4(amplitude * (fadeIn * cap), 0.0f);
                e *= 1.0f - share * cap;
            }
        }
    }
    if (!coreOnScreen) return dl_culled();

    // rgba16Float holds at most 65504: a light bright enough to go past `starLimits.w` in one pixel is
    // spread over a wider footprint instead of being clipped. Clipping would change its energy as
    // it moves (more is lost at a pixel centre than at a corner) and make its glare flicker.
    float peak = max(e.r, max(e.g, e.b)) / (omega * max(1.0f, 6.2831853f * sigma * sigma));
    if (peak > p.starLimits.w) {
        sigma = min(max(sigma, sqrt(max(e.r, max(e.g, e.b)) / (6.2831853f * omega * p.starLimits.w))), p.misc.x / 6.0f);
    }
    DLPoint o;
    o.position = float4(nf_uv_to_ndc(px * frame.invOutputSize), 0.5f, 1.0f);
    // The square covers every pixel that overlaps +-3 sigma around the light
    // (pixel centres within 3 sigma + 0.5 of it).
    o.size = ceil(6.0f * sigma + 1.0f);
    o.centre = px;
    o.invSqrt2Sigma = 0.70710678f / sigma;
    // The fragment's pixel weights sum to 1, so the energy is passed as is.
    o.energy = e;
    o.haloRatio = (p.misc.w + p.halo.w) * (1.0f - tLight) / tLight;
    return o;
}

// erf(x) (Abramowitz & Stegun 7.1.26, |error| < 1.5e-7).
static float dl_erf(float x) {
    float ax = abs(x);
    float t = 1.0f / (1.0f + 0.3275911f * ax);
    float y = 1.0f - ((((1.061405429f * t - 1.453152027f) * t + 1.421413741f) * t - 0.284496736f) * t + 0.254829592f) * t * exp(-ax * ax);
    return copysign(y, x);
}

// Blended by hand: it reads the pixel under it from tile memory ([[color(0)]]) and adds to it, so the
// sum can be kept inside what a 16-bit float holds (fixed-function blending would overflow to inf).
fragment float4 dl_point_fragment(DLPoint in [[stage_in]], float4 dst [[color(0)]],
                                  constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]]) {
    // The share of the light's Gaussian that falls inside this pixel's square.
    // The shares add up to exactly 1 at any sub-pixel position and any width,
    // so a light narrower than a pixel stays one sharp pixel with all its energy.
    float2 e0 = (floor(in.position.xy) - in.centre) * in.invSqrt2Sigma;
    float2 e1 = e0 + in.invSqrt2Sigma;
    float2 share = 0.5f * (float2(dl_erf(e1.x), dl_erf(e1.y)) - float2(dl_erf(e0.x), dl_erf(e0.y)));
    float w = share.x * share.y;
    float omega = dl_pixel_solid_angle(in.position.xy, frame);
    float3 radiance = min(in.energy * (w / omega), float3(60000.0f));
    return float4(min(dst.rgb + radiance, float3(60000.0f)), dst.a + nf_luminance(radiance) * in.haloRatio);
}

// MARK: - Diffraction stars

struct DLStarVarying {
    float4 position [[position]];
    float2 centre [[flat]];          // output pixels
    float2 direction [[flat]];       // unit vector along this spike line
    float3 amplitude [[flat]];
    float length [[flat]];
};

// One thin quad per spike line (a line carries the two opposite spikes), instanced per star.
vertex DLStarVarying dl_star_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                    constant DLParams& p [[buffer(NFBufferIndexPass)]],
                                    device const DLStar* stars [[buffer(NFBufferIndexPass + 1)]],
                                    constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]]) {
    DLStarVarying o;
    o.centre = 0.0f; o.direction = float2(1.0f, 0.0f); o.amplitude = 0.0f; o.length = 0.0f;
    if (iid >= uint(p.starLimits.y)) {
        o.position = float4(2.0f, 2.0f, -1.0f, 1.0f);
        return o;
    }
    DLStar s = stars[iid];
    uint line = vid / 6u, corner = vid % 6u;
    float angle = p.star.z + float(line) * NF_PI / max(p.star.y, 1.0f);
    float2 dir = float2(cos(angle), sin(angle));
    float2 nrm = float2(-dir.y, dir.x);
    // Two triangles: (-1,-1) (1,-1) (1,1) / (-1,-1) (1,1) (-1,1).
    const float2 corners[6] = { float2(-1, -1), float2(1, -1), float2(1, 1), float2(-1, -1), float2(1, 1), float2(-1, 1) };
    float2 c = corners[corner];
    float len = s.centreLength.z;
    float2 px = s.centreLength.xy + dir * (c.x * len) + nrm * (c.y * DL_SPIKE_HALF_WIDTH);
    o.position = float4(nf_uv_to_ndc(px * frame.invOutputSize), 0.5f, 1.0f);
    o.centre = s.centreLength.xy;
    o.direction = dir;
    o.amplitude = s.amplitude.rgb;
    o.length = len;
    return o;
}

// A spike pixel: amplitude x Gaussian cross-section / r^2, starting outside the light's core and
// fading out over the last 40 % of its drawn length.
fragment float4 dl_star_fragment(DLStarVarying in [[stage_in]], float4 dst [[color(0)]]) {
    float2 offset = in.position.xy - in.centre;
    float along = abs(dot(offset, in.direction));
    float across = dot(offset, float2(-in.direction.y, in.direction.x));
    float cross = exp(-0.5f * across * across / (DL_SPIKE_SIGMA * DL_SPIKE_SIGMA)) * (0.39894228f / DL_SPIKE_SIGMA);
    float3 spike = min(in.amplitude * (cross * dl_spike_radial(along, in.length)), float3(60000.0f));
    return float4(min(dst.rgb + spike, float3(60000.0f)), dst.a);   // added by hand, as dl_point_fragment
}

// Halo, step 1: 4x4 box downsample of the halo light. `lit` is the picture with the lights drawn on
// it, alpha = their aureole luminance. The aureole's colour is taken from the lights in the same
// pixels (lit - resolved, rgb * a / luminance), since nearby lights share their haze. Where the
// lights are too faint to tell their colour from the picture under them, the pixel's own colour is used.
kernel void dl_halo_downsample(texture2d<float, access::read> lit [[texture(0)]],
                               texture2d<float, access::write> halo [[texture(1)]],
                               texture2d<float, access::read> resolved [[texture(2)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= halo.get_width() || gid.y >= halo.get_height()) return;
    uint2 size = uint2(lit.get_width(), lit.get_height());
    float3 sum = 0.0f;
    for (uint y = 0; y < 4; ++y) {
        for (uint x = 0; x < 4; ++x) {
            uint2 c = min(gid * 4u + uint2(x, y), size - 1u);
            float4 v = lit.read(c);
            if (v.a <= 0.0f) continue;
            float3 lights = max(v.rgb - resolved.read(c).rgb, 0.0f);
            float3 colour = nf_luminance(lights) > 0.01f * nf_luminance(v.rgb) ? lights : v.rgb;
            float lum = nf_luminance(colour);
            if (lum > 1e-8f) sum += colour * (v.a / lum);
        }
    }
    halo.write(float4(sum * (1.0f / 16.0f), 0.0f), gid);
}

// Halo, step 2: separable Gaussian blur (sigma = p.halo.z low-res texels).
kernel void dl_halo_blur(constant DLParams& p [[buffer(NFBufferIndexPass)]],
                         constant uint2& axis [[buffer(NFBufferIndexPass + 1)]],
                         texture2d<float, access::read> src [[texture(0)]],
                         texture2d<float, access::write> dst [[texture(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    int2 size = int2(src.get_width(), src.get_height());
    float sigma = p.halo.z;
    int radius = int(ceil(3.0f * sigma));
    float3 sum = 0.0f;
    float wsum = 0.0f;
    for (int i = -radius; i <= radius; ++i) {
        float w = exp(-0.5f * float(i * i) / (sigma * sigma));
        int2 c = clamp(int2(gid) + int2(axis) * i, int2(0), size - 1);
        sum += w * src.read(uint2(c)).rgb;
        wsum += w;
    }
    dst.write(float4(sum / wsum, 0.0f), gid);
}

// `lit` = resolved with alpha 0, when the temporal resolve did not write it this frame
// (MetalFX or native upscaling).
kernel void dl_copy_base(texture2d<float, access::read> resolved [[texture(0)]],
                         texture2d<float, access::write> lit [[texture(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= lit.get_width() || gid.y >= lit.get_height()) return;
    lit.write(float4(resolved.read(gid).rgb, 0.0f), gid);
}

// lit's colour into resolved, keeping resolved's alpha (the history's sample weight). Only when no
// DistantLightsPanoramaPass can point `resolved` at lit for the rest of the frame.
kernel void dl_copy_back(texture2d<float, access::read> lit [[texture(0)]],
                         texture2d<float, access::read_write> resolved [[texture(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= resolved.get_width() || gid.y >= resolved.get_height()) return;
    resolved.write(float4(lit.read(gid).rgb, resolved.read(gid).a), gid);
}

// MARK: - Panorama

vertex DLPoint dl_panorama_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant DLParams& p [[buffer(NFBufferIndexPass)]],
                                  device const uint2* work [[buffer(NFBufferIndexPass + 1)]],
                                  device const float4* tileInfo [[buffer(NFBufferIndexPass + 2)]],
                                  constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    DLLight l;
    if (!dl_fetch(scene, work, tileInfo, iid, vid, p.counts.y, l)) return dl_culled();
    float3 toLight = l.position - p.panoCamera.xyz;
    float d = length(toLight);
    float nearFade = smoothstep(p.fade.x, p.fade.y, d);
    if (nearFade <= 0.0f || d > p.fade.z) return dl_culled();
    // Reflections are not fogged afterwards, so the light carries its full extinction here,
    // from the same medium the fog pass integrates (per tile, see dl_cull_tiles).
    float3 t = dl_unpack_unorm10(as_type<uint>(l.tileInfoW));
    float2 size = p.panorama.xy;
    float2 px = fw_panorama_uv(toLight / d) * size;
    float sigma = p.fade.w;
    DLPoint o;
    o.position = float4(nf_uv_to_ndc(px / size), 0.5f, 1.0f);
    // The same kernel as the view (dl_finish / dl_point_fragment): the Gaussian integrated over each
    // texel's square, on a square covering every texel within 3 sigma. The texel weights then sum to 1
    // (to 0.5 % at the 3-sigma cut) wherever the light falls inside a texel. The panorama used to sample
    // the Gaussian at texel centres: at this sigma (0.446 texel) that summed to 0.916 on a texel corner
    // and 1.086 on a texel centre, so a light's energy changed by +-8.5 % each time the panorama was rebuilt.
    o.size = ceil(6.0f * sigma + 1.0f);
    o.centre = px;
    o.invSqrt2Sigma = 0.70710678f / sigma;
    // Divide by the texel's solid angle here: it only depends on the row.
    float omega = fw_panorama_texel_solid_angle(px.y, size);
    o.energy = l.intensity * (l.weight * nearFade * t / (d * d)) / omega;
    return o;
}

fragment float4 dl_panorama_fragment(DLPoint in [[stage_in]]) {
    float2 e0 = (floor(in.position.xy) - in.centre) * in.invSqrt2Sigma;
    float2 e1 = e0 + in.invSqrt2Sigma;
    float2 share = 0.5f * (float2(dl_erf(e1.x), dl_erf(e1.y)) - float2(dl_erf(e0.x), dl_erf(e0.y)));
    return float4(min(in.energy * (share.x * share.y), float3(60000.0f)), 0.0f);
}
