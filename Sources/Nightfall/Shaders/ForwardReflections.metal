// ForwardReflections.metal — reflections of the front-most water or glass surface.
// Owner: forward group. Run by ForwardReflections.swift (from WaterPass); read by
// Water.metal and Transparent.metal through fw_front_reflection (ForwardShading.h).
//
// Water and glass used to trace a reflection ray in every fragment of every layer.
// On GPUs that walk the BVH in software (M1/M2) that cost 10–30 ms. Now:
//
//   1. A cheap raster pre-pass (water_front_fragment, transparent_front_fragment)
//      writes the front-most reflective surface into `fw.front` (normal, roughness,
//      reflectance) and `fw.frontDepth`.
//   2. fwr_trace, at reduced resolution: the centre pixel of each 4x4 block (2x2
//      with NIGHTFALL_FWR_SCALE=2), one mirror-direction ray. It traces only where the reflection can be seen. The expected
//      contribution, reflectance x exposure x a cheap guess of the reflected
//      radiance, must reach about 1/300 of display white. Elsewhere, and where a
//      ray misses, it stores the sky only: the consumers add the distant-city
//      panorama per pixel (fw_front_miss_fraction). Rays go screen first, then the BVH (opaque only:
//      glass and water are skipped), and light bulbs are left out of hits because
//      the forward shaders add each light's highlight analytically. So each light
//      is counted once.
//   3. fwr_temporal: blend each sample with its neighbours on the same surface,
//      then a short running average, reprojecting with the motion of the
//      reflected image (the virtual point behind the mirror), clamped to the
//      current neighbourhood.
//
// Panes and water behind the front-most surface use sky + panorama only.

#include "HybridTrace.h"
#include "Denoise.h"
#include "ForwardPanorama.h"
#include "Sky.h"
#include "ColorScience.h"

// Keep in sync with ForwardReflections.swift (FWRParams).
struct FWRParams {
    uint2 offset;          // this frame's pixel inside each block
    uint flags;            // 1 screen trace, 2 BVH, 4 history valid, 8 cache, 16 sky LUT, 32 shadow maps, 64 fog
    uint frame;
    float threshold;       // contribution needed to trace (exposed, linear display units)
    float maxDistance;     // BVH ray length (m)
    float emissiveClamp;
    float historyWeight;   // smallest weight of a new sample (running average up to 1/weight samples)
    uint screenSteps;      // screen-space trace iterations
    uint block;            // pixels per traced sample along each axis (2 or 4)
};

inline float3 fwr_cheap(texture2d<float> sky, texture2d<float> panorama, float3 dir, bool hasSky) {
    float3 s = hasSky ? nf_sample_sky(sky, dir) : float3(0.0f);
    return s + fw_distant_light_panorama(panorama, dir);
}

kernel void fwr_trace(texture2d<float> front [[texture(0)]],
                      depth2d<float, access::read> frontDepth [[texture(1)]],
                      texture2d<float> hiz [[texture(2)]],
                      texture2d<float> gNormal [[texture(3)]],
                      texture2d<float> gEmissive [[texture(4)]],
                      texture2d<float> velocity [[texture(5)]],
                      texture2d<float> colorHistory [[texture(6)]],
                      texture3d<float> fogVolume [[texture(7)]],
                      texture2d<float> skyLUT [[texture(8)]],
                      texture2d<float> panorama [[texture(9)]],
                      texture2d<float> sceneColor [[texture(10)]],
                      texture2d<float, access::write> outRaw [[texture(11)]],
                      texture2d<float, access::write> outGuide [[texture(12)]],
                      constant FWRParams& p [[buffer(NFBufferIndexPass)]],
                      device const RTCacheProbe* probes [[buffer(NFBufferIndexPass + 1)]],
                      constant RTCacheParams& cp [[buffer(NFBufferIndexPass + 2)]],
                      device const half2* cacheVisibility [[buffer(NFBufferIndexPass + 3)]],
                      constant NFLightingResources& lighting [[buffer(NFBufferIndexPass + 4)]],
                      constant NFExposure& exposure [[buffer(NFBufferIndexPass + 5)]],
                      constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                      constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                      uint2 gid [[thread_position_in_grid]]) {
    uint2 size = uint2(frame.renderSize);   // valid region of the render-size textures
    if (any(float2(gid) >= nf_render_valid(1.0f / float(p.block), frame))) return;
    uint2 pixel = min(gid * p.block + p.offset, size - 1u);
    float4 f = front.read(pixel);
    if (f.w <= 0.0f) {                                  // no water or glass here
        outRaw.write(float4(0.0f, 0.0f, 0.0f, 1.0e4f), gid);
        outGuide.write(float4(0.0f), gid);
        return;
    }
    float2 uv = (float2(pixel) + 0.5f) * frame.invRenderSize;
    float depth = frontDepth.read(pixel);
    float3 P = nf_world_position(uv, depth, frame);
    float3 cam = frame.cameraPosition.xyz;
    float lin = nf_linear_depth(depth, frame);
    float3 V = normalize(cam - P);
    float3 N = nf_oct_decode(f.xy);
    if (dot(N, V) < 0.0f) N = -N;
    float3 R = reflect(-V, N);
    float roughness = f.z, reflectance = f.w;
    bool hasSky = (p.flags & 16u) != 0u;
    float3 cheap = fwr_cheap(skyLUT, panorama, R, hasSky);

    // Expected contribution: the brightest of the sky/panorama and the screen at a
    // few points along the reflected ray (what the ray could plausibly hit).
    float guess = nf_luminance(cheap);
    for (uint k = 0; k < 4; ++k) {
        float4 c = frame.viewProjNoJitter * float4(P + R * (1.5f * float(1u << (2u * k))), 1.0f);   // 1.5, 6, 24, 96 m
        if (c.w <= 0.0f) continue;
        float2 q = nf_ndc_to_uv(c.xy / c.w);
        if (any(q < 0.0f) || any(q > 1.0f)) continue;
        guess = max(guess, nf_luminance(sceneColor.sample(nf_linear_clamp, nf_render_uv(q, frame), level(0)).rgb));
    }
    bool trace = reflectance * nf_exposure_value(exposure, frame) * guess >= p.threshold && roughness < 0.6f && (p.flags & 3u) != 0u;

    // A miss stores the sky only. The city lights (the panorama) are added by Water.metal and
    // Transparent.metal per pixel, in each pixel's own mirror direction, weighted by how much
    // of this sample missed (fw_front_miss_fraction). Stored here, each light would be blurred
    // by the block grid and the 3x3 filter below into a soft blob many pixels wide, which reads
    // as a grey veil over the glass and a smear on the water.
    float3 skyOnly = (hasSky ? nf_sample_sky(skyLUT, R) : float3(0.0f)) + nf_sky_planet_disc(*scene.uniforms, R);
    float3 radiance = skyOnly;
    float distance = FW_MISS_DISTANCE;
    if (trace) {
        RTLightingContext ctx;
        ctx.probes = probes;
        ctx.cacheVisibility = cacheVisibility;
        ctx.cacheParams = &cp;
        ctx.skyLUT = skyLUT;
        ctx.hasGlass = false;                           // opaque only: skip glass and water
        ctx.hasCache = (p.flags & 8u) != 0u;
        ctx.hasSkyLUT = hasSky;
        ctx.emissiveClamp = p.emissiveClamp;
        ctx.lighting = &lighting;
        ctx.hasShadowMaps = (p.flags & 32u) != 0u;

        RTHybridTrace tr;
        tr.hiz = hiz;
        tr.gNormal = gNormal;
        tr.gEmissive = gEmissive;
        tr.velocity = velocity;
        tr.colorHistory = colorHistory;
        tr.fogVolume = fogVolume;
        tr.unfog = (p.flags & 64u) != 0u;
        tr.useScreen = (p.flags & 1u) != 0u;
        tr.useBVH = (p.flags & 2u) != 0u;
        tr.screen.maxDistance = 50.0f;
        tr.screen.maxIterations = p.screenSteps;
        tr.screen.thicknessBias = 0.03f;
        tr.screen.thicknessScale = 0.02f;
        tr.screen.minHitDistance = 2.0f * lin * rt_pixel_angle(frame);
        tr.maxDistance = p.maxDistance;
        tr.farIsSky = false;

        float3 origin = P + N * (0.005f + 0.001f * lin);
        // New random numbers each frame for lighting the hit (one random light
        // sample); the running average in fwr_temporal smooths them.
        uint seed = nf_hash(uint3(gid, p.frame * 7u + 5u));
        float2 u = float2(nf_random(seed), nf_random(seed ^ 0x9e3779b9u));
        // Always the mirror direction. Water's ripples already break the reflection
        // into streaks (the normal here is filtered to the block's footprint).
        // Random directions per sample left a visible grid after upsampling.
        RTHybridResult r = rt_trace_hybrid(scene, ctx, frame, tr, origin, R, u, seed, 0u);
        if (r.source == RT_SOURCE_SCREEN || r.source == RT_SOURCE_BVH) {
            radiance = r.radiance;
            distance = r.distance;
        } else if (r.source == RT_SOURCE_FAR) {
            radiance = skyOnly * r.radiance;            // r.radiance holds glass transmittance here
        }
    }
    radiance = min(rt_sanitize(radiance), float3(60000.0f));
    outRaw.write(float4(radiance, distance), gid);
    outGuide.write(float4(lin, roughness, 0.0f, 0.0f), gid);
}

// Running average: a new sample gets weight 1/n, where n counts the samples so far
// (at most 1/historyWeight). This averages out the random light sample used
// to light each hit, so a still view settles. n drops back when the history is rejected
// or had to be clamped a lot (something moved).
kernel void fwr_temporal(texture2d<float> raw [[texture(0)]],
                         texture2d<float> guide [[texture(1)]],
                         texture2d<float> prevAccum [[texture(2)]],
                         texture2d<float, access::write> outAccum [[texture(3)]],
                         depth2d<float, access::read> frontDepth [[texture(4)]],
                         texture2d<float> prevCount [[texture(5)]],
                         texture2d<float, access::write> outCount [[texture(6)]],
                         constant FWRParams& p [[buffer(NFBufferIndexPass)]],
                         constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                         uint2 gid [[thread_position_in_grid]]) {
    uint2 size = uint2(nf_render_valid(1.0f / float(p.block), frame));   // valid region
    if (gid.x >= size.x || gid.y >= size.y) return;
    float4 cur = raw.read(gid);
    float2 g = guide.read(gid).rg;
    float lin = g.x, roughness = g.y;
    if (lin <= 0.0f || (p.flags & 4u) == 0u) {
        outAccum.write(cur, gid);
        outCount.write(float4(1.0f), gid);
        return;
    }

    // Neighbourhood of this frame's samples on the same surface: its range (for
    // clamping the history) and its brightest other sample (for fireflies).
    float3 lo = float3(1e9f), hi = float3(0.0f);
    float maxOther = 0.0f;
    uint count = 0u;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            if (x == 0 && y == 0) continue;
            int2 q = clamp(int2(gid) + int2(x, y), int2(0), int2(size) - 1);
            float gl = guide.read(uint2(q)).r;
            if (gl <= 0.0f || abs(gl - lin) > 0.05f * lin) continue;
            float3 v = raw.read(uint2(q)).rgb;
            lo = min(lo, v); hi = max(hi, v);
            maxOther = max(maxOther, nf_luminance(v));
            ++count;
        }
    }
    // A sample brighter than all its neighbours, on a rough surface, is a ray that happened
    // to hit something small and bright: scale it down to the brightest neighbour. Not on
    // smooth glass and calm water: rays go in the exact mirror direction, so there such a
    // sample is a real small bright object (a lamp shade, the fire), hit by one ray of its
    // 4x4 block. Scaling it down made it flicker as the view moved: whether it survived
    // depended on how many rays happened to hit it.
    float l = nf_luminance(cur.rgb);
    float rough = smoothstep(0.15f, 0.35f, roughness);
    if (count >= 3u && l > maxOther) cur.rgb *= mix(1.0f, maxOther / max(l, 1e-6f), rough);
    lo = min(lo, cur.rgb); hi = max(hi, cur.rgb);

    // Each hit is lit with one random light sample, so single samples are noisy even
    // on a mirror. Blend in the neighbours on the same surface (weights 4/2/1).
    float3 sum = cur.rgb * 4.0f;
    float wsum = 4.0f;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            if (x == 0 && y == 0) continue;
            int2 q = clamp(int2(gid) + int2(x, y), int2(0), int2(size) - 1);
            float gl = guide.read(uint2(q)).r;
            if (gl <= 0.0f || abs(gl - lin) > 0.05f * lin) continue;
            float w = (x == 0 || y == 0) ? 2.0f : 1.0f;
            sum += min(raw.read(uint2(q)).rgb, hi) * w;
            wsum += w;
        }
    }
    cur.rgb = sum / wsum;
    // Reproject with the motion of the reflected image: a mirror shows a virtual point
    // `distance` behind the surface along the view ray.
    uint2 fullSize = uint2(frame.renderSize);
    uint2 pixel = min(gid * p.block + p.offset, fullSize - 1u);
    float2 uv = (float2(pixel) + 0.5f) * frame.invRenderSize;
    float3 P = nf_world_position(uv, frontDepth.read(pixel), frame);
    float3 cam = frame.cameraPosition.xyz;
    float3 Pv = P + normalize(P - cam) * min(cur.a, 1000.0f);
    float4 pc = frame.prevViewProjNoJitter * float4(Pv, 1.0f);
    float2 prevUV = nf_ndc_to_uv(pc.xy / pc.w);
    if (pc.w <= 0.0f || any(prevUV < 0.0f) || any(prevUV > 1.0f)) {
        outAccum.write(cur, gid);
        outCount.write(float4(1.0f), gid);
        return;
    }
    // The histories cover last frame's reduced region.
    float2 huv = nf_region_uv(prevUV, nf_prev_render_valid(1.0f / float(p.block), frame), prevAccum);
    float4 hist = prevAccum.sample(nf_linear_clamp, huv, level(0));
    float3 clamped = clamp(hist.rgb, lo, hi);
    float n = min(prevCount.sample(nf_point_clamp, huv, level(0)).r + 1.0f, 1.0f / max(p.historyWeight, 1e-3f));
    if (nf_luminance(abs(clamped - hist.rgb)) > 0.1f * max(nf_luminance(hi), 1e-4f)) n = min(n, 4.0f);
    outAccum.write(float4(mix(clamped, cur.rgb, 1.0f / n), cur.a), gid);
    outCount.write(float4(n), gid);
}
