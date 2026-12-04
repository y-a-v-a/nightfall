// DiffuseGI.metal — DiffuseGIPass. Stage 3 of the article: per-pixel
// ray-traced diffuse bounce light.
//
//   gi_trace     one cosine-weighted ray per trace pixel (half resolution by
//                default; the chosen render pixel rotates inside each 2x2 block).
//                Screen trace against the Hi-Z pyramid first, reusing last
//                frame's lit colour; the BVH continues where the screen cannot
//                answer; hits are lit by HitLighting.h (moon, one RIS-chosen
//                area light, emission, irradiance cache for further bounces).
//   gi_temporal  reprojection with depth/normal disocclusion tests, slow and
//                fast histories (the fast one clamps the slow one so lighting
//                changes show within a few frames), firefly clamp, variance.
//   gi_atrous    variance-guided a-trous filter (SVGF), several iterations;
//                the first one feeds next frame's history.
//   gi_upsample  depth/normal-aware upsample to render size -> giDiffuse.
//   gi_reference brute-force multi-bounce path tracer, accumulated over frames
//                (NIGHTFALL_GI_REFERENCE=1), for checking the real-time result.
//
// Output giDiffuse: rgb = indirect irradiance / pi (what the composite
// multiplies by the diffuse colour), a = ambient occlusion from short ray hits.
//
// Cache as base, rays as detail (RT_FLAG_PRIOR): the irradiance cache already
// knows the smooth part of the bounce light. For each ray, gi_trace stores the
// ray's radiance minus what the cache predicts for that direction, plus the
// cache's irradiance once. The prediction is chosen so its cosine-weighted
// average is exactly that irradiance, so the result is the same as tracing
// alone on average, with much less noise: the rays only supply what the
// cache's coarse grid misses (contact shadows, nearby bright surfaces). A
// pixel with no history (just revealed) starts from the cache, not from one
// noisy ray. The base is added at the trace pixel, before the filters, so
// they also smooth the cache's own blotches (adding it per render pixel after
// the filters showed those blotches on large open floors).
//
// RTPassParams.tuning:  x = screen trace iterations, y = max history frames,
//                       z = fast history frames, w = a-trous luminance sigma.
// RTPassParams.tuning2: xy = previous frame's pixel offset, z = a-trous step,
//                       w = rays per pixel.

#include "HybridTrace.h"
#include "Denoise.h"

// Surfaces farther than this from the camera (m) take GI from the cache, no ray.
#define RT_GI_TRACE_DEPTH 60.0f

// The cache's L1 spherical harmonics at one point (one set per colour channel).
struct GIPrior {
    float4 r, g, b;
    bool valid;
};

inline GIPrior gi_prior(device const RTCacheProbe* probes, device const half2* vis, constant RTCacheParams& cp,
                        float3 P, float3 N, float3 V) {
    GIPrior p;
    p.valid = rt_cache_lookup(probes, vis, cp, P, N, V, p.r, p.g, p.b);
    return p;
}

// Predicted radiance from direction d. Uses the same shortened linear band as
// rt_sh_irradiance and no clamp, so that its cosine-weighted average over the
// hemisphere around N is exactly gi_prior_mean(N).
inline float gi_prior_channel(float4 sh, float3 d) {
    return RT_SH_Y0 * sh.x + RT_SH_Y1 * dot(rt_sh_limit(sh, 0.866f), d);
}
inline float3 gi_prior_radiance(GIPrior p, float3 d) {
    if (!p.valid) return float3(0.0f);
    return float3(gi_prior_channel(p.r, d), gi_prior_channel(p.g, d), gi_prior_channel(p.b, d));
}
// Cache irradiance / pi at normal N (= rt_cache_irradiance / pi, never negative).
inline float3 gi_prior_mean(GIPrior p, float3 N) {
    if (!p.valid) return float3(0.0f);
    return float3(rt_sh_irradiance(p.r, N), rt_sh_irradiance(p.g, N), rt_sh_irradiance(p.b, N)) * NF_INV_PI;
}

// GI guide.w: the cache base luminance (0 without the prior), negated and
// shifted by -1 on moving objects, so one channel holds both.
inline float gi_guide_w(bool dynamic, float baseL) { return dynamic ? -1.0f - baseL : baseL; }
inline bool gi_guide_dynamic(float4 g) { return g.w < -0.5f; }
inline float gi_guide_base(float4 g) { return g.w < -0.5f ? -1.0f - g.w : g.w; }

// Like rt_sanitize4 but keeps negative values (the stored differences are signed).
inline float4 gi_finite4(float4 c) {
    uint4 bits = as_type<uint4>(c);
    return select(float4(0.0f), c, (bits & 0x7f800000u) != 0x7f800000u);
}

// Radiance arriving at a primary surface point from direction `dir`
// (HybridTrace.h: screen, then BVH, then sky). Without ray tracing, the cache
// stands in for the far field, then the environment ambient. Returns the hit
// distance for AO.
static float3 gi_incoming(float3 P, float3 N, float3 dir, float linearDepth, uint2 noisePixel, uint rayIndex,
                          RTHybridTrace tr, RTLightingContext ctx,
                          constant NFFrameUniforms& frame, constant NFSceneResources& scene,
                          thread float& hitDistance) {
    float3 origin = P + N * (0.01f + 0.002f * linearDepth);
    uint seed = nf_hash(uint3(noisePixel, frame.frameIndex * 4u + rayIndex));
    float2 u = rt_white_noise(noisePixel, frame.frameIndex, 11u + rayIndex);
    tr.screen.minHitDistance = 3.0f * linearDepth * rt_pixel_angle(frame);
    RTHybridResult r = rt_trace_hybrid(scene, ctx, frame, tr, origin, dir, u, seed, 0u);
    if (r.source == RT_SOURCE_FAR) {
        hitDistance = 1.0e4f;
        return rt_far_radiance(scene, ctx, origin, dir, r);
    }
    if (r.source <= RT_SOURCE_SKY) {
        hitDistance = r.distance;
        return r.radiance;
    }
    hitDistance = r.source == RT_SOURCE_NONE_FREE ? 1.0e4f : 1.0e3f;
    float3 V = normalize(frame.cameraPosition.xyz - P);
    float3 L;
    if (ctx.hasCache && rt_cache_radiance(ctx.probes, ctx.cacheVisibility, *ctx.cacheParams, P, N, V, dir, L)) return L;
    return scene.uniforms->ambient.rgb;
}

kernel void gi_trace(depth2d<float, access::read> depth [[texture(0)]],
                     texture2d<float> gNormal [[texture(1)]],
                     texture2d<float> gMaterial [[texture(2)]],
                     texture2d<float> hiz [[texture(3)]],
                     texture2d<float> velocity [[texture(4)]],
                     texture2d<float> colorHistory [[texture(5)]],
                     texture2d<float> gEmissive [[texture(6)]],
                     texture2d<float> skyLUT [[texture(7)]],
                     texture2d<float> blueNoise [[texture(8)]],
                     texture2d<float, access::write> outRaw [[texture(9)]],
                     texture2d<float, access::write> outGuide [[texture(10)]],
                     texture3d<float> fogVolume [[texture(11)]],
                     constant RTPassParams& params [[buffer(NFBufferIndexPass)]],
                     device const RTCacheProbe* probes [[buffer(NFBufferIndexPass + 1)]],
                     constant RTCacheParams& cp [[buffer(NFBufferIndexPass + 2)]],
                     device const half2* cacheVisibility [[buffer(NFBufferIndexPass + 3)]],
                     constant NFLightingResources& lighting [[buffer(NFBufferIndexPass + 4)]],
                     constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                     constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (any(gid >= params.traceSize)) return;
    uint2 p = rt_trace_pixel(gid, params.scale, params.pixelOffset, frame.renderSize);
    float d = depth.read(p);
    if (d <= 0.0f) {
        outRaw.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid);
        outGuide.write(float4(RT_GUIDE_SKY, 0.0f, 0.0f, 0.0f), gid);
        return;
    }
    float2 uv = nf_pixel_uv(p, frame.invRenderSize);
    float3 P = nf_world_position(uv, d, frame);
    float lin = nf_linear_depth(d, frame);
    float3 N = nf_oct_decode(gNormal.read(p).xy);
    uint gflags = uint(gMaterial.read(p).a * 255.0f + 0.5f);
    outGuide.write(rt_make_guide(lin, N, gi_guide_w((gflags & NFGBufferFlagDynamic) != 0u, 0.0f)), gid);

    RTLightingContext ctx;
    ctx.probes = probes;
    ctx.cacheVisibility = cacheVisibility;
    ctx.cacheParams = &cp;
    ctx.skyLUT = skyLUT;
    ctx.hasGlass = false;          // GI rays pass through glass (one traversal, no tint)
    ctx.hasCache = (params.flags & RT_FLAG_CACHE) != 0u;
    ctx.hasSkyLUT = (params.flags & RT_FLAG_SKY_LUT) != 0u;
    ctx.emissiveClamp = params.emissiveClamp;
    ctx.lighting = &lighting;
    ctx.hasShadowMaps = (params.flags & RT_FLAG_SHADOW_MAPS) != 0u;

    RTHybridTrace tr;
    tr.hiz = hiz;
    tr.gNormal = gNormal;
    tr.gEmissive = gEmissive;
    tr.velocity = velocity;
    tr.colorHistory = colorHistory;
    tr.fogVolume = fogVolume;
    tr.unfog = (params.flags & RT_FLAG_FOG) != 0u;
    tr.useScreen = (params.flags & RT_FLAG_SCREEN_TRACE) != 0u;
    tr.useBVH = (params.flags & RT_FLAG_RAY_TRACE) != 0u;
    tr.screen.maxDistance = min(params.maxDistance, 30.0f);
    tr.screen.maxIterations = uint(params.tuning.x);
    tr.screen.thicknessBias = 0.03f;
    tr.screen.thicknessScale = 0.02f;
    tr.screen.minHitDistance = 0.0f;
    tr.maxDistance = params.maxDistance;
    tr.farIsSky = false;

    // Far surfaces (the city, distant terrain): no ray, the cache's irradiance.
    // Their bounce light is dim and smooth, and rays from there cost the most.
    bool usePrior = (params.flags & RT_FLAG_PRIOR) != 0u;
    if (lin > RT_GI_TRACE_DEPTH && usePrior) {
        GIPrior far = gi_prior(probes, cacheVisibility, cp, P, N, normalize(frame.cameraPosition.xyz - P));
        outRaw.write(float4(far.valid ? gi_prior_mean(far, N) : scene.uniforms->ambient.rgb, 1.0f), gid);
        return;
    }
    if (lin > RT_GI_TRACE_DEPTH) {
        float3 E;
        float3 V = normalize(frame.cameraPosition.xyz - P);
        bool ok = ctx.hasCache && rt_cache_irradiance(probes, cacheVisibility, cp, P, N, V, E);
        outRaw.write(float4(ok ? E * NF_INV_PI : scene.uniforms->ambient.rgb, 1.0f), gid);
        return;
    }

    uint rays = max(1u, uint(params.tuning2.w));
    float3 sum = 0.0f;
    float aoSum = 0.0f;
    GIPrior prior;
    prior.valid = false;
    if (usePrior) prior = gi_prior(probes, cacheVisibility, cp, P, N, normalize(frame.cameraPosition.xyz - P));
    for (uint i = 0; i < rays; ++i) {
        float2 u = rt_blue_noise(blueNoise, gid, frame.frameIndex * rays + i, 0u);
        float3 dir = rt_cosine_direction(u, N);
        float hitDistance;
        float3 L = gi_incoming(P, N, dir, lin, gid, i, tr, ctx, frame, scene, hitDistance);
        sum += rt_clamp_luminance(L, params.maxRadiance) - gi_prior_radiance(prior, dir);
        float occ = saturate(1.0f - hitDistance / params.aoRadius);
        aoSum += 1.0f - occ * occ;
    }
    // With cosine-weighted rays, the mean incoming radiance is irradiance / pi.
    // With the prior, each ray only adds its difference from the cache's
    // prediction for its direction, and the cache's exact irradiance / pi is
    // added once: same average, much less noise.
    // Signed: one ray that sees far less than the cache predicts gives a
    // negative value. Clamping it here biased GI bright by up to 35 % (only the
    // low side was cut); the filters average the signed values and gi_upsample
    // clamps the result.
    float3 E = sum / float(rays) + gi_prior_mean(prior, N);
    outRaw.write(gi_finite4(float4(E, aoSum / float(rays))), gid);
}

// MARK: - Temporal accumulation

kernel void gi_temporal(texture2d<float> raw [[texture(0)]],
                        texture2d<float> guide [[texture(1)]],
                        texture2d<float> prevGuide [[texture(2)]],
                        texture2d<float> prevAccum [[texture(3)]],
                        texture2d<float> prevFast [[texture(4)]],
                        texture2d<float> prevMoments [[texture(5)]],
                        texture2d<float> velocity [[texture(6)]],
                        texture2d<float, access::write> outTemporal [[texture(7)]],
                        texture2d<float, access::write> outFast [[texture(8)]],
                        texture2d<float, access::write> outMoments [[texture(9)]],
                        texture2d<float, access::write> outVariance [[texture(10)]],
                        constant RTPassParams& params [[buffer(NFBufferIndexPass)]],
                        constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (any(gid >= params.traceSize)) return;
    float4 g = guide.read(gid);
    if (rt_guide_is_sky(g)) {
        outTemporal.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid);
        outFast.write(float4(0.0f), gid);
        outMoments.write(float4(0.0f), gid);
        outVariance.write(float4(0.0f), gid);
        return;
    }
    uint2 p = rt_trace_pixel(gid, params.scale, params.pixelOffset, frame.renderSize);
    float2 uv = nf_pixel_uv(p, frame.invRenderSize);
    float lin = g.x;
    float3 N = rt_guide_normal(g);
    float3 P = rt_guide_position(uv, lin, frame);
    float3 V = normalize(frame.cameraPosition.xyz - P);
    float4 cur = raw.read(gid);
    float curL = nf_luminance(cur.rgb);

    float maxLen = params.tuning.y;
    float fastLen = params.tuning.z;
    float4 hist = cur;
    float4 fast = float4(cur.rgb, 0.0f);
    float4 mom = float4(curL, curL * curL, 0.0f, curL * curL);
    bool haveHistory = false;
    if ((params.flags & RT_FLAG_HISTORY) != 0u) {
        float2 prevUV = uv - velocity.read(p).xy - rt_jitter_uv_delta(frame);
        bool dynamic = gi_guide_dynamic(g);
        float expected = dynamic ? lin : -(frame.prevView * float4(P, 1.0f)).z;
        float tol = rt_depth_tolerance(expected, dot(N, V), rt_pixel_angle(frame), 2.0f * float(max(params.scale.x, params.scale.y)),
                                       dynamic ? 0.06f : 0.02f);
        RTReprojection rp = rt_reproject(prevGuide, prevUV, frame.prevRenderSize, rt_prev_trace_size(params.scale, frame), params.scale,
                                         uint2(params.tuning2.xy), expected, tol, N, 0.85f);
        if (rp.valid) {
            hist = 0.0f; fast = 0.0f; mom = 0.0f;
            for (int i = 0; i < 4; ++i) {
                float w = rp.weights[i];
                if (w <= 0.0f) continue;
                uint2 t = uint2(rp.taps[i]);
                hist += prevAccum.read(t) * w;
                fast += prevFast.read(t) * w;
                mom += prevMoments.read(t) * w;
            }
            haveHistory = true;
        }
    }

    float len = haveHistory ? min(mom.z + 1.0f, maxLen) : 1.0f;
    // No firefly clamp here. A per-pixel clamp against the pixel's own history
    // removed 4-45 % of the bounce light on the test room (one-sample light hits
    // are heavy-tailed, so any "mean + k sigma" limit cuts real energy), and
    // without it the image showed no extra noise, moving or still. Single
    // samples are still capped at params.maxRadiance in gi_trace.
    float4 sample = cur;
    float sL = nf_luminance(cur.rgb);   // unclamped, for the moments

    // Lighting change: compare the mean of this frame's samples over a 5x5
    // window (stride 2) with the mean of the history over the same window.
    // One sample per pixel is noisy, but a mean of ~25 is good enough to see a
    // light switching on or off. When they disagree by more than the noise
    // allows, shorten the history, so the change shows within a few frames
    // instead of the full history length.
    if (haveHistory) {
        float2 prevPos = (uv - velocity.read(p).xy - rt_jitter_uv_delta(frame)) * float2(frame.prevRenderSize) / float2(params.scale);
        int2 prevCentre = int2(floor(prevPos));
        int2 size = int2(params.traceSize);
        int2 prevSize = int2(rt_prev_trace_size(params.scale, frame));
        float r1 = 0.0f, r2 = 0.0f, h1 = 0.0f, n = 0.0f;
        for (int y = -2; y <= 2; ++y) {
            for (int x = -2; x <= 2; ++x) {
                int2 o = int2(x, y) * 2;
                uint2 q = uint2(clamp(int2(gid) + o, int2(0), size - 1));
                uint2 qp = uint2(clamp(prevCentre + o, int2(0), prevSize - 1));
                float4 gq = guide.read(q);
                float pl = prevGuide.read(qp).x;
                if (rt_guide_is_sky(gq) || abs(gq.x - lin) > 0.1f * lin || abs(pl - lin) > 0.15f * lin) continue;
                float l = nf_luminance(raw.read(q).rgb);
                r1 += l; r2 += l * l;
                h1 += nf_luminance(prevAccum.read(qp).rgb);
                n += 1.0f;
            }
        }
        if (n >= 8.0f) {
            r1 /= n; r2 /= n; h1 /= n;
            float sigmaMean = sqrt(max(r2 - r1 * r1, 0.0f) / n);
            // Relative to the full signal (with the prior, h1 is only the difference from the cache).
            float tolerance = 4.0f * sigmaMean + 0.25f * abs(h1 + gi_guide_base(g)) + 1e-4f;
            // Only shorten the history: rescaling it to the window mean was tried
            // and biased GI about 20 % dark (a mean of a few heavy-tailed samples
            // is usually below the true mean, so the test fires mostly on dark
            // windows). A shorter history is still an unbiased average.
            if (abs(r1 - h1) > tolerance) len = min(len, fastLen + 1.0f);
        }
    }

    // Fast history: a few frames, follows lighting changes quickly.
    float aFast = max(1.0f / len, 1.0f / fastLen);
    float3 fastNew = mix(fast.rgb, sample.rgb, aFast);
    float fastM2 = mix(mom.w, sL * sL, aFast);

    // Anti-lag: the slow history may not stray far from the fast one.
    if (haveHistory) {
        float fm = nf_luminance(fastNew);
        float fs = sqrt(max(fastM2 - fm * fm, 0.0f));
        float lo = fm - 2.5f * fs - 0.001f, hi = fm + 2.5f * fs + 0.001f;
        float hl = nf_luminance(hist.rgb);
        float clamped = clamp(hl, lo, hi);
        if (clamped != hl) {
            // Move the history towards the fast history until its luminance is in
            // range (works for the signed differences the prior mode stores).
            hist.rgb = mix(fastNew, hist.rgb, (clamped - fm) / (hl - fm));
            float ratio = max(hl, 1e-4f) / max(clamped, 1e-4f);
            if (ratio > 2.0f || ratio < 0.5f) len = min(len, fastLen + 1.0f);
        }
    }

    float aSlow = max(1.0f / len, 1.0f / maxLen);
    float4 slow = mix(hist, sample, aSlow);
    float m1 = mix(mom.x, sL, aSlow);
    float m2 = mix(mom.y, sL * sL, aSlow);
    float variance = max(m2 - m1 * m1, 0.0f);
    if (len < 4.0f) {
        // Too little history for temporal moments: estimate from the 3x3 neighbourhood.
        float s1 = 0.0f, s2 = 0.0f, ws = 0.0f;
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                int2 q = clamp(int2(gid) + int2(x, y), int2(0), int2(params.traceSize) - 1);
                float4 gq = guide.read(uint2(q));
                if (rt_guide_is_sky(gq) || abs(gq.x - lin) > 0.1f * lin) continue;
                float l = nf_luminance(raw.read(uint2(q)).rgb);
                s1 += l; s2 += l * l; ws += 1.0f;
            }
        }
        s1 /= max(ws, 1.0f); s2 /= max(ws, 1.0f);
        variance = max(variance, max(s2 - s1 * s1, 0.0f) * (4.0f / len));
    }

    outTemporal.write(gi_finite4(slow), gid);
    outFast.write(float4(fastNew, 0.0f), gid);
    outMoments.write(float4(m1, m2, len, fastM2), gid);
    // r16Float: keep it finite (luminance² of 4000-nit samples overflows half),
    // or the a-trous weights below turn Inf · 0 into NaN.
    outVariance.write(float4(min(variance, 65504.0f), 0.0f, 0.0f, 0.0f), gid);
}

// MARK: - A-trous filter

constant float kAtrous[3] = { 3.0f / 8.0f, 1.0f / 4.0f, 1.0f / 16.0f };

kernel void gi_atrous(texture2d<float> inColor [[texture(0)]],
                      texture2d<float> inVariance [[texture(1)]],
                      texture2d<float> guide [[texture(2)]],
                      texture2d<float, access::write> outColor [[texture(3)]],
                      texture2d<float, access::write> outVariance [[texture(4)]],
                      constant RTPassParams& params [[buffer(NFBufferIndexPass)]],
                      constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (any(gid >= params.traceSize)) return;
    float4 g = guide.read(gid);
    float4 c = inColor.read(gid);
    float var = inVariance.read(gid).r;
    if (rt_guide_is_sky(g)) {
        outColor.write(c, gid);
        outVariance.write(float4(var), gid);
        return;
    }
    int step = int(params.tuning2.z);
    int2 size = int2(params.traceSize);
    uint2 p = rt_trace_pixel(gid, params.scale, params.pixelOffset, frame.renderSize);
    // Plane test in view space (cheap position reconstruction per tap).
    float3 Pc = rt_view_position(nf_pixel_uv(p, frame.invRenderSize), g.x, frame);
    float3 Nc = rt_guide_normal(g);
    float3 NcV = (frame.view * float4(Nc, 0.0f)).xyz;

    // Blurred variance for a steadier luminance edge-stop.
    float vb = 0.0f, vw = 0.0f;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 q = clamp(int2(gid) + int2(x, y), int2(0), size - 1);
            float w = (x == 0 ? 0.5f : 0.25f) * (y == 0 ? 0.5f : 0.25f);
            vb += inVariance.read(uint2(q)).r * w;
            vw += w;
        }
    }
    float sigmaL = params.tuning.w * sqrt(max(vb / vw, 0.0f)) + 1e-4f;
    float lc = nf_luminance(c.rgb);
    // Plane-distance scale: grows with depth and with the filter step.
    float planeScale = g.x * rt_pixel_angle(frame) * float(max(params.scale.x, params.scale.y)) * float(step) * 2.0f + 0.01f;

    float4 sum = c * kAtrous[0] * kAtrous[0];
    float wsum = kAtrous[0] * kAtrous[0];
    float vsum = var * wsum * wsum;
    for (int y = -2; y <= 2; ++y) {
        for (int x = -2; x <= 2; ++x) {
            if (x == 0 && y == 0) continue;
            int2 q = int2(gid) + int2(x, y) * step;
            if (any(q < 0) || any(q >= size)) continue;
            float4 gq = guide.read(uint2(q));
            if (rt_guide_is_sky(gq)) continue;
            uint2 pq = rt_trace_pixel(uint2(q), params.scale, params.pixelOffset, frame.renderSize);
            float3 Pq = rt_view_position(nf_pixel_uv(pq, frame.invRenderSize), gq.x, frame);
            float4 cq = inColor.read(uint2(q));
            float w = kAtrous[abs(x)] * kAtrous[abs(y)];
            w *= rt_plane_weight(Pc, NcV, Pq, planeScale);
            w *= rt_normal_weight(Nc, rt_guide_normal(gq), 64.0f);
            w *= exp(-abs(nf_luminance(cq.rgb) - lc) / sigmaL);
            sum += cq * w;
            wsum += w;
            vsum += inVariance.read(uint2(q)).r * w * w;
        }
    }
    outColor.write(sum / wsum, gid);
    outVariance.write(float4(min(vsum / (wsum * wsum), 65504.0f)), gid);
}

// MARK: - Upsample to render size

kernel void gi_upsample(texture2d<float> filtered [[texture(0)]],
                        texture2d<float> guide [[texture(1)]],
                        depth2d<float, access::read> depth [[texture(2)]],
                        texture2d<float> gNormal [[texture(3)]],
                        texture2d<float, access::write> outGI [[texture(4)]],
                        constant RTPassParams& params [[buffer(NFBufferIndexPass)]],
                        device const RTCacheProbe* probes [[buffer(NFBufferIndexPass + 1)]],
                        constant RTCacheParams& cp [[buffer(NFBufferIndexPass + 2)]],
                        device const half2* cacheVisibility [[buffer(NFBufferIndexPass + 3)]],
                        constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    float d = depth.read(gid);
    if (d <= 0.0f) { outGI.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid); return; }
    float lin = nf_linear_depth(d, frame);
    float3 N = nf_oct_decode(gNormal.read(gid).xy);
    float2 pos = (float2(gid) - float2(params.pixelOffset)) / float2(params.scale);
    float2 b = floor(pos);
    float2 f = pos - b;
    int2 size = int2(params.traceSize);
    float4 sum = 0.0f;
    float wsum = 0.0f;
    float bestScore = -1.0f;
    float4 best = float4(0.0f, 0.0f, 0.0f, 1.0f);
    for (int i = 0; i < 4; ++i) {
        int2 o = int2(i & 1, i >> 1);
        int2 q = clamp(int2(b) + o, int2(0), size - 1);
        float4 gq = guide.read(uint2(q));
        if (rt_guide_is_sky(gq)) continue;
        float wz = exp(-abs(gq.x - lin) / (0.03f * lin + 0.01f));
        float wn = rt_normal_weight(N, rt_guide_normal(gq), 16.0f);
        float wb = (o.x ? f.x : 1.0f - f.x) * (o.y ? f.y : 1.0f - f.y);
        float4 c = filtered.read(uint2(q));
        float score = wz * wn;
        if (score > bestScore) { bestScore = score; best = c; }
        float w = (wb + 1e-3f) * score;
        sum += c * w;
        wsum += w;
    }
    float4 result = wsum > 1e-4f ? sum / wsum : best;
    outGI.write(float4(rt_sanitize(result.rgb), saturate(result.a)), gid);
}

// MARK: - Fallbacks and debug

// GI disabled: the environment ambient, no occlusion.
kernel void gi_neutral(texture2d<float, access::write> outGI [[texture(0)]],
                       constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                       constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    outGI.write(float4(scene.uniforms->ambient.rgb, 1.0f), gid);
}

// NIGHTFALL_GI_DEBUG=cache: the irradiance cache seen at the primary surfaces (irradiance / pi).
kernel void gi_debug_cache(depth2d<float, access::read> depth [[texture(0)]],
                           texture2d<float> gNormal [[texture(1)]],
                           texture2d<float, access::write> outGI [[texture(2)]],
                           device const RTCacheProbe* probes [[buffer(NFBufferIndexPass + 1)]],
                           constant RTCacheParams& cp [[buffer(NFBufferIndexPass + 2)]],
                           device const half2* cacheVisibility [[buffer(NFBufferIndexPass + 3)]],
                           constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    float d = depth.read(gid);
    if (d <= 0.0f) { outGI.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid); return; }
    float3 P = nf_world_position(nf_pixel_uv(gid, frame.invRenderSize), d, frame);
    float3 N = nf_oct_decode(gNormal.read(gid).xy);
    float3 V = normalize(frame.cameraPosition.xyz - P);
    float3 E;
    bool ok = rt_cache_irradiance(probes, cacheVisibility, cp, P, N, V, E);
    outGI.write(ok ? float4(E * NF_INV_PI, 1.0f) : float4(1.0f, 0.0f, 1.0f, 1.0f) * 0.05f, gid);
}

// MARK: - Reference path tracer

// Direct light from every area light (one sampled point each) and the moon, with shadow rays.
static float3 gi_reference_direct(constant NFSceneResources& scene, bool hasGlass, float3 P, float3 N, uint seed) {
    float3 E = rt_directional_irradiance(scene, hasGlass, P, N);
    uint count = scene.uniforms->areaLightCount;
    for (uint i = 0; i < count; ++i) {
        NFAreaLight l = scene.areaLights[i];
        float2 u = float2(nf_random(seed + i * 9781u), nf_random(seed + i * 6271u + 1u));
        float3 X = rt_light_sample_point(l, P, u);
        float3 toX = X - P;
        float d2 = max(dot(toX, toX), 1e-8f);
        float d = sqrt(d2);
        float3 L = toX / d;
        float cosR = dot(N, L);
        if (cosR <= 0.0f) continue;
        float window = rt_light_window(length(l.position.xyz - P), l.position.w);
        float3 El = l.luminance.rgb * (rt_light_emission_cos(l, -L) * rt_light_area(l, -L) * cosR * window / d2);
        El = min(El, l.luminance.rgb * (NF_PI * cosR));
        if (any(El > 0.0f)) E += El * rt_visibility(scene, hasGlass, P, L, d * 0.999f);
    }
    return E;
}

// Accumulates one multi-bounce path per render pixel per frame (pure BVH, no
// screen trace, no cache, no denoiser) and writes the running mean.
kernel void gi_reference(depth2d<float, access::read> depth [[texture(0)]],
                         texture2d<float> gNormal [[texture(1)]],
                         texture2d<float> skyLUT [[texture(2)]],
                         texture2d<float, access::read_write> accum [[texture(3)]],
                         texture2d<float, access::write> outGI [[texture(4)]],
                         constant RTPassParams& params [[buffer(NFBufferIndexPass)]],
                         constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                         constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    float d = depth.read(gid);
    if (d <= 0.0f) { outGI.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid); return; }
    RTLightingContext ctx;
    ctx.skyLUT = skyLUT;
    ctx.hasSkyLUT = (params.flags & RT_FLAG_SKY_LUT) != 0u;
    ctx.hasCache = false;
    ctx.hasGlass = false;          // like the real-time rays: glass is not seen
    ctx.emissiveClamp = params.emissiveClamp;
    ctx.lighting = nullptr;        // ground truth: shadow rays only
    ctx.hasShadowMaps = false;

    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float3 P = nf_world_position(uv, d, frame);
    float lin = nf_linear_depth(d, frame);
    float3 N = nf_oct_decode(gNormal.read(gid).xy);
    float3 origin = P + N * (0.01f + 0.002f * lin);
    float3 normal = N;
    float3 throughput = 1.0f;
    float3 L = 0.0f;
    float ao = 1.0f;
    uint seed = nf_hash(uint3(gid, params.sampleCount * 7u + 3u));
    uint maxBounces = clamp(uint(params.tuning.x), 1u, 8u);   // reference mode: tuning.x = bounce limit
    for (uint bounce = 0; bounce < maxBounces; ++bounce) {
        float2 u = float2(nf_random(seed + bounce * 31u), nf_random(seed + bounce * 31u + 17u));
        if (bounce == 0u) u = fract(u + rt_white_noise(gid, params.sampleCount, 1u));
        float3 dir = rt_cosine_direction(u, normal);
        float3 T;
        T = 1.0f;
        NFRayHit h = rt_trace_opaque(scene, origin, dir, 0.0f, params.maxDistance);
        if (bounce == 0u) {
            float occ = saturate(1.0f - (h.hit ? h.distance : 1.0e4f) / params.aoRadius);
            ao = 1.0f - occ * occ;
        }
        throughput *= T;
        if (!h.hit) { L += throughput * rt_sky_radiance(scene, ctx, dir); break; }
        NFShadedHit s = nf_shade_hit(scene, h, dir, 0.0f);
        float3 Ng = s.geometry.geometricNormal;
        NFMaterial m = scene.materials[s.geometry.materialIndex];
        if ((m.flags & NFMaterialFlagDoubleSided) == 0u && dot(Ng, dir) > 0.0f) break;   // inside geometry
        if (dot(Ng, dir) > 0.0f) Ng = -Ng;
        float3 Nh = dot(s.normal, Ng) < 0.0f ? Ng : s.normal;
        float3 Ph = s.geometry.position;
        float3 Le = s.surface.emissive;
        if (any(Le > 0.0f) && rt_emission_counts(scene, Ph)) L += throughput * rt_clamp_luminance(Le, params.emissiveClamp);
        if (s.surface.shadingModel == NFShadingModelUnlitEmissive) break;
        float3 diffuseColor = rt_simplified_diffuse(s.surface.albedo, s.surface.metallic) * s.surface.occlusion;
        float3 Pb = Ph + Ng * (2e-3f + h.distance * 2e-4f);
        L += throughput * diffuseColor * NF_INV_PI * gi_reference_direct(scene, ctx.hasGlass, Pb, Nh, nf_hash(seed + bounce * 977u));
        throughput *= diffuseColor;
        if (bounce >= 2u) {
            float q = clamp(max(throughput.r, max(throughput.g, throughput.b)), 0.05f, 0.95f);
            if (nf_random(seed + bounce * 131u + 7u) > q) break;
            throughput /= q;
        }
        origin = Pb;
        normal = Nh;
    }
    float4 sample = float4(rt_sanitize(L), ao);
    float4 prev = params.sampleCount == 0u ? float4(0.0f) : accum.read(gid);
    float4 mean = prev + (sample - prev) / float(params.sampleCount + 1u);
    accum.write(mean, gid);
    outGI.write(mean, gid);
}

// NIGHTFALL_GI_STATS=1: mean of giDiffuse (linear irradiance / pi) over fixed
// screen regions, for comparing real time with the reference. Region i adds
// rgb and a pixel count to sums[4i .. 4i+3].
constant float4 kStatRegions[6] = {
    float4(0.0f, 0.0f, 1.0f, 1.0f),      // whole
    float4(0.30f, 0.80f, 0.70f, 0.97f),  // floor
    float4(0.80f, 0.30f, 0.95f, 0.60f),  // red wall
    float4(0.30f, 0.02f, 0.70f, 0.15f),  // ceiling
    float4(0.30f, 0.30f, 0.48f, 0.50f),  // back wall
    float4(0.0f, 0.62f, 0.15f, 0.75f),   // left wall
};

kernel void gi_stats(texture2d<float> gi [[texture(0)]],
                     device atomic_float* sums [[buffer(NFBufferIndexPass)]],
                     constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    float2 uv = (float2(gid) + 0.5f) * frame.invRenderSize;
    float3 c = gi.read(gid).rgb;
    for (uint i = 0; i < 6u; ++i) {
        float4 r = kStatRegions[i];
        if (uv.x < r.x || uv.x >= r.z || uv.y < r.y || uv.y >= r.w) continue;
        atomic_fetch_add_explicit(&sums[i * 4u + 0u], c.r, memory_order_relaxed);
        atomic_fetch_add_explicit(&sums[i * 4u + 1u], c.g, memory_order_relaxed);
        atomic_fetch_add_explicit(&sums[i * 4u + 2u], c.b, memory_order_relaxed);
        atomic_fetch_add_explicit(&sums[i * 4u + 3u], 1.0f, memory_order_relaxed);
    }
}

// MARK: - Test kernel (RayCutoutTests)

// One ray per thread through the four trace helpers: x = nf_trace_closest
// distance (-1 on a miss), y = nf_trace_occluded, z = rt_trace_opaque
// distance (-1 on a miss), w = rt_occluded (1 = blocked).
kernel void rt_test_trace(device const float4* origins [[buffer(0)]],     // xyz origin, w = tMax
                          device const float4* directions [[buffer(2)]],  // xyz unit direction
                          device float4* results [[buffer(3)]],
                          constant uint& count [[buffer(4)]],
                          constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                          uint id [[thread_position_in_grid]]) {
    if (id >= count) return;
    float3 o = origins[id].xyz, d = directions[id].xyz;
    float tMax = origins[id].w;
    NFRayHit closest = nf_trace_closest(scene, o, d, 0.0f, tMax);
    bool occluded = nf_trace_occluded(scene, o, d, 0.0f, tMax);
    NFRayHit opaque = rt_trace_opaque(scene, o, d, 0.0f, tMax);
    bool blocked = rt_occluded(scene, o, d, tMax);
    results[id] = float4(closest.hit ? closest.distance : -1.0f, occluded ? 1.0f : 0.0f,
                         opaque.hit ? opaque.distance : -1.0f, blocked ? 1.0f : 0.0f);
}
