// IrradianceCache.metal — updates the world-space irradiance cache (see
// IrradianceCache.h). Run by DiffuseGIPass before its own trace.
//
// Each SIMD group of 32 threads updates one probe: every thread traces one ray
// (spherical Fibonacci directions, randomly rotated each update), lights the
// hit with HitLighting.h (which reads the cache itself, so bounces add up over
// updates), and the group reduces the results into L1 SH with simd_sum. The
// result is blended into the probe with hysteresis. Slots whose world
// coordinate changed (the clipmap scrolled) are reset. Probes that see mostly
// back faces are inside geometry and are switched off.
//
// One writer per probe, and no reads of half-written probes: probe rays read
// the cache while it is being updated, so the update kernel only reads the
// cache buffers and writes its results to a staging area (one entry per probe
// it updates); `rt_cache_commit` then copies them into the cache in a second
// dispatch. Every ray of one update sees the cache as it was before that
// dispatch, so the result does not depend on the order the GPU runs the probe
// groups in (it used to: two runs of the same frames gave different probes).

#include "HitLighting.h"

static float3x3 rt_random_rotation(uint seed) {
    float u1 = nf_random(seed), u2 = nf_random(seed ^ 0x9e3779b9u), u3 = nf_random(seed ^ 0x7f4a7c15u);
    // Uniform random quaternion (Shoemake).
    float s1 = sqrt(1.0f - u1), s2 = sqrt(u1);
    float4 q = float4(s1 * sin(2.0f * NF_PI * u2), s1 * cos(2.0f * NF_PI * u2), s2 * sin(2.0f * NF_PI * u3), s2 * cos(2.0f * NF_PI * u3));
    float x = q.x, y = q.y, z = q.z, w = q.w;
    return float3x3(float3(1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y)),
                    float3(2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x)),
                    float3(2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y)));
}

// Staged result of one probe update (the probe and its distance map) for
// rt_cache_commit. `target` is the probe index, RT_CACHE_NO_TARGET when the
// group wrote nothing.
#define RT_CACHE_NO_TARGET 0xFFFFFFFFu

kernel void rt_cache_update(device const RTCacheProbe* probes [[buffer(NFBufferIndexPass)]],
                            constant RTCacheParams& cp [[buffer(NFBufferIndexPass + 1)]],
                            constant RTCacheUpdate& up [[buffer(NFBufferIndexPass + 2)]],
                            device const half2* visibility [[buffer(NFBufferIndexPass + 3)]],
                            constant NFLightingResources& lighting [[buffer(NFBufferIndexPass + 4)]],
                            device RTCacheProbe* stagedProbes [[buffer(NFBufferIndexPass + 5)]],
                            device half2* stagedVisibility [[buffer(NFBufferIndexPass + 6)]],
                            device uint* stagedTarget [[buffer(NFBufferIndexPass + 7)]],
                            constant uint& groupOffset [[buffer(NFBufferIndexPass + 8)]],
                            texture2d<float> skyLUT [[texture(0)]],
                            constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                            constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                            uint tid [[thread_position_in_grid]],
                            uint lane [[thread_index_in_simdgroup]]) {
    // `local`: this dispatch's staging entry; `group`: the probe update of this
    // frame it processes (a frame's updates may be split over several dispatches).
    uint local = tid / RT_CACHE_RAYS;
    uint group = groupOffset + local;
    uint total = up.count.x + up.count.y + up.count.z;
    if (group >= total) return;
    if (lane == 0u) stagedTarget[local] = RT_CACHE_NO_TARGET;
    uint c = group < up.count.x ? 0u : (group < up.count.x + up.count.y ? 1u : 2u);
    uint k = group - up.firstGroup[c];
    uint slot = k * up.period[c] + up.phase[c];
    if (slot >= RT_CACHE_PROBES_PER_CASCADE) return;

    // Which world coordinate this slot holds: the one in the window with this residue.
    int3 s = int3(slot % RT_CACHE_RES, (slot / RT_CACHE_RES) % RT_CACHE_RES, slot / (RT_CACHE_RES * RT_CACHE_RES));
    int3 lo = cp.base[c].xyz;
    int3 coord = lo + (((s - lo) % RT_CACHE_RES) + RT_CACHE_RES) % RT_CACHE_RES;
    float spacing = cp.spacing[c];
    float3 probePos = float3(coord) * spacing;
    uint index = c * RT_CACHE_PROBES_PER_CASCADE + slot;

    // coord.w: bits 0-3 state, bit 4 "far from surfaces", bits 8-15 number of
    // updates (capped), bits 16-23 the light epoch of the last update.
    RTCacheProbe old = probes[index];
    int oldState = old.coord.w & 0x0F;
    int oldCount = (old.coord.w >> 8) & 0xFF;
    uint oldEpoch = uint(old.coord.w >> 16) & RT_CACHE_EPOCH_MASK;
    uint epoch = up.count.w & RT_CACHE_EPOCH_MASK;
    bool same = all(old.coord.xyz == coord) && oldState != RT_PROBE_EMPTY;
    // Probes inside geometry are never sampled, and probes far from any surface
    // are never used by surface lookups: refresh them only on one turn in eight.
    // Far probes are still read by rays that leave their own cascade
    // (rt_far_radiance, probe rays continuing into a coarser cascade), so they
    // do not idle while the lighting settles (cold start, light-change boost)
    // nor until they have been updated once since the last lighting change.
    bool farIdle = (old.coord.w & RT_PROBE_FAR_BIT) != 0 && (up.count.w & RT_CACHE_NO_IDLE) == 0u && oldEpoch == epoch;
    bool idle = oldState == RT_PROBE_INSIDE || farIdle;
    if (same && idle && ((frame.frameIndex / up.period[c] + index) % 8u) != 0u) return;

    RTLightingContext ctx;
    ctx.probes = probes;
    ctx.cacheVisibility = visibility;
    ctx.cacheParams = &cp;
    ctx.hasGlass = false;          // probe rays pass through glass
    ctx.lighting = &lighting;
    ctx.hasShadowMaps = (cp.info.w & 4u) != 0u;
    ctx.skyLUT = skyLUT;
    ctx.hasCache = cp.info.x != 0u;
    ctx.hasSkyLUT = (cp.info.w & 1u) != 0u;
    ctx.emissiveClamp = 2000.0f;

    // Spherical Fibonacci direction, randomly rotated per probe and update.
    uint seed = nf_hash(uint3(index, frame.frameIndex, 0x51ed27u));
    float i = float(lane) + 0.5f;
    float z = 1.0f - 2.0f * i / float(RT_CACHE_RAYS);
    float r = sqrt(max(0.0f, 1.0f - z * z));
    float phi = float(lane) * 2.399963229728653f;
    float3 dir = normalize(rt_random_rotation(seed) * float3(r * cos(phi), r * sin(phi), z));

    float maxVis = spacing * 2.0f;
    // Probe rays stop after RT_CACHE_RAY_CELLS cells of their cascade; beyond
    // that the coarser view (cache seen from the ray's end) or the sky stands in.
    float rayLength = min(cp.tuning.w, spacing * RT_CACHE_RAY_CELLS);
    float3 T = 1.0f;
    NFRayHit h = rt_trace_opaque(scene, probePos, dir, 0.0f, rayLength);
    float3 radiance;
    float distance;
    float back = 0.0f;
    float hitDistance = h.hit ? h.distance : 1.0e9f;
    if (!h.hit) {
        float3 L;
        float3 Pe = probePos + dir * rayLength;
        bool far = rayLength < cp.tuning.w && c < 2u && !rt_beyond_scene_top(scene, Pe, dir)
                   && rt_cache_radiance(probes, visibility, cp, Pe, -dir, -dir, dir, L);
        radiance = far ? L : rt_sky_radiance(scene, ctx, dir) * T;
        distance = maxVis;
    } else {
        float2 u = rt_white_noise(uint2(index, lane), frame.frameIndex, 5u);
        RTHitResult hr = rt_shade_hit(scene, ctx, h, probePos, dir, u, nf_hash(seed + lane), 0u);
        radiance = hr.radiance * T;
        distance = min(h.distance, maxVis);
        if (hr.backFace) { back = 1.0f; distance *= 0.2f; radiance = 0.0f; }
    }
    radiance = rt_clamp_luminance(rt_sanitize(radiance), 1000.0f);

    float4 Y = rt_sh_basis(dir) * (4.0f * NF_PI / float(RT_CACHE_RAYS));
    float4 shR = simd_sum(Y * radiance.r);
    float4 shG = simd_sum(Y * radiance.g);
    float4 shB = simd_sum(Y * radiance.b);
    float backFraction = simd_sum(back) / float(RT_CACHE_RAYS);
    bool farFromSurfaces = simd_min(hitDistance) > 2.5f * spacing;

    // Distance map: each lane filters two texels from the 32 rays (cosine-power lobe).
    device const half2* vis = visibility + index * RT_CACHE_VIS_TEXELS;
    device half2* visOut = stagedVisibility + local * RT_CACHE_VIS_TEXELS;
    for (uint t = lane; t < RT_CACHE_VIS_TEXELS; t += RT_CACHE_RAYS) {
        float2 e = (float2(t % RT_CACHE_VIS_RES, t / RT_CACHE_VIS_RES) + 0.5f) / float(RT_CACHE_VIS_RES) * 2.0f - 1.0f;
        float3 td = nf_oct_decode(e);
        float2 sum = 0.0f;
        float wsum = 0.0f;
        for (uint k2 = 0; k2 < RT_CACHE_RAYS; ++k2) {
            float3 rd = simd_shuffle(dir, ushort(k2));
            float rdist = simd_shuffle(distance, ushort(k2));
            float w = pow(saturate(dot(td, rd)), 10.0f);
            sum += w * float2(rdist, rdist * rdist);
            wsum += w;
        }
        float2 m = wsum > 1e-4f ? sum / wsum : float2(maxVis, maxVis * maxVis);
        float2 prev = float2(vis[t]);
        visOut[t] = half2(same && wsum > 1e-4f ? mix(m, prev, 0.85f) : (same ? prev : m));
    }

    if (lane != 0u) return;
    RTCacheProbe p;
    // Plain running mean for the first updates, then exponential with hysteresis.
    float hy = same ? min(cp.tuning.x, float(oldCount) / float(oldCount + 1)) : 0.0f;
    if (same && oldState == RT_PROBE_VALID && oldCount >= 4) {
        // React faster to big changes (a light switched on or off).
        float oldL = nf_luminance(float3(old.shR.x, old.shG.x, old.shB.x));
        float newL = nf_luminance(float3(shR.x, shG.x, shB.x));
        float change = abs(newL - oldL) / max(max(newL, oldL), 1e-4f);
        hy *= 1.0f - 0.6f * smoothstep(0.6f, 0.95f, change);
    }
    p.shR = mix(shR, old.shR, hy);
    p.shG = mix(shG, old.shG, hy);
    p.shB = mix(shB, old.shB, hy);
    int count = same ? min(oldCount + 1, 255) : 1;
    p.coord = int4(coord, (backFraction > 0.25f ? RT_PROBE_INSIDE : RT_PROBE_VALID)
                          | (farFromSurfaces ? RT_PROBE_FAR_BIT : 0) | (count << 8) | int(epoch << 16));
    stagedProbes[local] = p;
    stagedTarget[local] = index;
}

// Copies the staged updates of one rt_cache_update dispatch into the cache:
// one thread per distance-map texel, the first of each probe also copies the SH.
kernel void rt_cache_commit(device RTCacheProbe* probes [[buffer(NFBufferIndexPass)]],
                            device half2* visibility [[buffer(NFBufferIndexPass + 3)]],
                            device const RTCacheProbe* stagedProbes [[buffer(NFBufferIndexPass + 5)]],
                            device const half2* stagedVisibility [[buffer(NFBufferIndexPass + 6)]],
                            device const uint* stagedTarget [[buffer(NFBufferIndexPass + 7)]],
                            constant uint& groupCount [[buffer(NFBufferIndexPass + 8)]],
                            uint tid [[thread_position_in_grid]]) {
    uint local = tid / RT_CACHE_VIS_TEXELS;
    uint t = tid % RT_CACHE_VIS_TEXELS;
    if (local >= groupCount) return;
    uint index = stagedTarget[local];
    if (index == RT_CACHE_NO_TARGET) return;
    visibility[index * RT_CACHE_VIS_TEXELS + t] = stagedVisibility[local * RT_CACHE_VIS_TEXELS + t];
    if (t == 0u) probes[index] = stagedProbes[local];
}
