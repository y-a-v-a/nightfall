// HybridTrace.h — trace one ray "screen first, then BVH" and return the
// radiance it brings back. Shared by DiffuseGI, Reflection and any pass that
// wants to trace a ray and light what it hits (water, glass).
// Owner: ray tracing group.
//
// 1. Screen trace against the Hi-Z pyramid (ScreenTrace.h). A valid hit reads
//    last frame's lit colour (sceneColorHistory) at the hit, reprojected with
//    the velocity buffer. Emission at the hit follows the same rules as BVH
//    hits (clamped; area-light bulbs removed, since the direct pass lights
//    them), so screen and BVH answers agree.
// 2. Where the screen has no answer, the BVH continues from the distance the
//    screen trace proved free. Hits are lit by rt_shade_hit (HitLighting.h).
// 3. A BVH miss returns the sky.
// The caller handles `RT_SOURCE_NONE*` (no BVH and no screen hit): usually the
// irradiance cache, then an ambient term or zero confidence.

#ifndef NF_HYBRID_TRACE_H
#define NF_HYBRID_TRACE_H

#include "HitLighting.h"
#include "ScreenTrace.h"
#include "Fog.h"

#define RT_SOURCE_SCREEN    0u   // answered from last frame's image
#define RT_SOURCE_BVH       1u   // BVH hit, lit by rt_shade_hit
#define RT_SOURCE_SKY       2u   // BVH miss: sky radiance
#define RT_SOURCE_NONE_FREE 3u   // no BVH; the screen trace saw nothing along the ray
#define RT_SOURCE_NONE      4u   // no BVH; the screen trace could not tell
#define RT_SOURCE_FAR       5u   // nothing within the (capped) ray length: caller uses the cache or sky

struct RTHybridTrace {
    texture2d<float> hiz;            // linearDepthPyramid
    texture2d<float> gNormal;        // gbufferNormal (screen-hit validity)
    texture2d<float> gEmissive;      // gbufferEmissive (screen-hit emission rules)
    texture2d<float> velocity;
    texture2d<float> colorHistory;   // sceneColorHistory: last frame's resolved image, before
                                     // exposure but after volumetric fog (and glass)
    texture3d<float> fogVolume;      // last frame's near fog (not yet overwritten when we run)
    bool unfog;                      // remove last frame's fog from screen hits
    bool useScreen;                  // also requires a valid colour history
    bool useBVH;
    RTScreenTraceParams screen;
    float maxDistance;               // BVH range (m)
    bool farIsSky;                   // a miss within maxDistance returns the sky (true) or RT_SOURCE_FAR
};

struct RTHybridResult {
    float3 radiance;
    float distance;                  // hit distance; 1e4 for sky / nothing found
    uint source;                     // RT_SOURCE_*
};

// `origin` must already be offset off the surface. `u`, `seed`: random numbers for
// the hit's light sample. `shadeFlags`: RT_SHADE_* for rt_shade_hit.
inline RTHybridResult rt_trace_hybrid(constant NFSceneResources& scene, RTLightingContext ctx,
                                      constant NFFrameUniforms& frame, RTHybridTrace t,
                                      float3 origin, float3 dir, float2 u, uint seed, uint shadeFlags) {
    RTHybridResult res;
    res.radiance = 0.0f;
    res.distance = 1.0e4f;
    res.source = RT_SOURCE_NONE;
    float tStart = 0.0f;
    bool screenMiss = false;

    if (t.useScreen) {
        RTScreenTraceResult r = rt_screen_trace(t.hiz, frame, origin, dir, t.screen);
        if (r.status == RT_SCREEN_HIT) {
            uint2 hp = min(uint2(r.uv * frame.renderSize), uint2(frame.renderSize) - 1u);
            float3 hn = nf_oct_decode(t.gNormal.read(hp).xy);
            if (rt_screen_hit_valid(r.uv, hn, dir)) {
                float2 prevUV = r.uv - t.velocity.read(hp).xy;
                if (all(prevUV > 0.0f) && all(prevUV < 1.0f)) {
                    float3 c = t.colorHistory.sample(nf_linear_clamp, prevUV, level(0)).rgb;
                    // Last frame's image carries the double exposure's far-field gain: take it out.
                    if (frame.farExposure.x != 0.0f) {
                        float3 hitP = origin + dir * r.distance;
                        c /= nf_far_exposure_gain(-(frame.prevView * float4(hitP, 1.0f)).z, frame);
                    }
                    if (t.unfog) {
                        // The history was fogged along last frame's camera ray: undo
                        // color = surface * T + S to get the light leaving the surface.
                        float3 hitP = origin + dir * r.distance;
                        float prevLin = -(frame.prevView * float4(hitP, 1.0f)).z;
                        float4 f = nf_sample_fog(t.fogVolume, prevUV, prevLin, scene.uniforms->fogAlbedo.w);
                        c = max(c - f.rgb, 0.0f) / max(f.a, 0.05f);
                    }
                    float3 e = t.gEmissive.read(hp).rgb;
                    if (any(e > 0.0f)) {
                        float3 hitP = origin + dir * r.distance;
                        float3 keep = rt_emission_counts(scene, hitP) ? rt_clamp_luminance(e, ctx.emissiveClamp) : float3(0.0f);
                        c = max(c - e, 0.0f) + keep;
                    }
                    res.radiance = rt_sanitize(c);
                    res.distance = r.distance;
                    res.source = RT_SOURCE_SCREEN;
                    return res;
                }
            }
            tStart = max(0.0f, r.distance - 0.1f);
        } else {
            tStart = max(0.0f, r.distance - (0.05f + 0.02f * r.distance));
            screenMiss = r.status == RT_SCREEN_MISS;
        }
    }

    if (t.useBVH) {
        float3 T = 1.0f;
        // The screen march may end beyond the BVH range (it has its own,
        // longer limit). Then nothing is left to trace: a miss, not a ray
        // whose minimum distance is past its maximum.
        NFRayHit h;
        h.hit = false;
        if (tStart < t.maxDistance) {
            h = ctx.hasGlass ? rt_trace_scene(scene, origin, dir, tStart, t.maxDistance, T)
                             : rt_trace_opaque(scene, origin, dir, tStart, t.maxDistance);
        }
        if (!h.hit) {
            if (!t.farIsSky) {
                res.radiance = T;      // transmittance through glass, for the caller's fallback
                res.distance = t.maxDistance;
                res.source = RT_SOURCE_FAR;
                return res;
            }
            res.radiance = rt_sky_radiance(scene, ctx, dir) * T;
            res.source = RT_SOURCE_SKY;
            return res;
        }
        RTHitResult hr = rt_shade_hit(scene, ctx, h, origin, dir, u, seed, shadeFlags);
        res.radiance = hr.radiance * T;
        res.distance = h.distance;
        res.source = RT_SOURCE_BVH;
        return res;
    }

    res.source = screenMiss ? RT_SOURCE_NONE_FREE : RT_SOURCE_NONE;
    return res;
}

// Radiance for an RT_SOURCE_FAR result: the cache seen from the end of the
// capped ray (what lies beyond it), else the sky. `r.radiance` holds the glass
// transmittance along the traced part.
// `fromCache` says which one answered (false: the ray is taken to leave the scene).
inline float3 rt_far_radiance(constant NFSceneResources& scene, RTLightingContext ctx, float3 origin, float3 dir,
                              RTHybridResult r, thread bool& fromCache) {
    float3 L;
    float3 Pe = origin + dir * r.distance;
    // Above every piece of geometry and going up, only the sky lies beyond. The cache's L1
    // probes cannot hold a black sky over a lit ground (their radiance rings into the sky
    // directions), which on an airless world lit every surface from above.
    if (rt_beyond_scene_top(scene, Pe, dir)) {
        fromCache = false;
        return rt_sky_radiance(scene, ctx, dir) * r.radiance;
    }
    fromCache = ctx.hasCache && rt_cache_radiance(ctx.probes, ctx.cacheVisibility, *ctx.cacheParams, Pe, -dir, -dir, dir, L);
    if (fromCache) return L * r.radiance;
    return rt_sky_radiance(scene, ctx, dir) * r.radiance;
}

inline float3 rt_far_radiance(constant NFSceneResources& scene, RTLightingContext ctx, float3 origin, float3 dir,
                              RTHybridResult r) {
    bool fromCache;
    return rt_far_radiance(scene, ctx, origin, dir, r, fromCache);
}

#endif // NF_HYBRID_TRACE_H
