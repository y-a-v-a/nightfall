// Reflection.metal — ReflectionPass. Stage 4 of the article: glossy
// reflections from GGX importance-sampled rays.
//
//   refl_trace     one ray per trace pixel, budgeted by roughness:
//                    roughness < 0.05      exact mirror direction (clean, no noise)
//                    up to 0.35            one GGX VNDF ray per pixel per frame
//                    0.35 .. maxRoughness  one ray on half the pixels (checkerboard
//                                          that alternates every frame)
//                    above maxRoughness    no ray: irradiance-cache radiance in the
//                                          dominant specular direction (blended in
//                                          stochastically over the last 25 %)
//                  Rays go screen first, then BVH, then sky (HybridTrace.h).
//   refl_temporal  accumulation. Reprojects through the virtual hit point (where
//                  the reflected image appears to be) on glossy surfaces, through
//                  the surface's own motion otherwise; history is clamped to the
//                  current 3x3 neighbourhood (YCoCg) to stop ghosting.
//   refl_spatial   roughness-aware filter whose radius follows the size of the
//                  specular lobe on screen (zero for mirrors).
//   refl_upsample  depth/normal/roughness-aware upsample to render size.
//
// Output `reflections`: rgb = incoming specular radiance (pre-integrated over
// the GGX lobe; the composite multiplies by the split-sum BRDF), a = confidence.
// Confidence 0 means "no answer here": the composite then falls back to GI
// (rgb * a + GI * (1 - a)). rgb is NOT multiplied by the confidence.
//
// Inside the pass (refl.accum, refl.filtered) rgb IS premultiplied by the
// confidence: a "no answer" sample is (0, conf 0) and blends in as such, so
// temporal, spatial and upsample weights all act on premultiplied values and
// the result is the confidence-weighted mean. refl_upsample divides it out
// once at the end. (Blending premultiplied rgb but reading it as straight
// colour applied the confidence twice: conf^2 * L.)
//
// Raw texture alpha: >= 0 hit distance (m), -1 no answer, -2 not traced this frame.
//
// RTPassParams.tuning:  x = screen trace iterations, y = maxRoughness,
//                       z = max history (rough), w = spatial radius cap (trace px).
// RTPassParams.tuning2: xy = previous pixel offset, z = max history (mirror),
//                       w = mirror ray length (m; RenderSettings.Reflections.mirrorRayLength).

#include "HybridTrace.h"
#include "Denoise.h"
#include "ForwardPanorama.h"

#define REFL_NO_ANSWER  (-1.0f)
#define REFL_NOT_TRACED (-2.0f)
#define REFL_MIRROR_ROUGHNESS 0.05f
#define REFL_HALF_RATE_ROUGHNESS 0.35f
#define REFL_MIRROR_RAY_LENGTH 80.0f

// Dominant direction of the GGX lobe (Frostbite): bends the mirror direction
// towards the normal as roughness grows.
static float3 refl_dominant_direction(float3 N, float3 V, float roughness) {
    float a = roughness * roughness;
    float3 R = reflect(-V, N);
    float f = (1.0f - a) * (sqrt(1.0f - a) + a);
    return normalize(mix(N, R, f));
}

kernel void refl_trace(depth2d<float, access::read> depth [[texture(0)]],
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
                       texture2d<float> giDiffuse [[texture(11)]],
                       texture3d<float> fogVolume [[texture(12)]],
                       texture2d<float> panorama [[texture(13)]],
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
        outRaw.write(float4(0.0f, 0.0f, 0.0f, REFL_NO_ANSWER), gid);
        outGuide.write(float4(RT_GUIDE_SKY, 0.0f, 0.0f, 0.0f), gid);
        return;
    }
    float2 uv = nf_pixel_uv(p, frame.invRenderSize);
    float3 P = nf_world_position(uv, d, frame);
    float lin = nf_linear_depth(d, frame);
    float3 N = nf_oct_decode(gNormal.read(p).xy);
    float roughness = gMaterial.read(p).r;
    outGuide.write(rt_make_guide(lin, N, roughness), gid);

    float3 V = normalize(frame.cameraPosition.xyz - P);
    if (dot(N, V) < 0.0f) N = normalize(N - 1.01f * dot(N, V) * V);   // normal map facing away

    RTLightingContext ctx;
    ctx.probes = probes;
    ctx.cacheVisibility = cacheVisibility;
    ctx.cacheParams = &cp;
    ctx.skyLUT = skyLUT;
    // Reflection rays pass through glass: tracing each pane costs a full
    // traversal, and the glass pass draws the panes' own reflections.
    ctx.hasGlass = false;
    ctx.hasCache = (params.flags & RT_FLAG_CACHE) != 0u;
    ctx.hasSkyLUT = (params.flags & RT_FLAG_SKY_LUT) != 0u;
    ctx.emissiveClamp = params.emissiveClamp;
    ctx.lighting = &lighting;
    ctx.hasShadowMaps = (params.flags & RT_FLAG_SHADOW_MAPS) != 0u;

    float maxRoughness = params.tuning.y;
    float2 u = rt_blue_noise(blueNoise, gid, frame.frameIndex, 1u);
    float2 u2 = rt_blue_noise(blueNoise, gid, frame.frameIndex, 2u);

    // Very rough: no ray. The cache gives the directional shape (brightness in
    // the dominant direction relative to its irradiance / pi at this point) and
    // this pixel's denoised GI gives level and colour, so the cache's coarse
    // cells do not show. The switch is dithered over the last quarter of the range.
    float cacheBlend = smoothstep(0.75f * maxRoughness, maxRoughness, roughness);
    if (u2.x < cacheBlend) {
        float3 L, E;
        float3 D = refl_dominant_direction(N, V, roughness);
        bool ok = ctx.hasCache && rt_cache_radiance(probes, cacheVisibility, cp, P, N, V, D, L)
                  && rt_cache_irradiance(probes, cacheVisibility, cp, P, N, V, E);
        if (ok) {
            float3 gi = giDiffuse.read(p).rgb;
            // Brightness ratio only (per-channel ratios of noisy probes show as coloured
            // cells), in a narrow range and fading to 1 towards the roughest surfaces,
            // whose lobe is nearly the whole hemisphere: probe noise must not show.
            float ratio = clamp(nf_luminance(L) / max(nf_luminance(E) * NF_INV_PI, 1e-6f), 0.6f, 1.6f);
            ratio = mix(ratio, 1.0f, saturate((roughness - 0.6f * maxRoughness) / (0.4f * maxRoughness)));
            L = (params.flags & RT_FLAG_DENOISE) != 0u ? gi * ratio : L;
        }
        outRaw.write(ok ? float4(rt_clamp_luminance(rt_sanitize(L), params.maxRadiance), 0.0f)
                        : float4(0.0f, 0.0f, 0.0f, REFL_NO_ANSWER), gid);
        return;
    }
    // Rough enough that half the rays will do: the temporal and spatial filters fill in.
    if (roughness >= REFL_HALF_RATE_ROUGHNESS && ((gid.x + gid.y + frame.frameIndex) & 1u) != 0u
        && (params.flags & RT_FLAG_HISTORY) != 0u) {
        outRaw.write(float4(0.0f, 0.0f, 0.0f, REFL_NOT_TRACED), gid);
        return;
    }

    float3 dir;
    if (roughness < REFL_MIRROR_ROUGHNESS) {
        dir = reflect(-V, N);
    } else {
        float alpha = roughness * roughness;
        float3 H = rt_sample_ggx_vndf(V, N, alpha, u);
        dir = reflect(-V, H);
        if (dot(dir, N) <= 1e-3f) dir = reflect(-V, N);
    }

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
    tr.screen.maxDistance = min(params.maxDistance, 50.0f);
    tr.screen.maxIterations = uint(params.tuning.x);
    tr.screen.thicknessBias = 0.03f;
    tr.screen.thicknessScale = 0.02f;
    tr.screen.minHitDistance = 2.0f * lin * rt_pixel_angle(frame);
    // Rough lobes blur the far field anyway: shorter rays, then the cache.
    bool mirror = roughness < REFL_MIRROR_ROUGHNESS;
    // Mirrors stop at the mirror ray length (a setting; the demo's far city is
    // sprites, not in the BVH, so longer rays there only find terrain), rough
    // lobes sooner, then cache or sky.
    float mirrorLength = params.tuning2.w > 0.0f ? params.tuning2.w : REFL_MIRROR_RAY_LENGTH;
    tr.maxDistance = mirror ? min(params.maxDistance, mirrorLength)
                            : mix(mirrorLength, 20.0f, saturate(roughness / maxRoughness));
    tr.farIsSky = mirror;

    float3 origin = P + N * (0.005f + 0.001f * lin);
    uint seed = nf_hash(uint3(gid, frame.frameIndex * 7u + 3u));
    float2 uh = rt_white_noise(gid, frame.frameIndex, 21u);
    // Rough surfaces: no extra specular term at the hit (it would be blurred away).
    uint shade = roughness < 0.3f ? RT_SHADE_SPECULAR : 0u;
    RTHybridResult r = rt_trace_hybrid(scene, ctx, frame, tr, origin, dir, uh, seed, shade);
    float4 result;
    // The ray left the scene: the sky (whose lookup table already holds the
    // city's ground glow below the horizon, from the city emission map: the
    // right average for rough lobes) plus, for sharp reflections, the city's
    // individual lights from the panorama (already dimmed by haze; not fogged
    // again). The panorama fades out by roughness 0.3, where the lights would
    // only sparkle and the ground glow already carries their average.
    float panoramaWeight = (params.flags & RT_FLAG_PANORAMA) != 0u ? 1.0f - smoothstep(0.05f, 0.3f, roughness) : 0.0f;
    if (r.source == RT_SOURCE_FAR) {
        bool fromCache;
        float3 L = rt_far_radiance(scene, ctx, origin, dir, r, fromCache);
        if (!fromCache && panoramaWeight > 0.0f) L += fw_distant_light_panorama(panorama, dir) * (panoramaWeight * r.radiance);
        result = float4(L, tr.maxDistance);
    } else if (r.source == RT_SOURCE_SKY) {
        float3 L = r.radiance;
        if (panoramaWeight > 0.0f) L += fw_distant_light_panorama(panorama, dir) * panoramaWeight;
        result = float4(L, min(r.distance, 1.0e4f));
    } else if (r.source <= RT_SOURCE_SKY) {
        result = float4(r.radiance, min(r.distance, 1.0e4f));
    } else {
        // No BVH: the cache stands in for the far field; nothing at all -> no answer.
        float3 L;
        bool ok = ctx.hasCache && rt_cache_radiance(probes, cacheVisibility, cp, P, N, V, dir, L);
        result = ok ? float4(L, 0.0f) : float4(0.0f, 0.0f, 0.0f, REFL_NO_ANSWER);
    }
    result.rgb = rt_clamp_luminance(rt_sanitize(result.rgb), params.maxRadiance);
    outRaw.write(result, gid);
}

// MARK: - Temporal accumulation

// Linear depth, in the previous frame's view, of where the previous camera's
// ray through `prevUV` meets the plane (P, N). Jitter is ignored.
static float refl_prev_plane_depth(float2 prevUV, float3 P, float3 N, constant NFFrameUniforms& frame) {
    float2 ndc = nf_uv_to_ndc(prevUV);
    float3 dirView = float3(ndc.x * frame.tanHalfFovY * frame.aspect, ndc.y * frame.tanHalfFovY, -1.0f);
    float3x3 R = float3x3(frame.prevView[0].xyz, frame.prevView[1].xyz, frame.prevView[2].xyz);
    float3 dirWorld = transpose(R) * dirView;
    float3 O = frame.prevCameraPosition.xyz;
    float denom = dot(dirWorld, N);
    if (abs(denom) < 1e-5f) return -1.0f;
    return dot(P - O, N) / denom;     // dirView.z = -1, so t is the linear depth
}

static float2 refl_project_uv(float4x4 m, float3 X) {
    float4 c = m * float4(X, 1.0f);
    return nf_ndc_to_uv(c.xy / max(c.w, 1e-6f));
}

kernel void refl_temporal(texture2d<float> raw [[texture(0)]],
                          texture2d<float> guide [[texture(1)]],
                          texture2d<float> prevGuide [[texture(2)]],
                          texture2d<float> prevAccum [[texture(3)]],
                          texture2d<float> prevMeta [[texture(4)]],
                          texture2d<float> velocity [[texture(5)]],
                          texture2d<float, access::write> outAccum [[texture(6)]],
                          texture2d<float, access::write> outMeta [[texture(7)]],
                          constant RTPassParams& params [[buffer(NFBufferIndexPass)]],
                          constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (any(gid >= params.traceSize)) return;
    float4 g = guide.read(gid);
    if (rt_guide_is_sky(g)) {
        outAccum.write(float4(0.0f), gid);
        outMeta.write(float4(0.0f), gid);
        return;
    }
    uint2 p = rt_trace_pixel(gid, params.scale, params.pixelOffset, frame.renderSize);
    float2 uv = nf_pixel_uv(p, frame.invRenderSize);
    float lin = g.x;
    float3 N = rt_guide_normal(g);
    float roughness = g.w;
    float3 P = rt_guide_position(uv, lin, frame);
    float3 toP = P - frame.cameraPosition.xyz;
    float camDist = length(toP);
    float3 V = -toP / max(camDist, 1e-6f);

    // 3x3 neighbourhood statistics of this frame's samples (same surface only).
    int2 size = int2(params.traceSize);
    float3 m1 = 0.0f, m2 = 0.0f;
    float n = 0.0f, hdSum = 0.0f, hdN = 0.0f, answered = 0.0f, considered = 0.0f;
    float othersL = 0.0f, othersN = 0.0f;
    float4 c = raw.read(gid);
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 q = clamp(int2(gid) + int2(x, y), int2(0), size - 1);
            float4 s = (x == 0 && y == 0) ? c : raw.read(uint2(q));
            if (s.a == REFL_NOT_TRACED) continue;
            float4 gq = guide.read(uint2(q));
            if (rt_guide_is_sky(gq) || abs(gq.x - lin) > 0.05f * lin + 0.02f) continue;
            considered += 1.0f;
            if (s.a < 0.0f) continue;
            answered += 1.0f;
            float3 yc = rt_rgb_to_ycocg(s.rgb);
            m1 += yc; m2 += yc * yc; n += 1.0f;
            if (x != 0 || y != 0) { othersL += yc.x; othersN += 1.0f; }
            hdSum += min(s.a, 200.0f); hdN += 1.0f;
        }
    }
    float3 mean = n > 0.0f ? m1 / n : 0.0f;
    float3 sigma = n > 0.0f ? sqrt(max(m2 / n - mean * mean, 0.0f)) : 0.0f;
    float hd = c.a >= 0.0f ? min(c.a, 200.0f) : (hdN > 0.0f ? hdSum / hdN : 0.0f);

    // This frame's sample, premultiplied by its confidence (see the top of the
    // file): a traced ray is (L, 1) or "no answer" (0, 0). Not traced: the
    // mean of the answered neighbours times the share that answered, at half weight.
    bool traced = c.a != REFL_NOT_TRACED;
    float sampleConf = c.a >= 0.0f ? 1.0f : 0.0f;
    float3 sample = c.rgb * sampleConf;
    float sampleWeight = 1.0f;
    if (!traced) {
        sampleConf = considered > 0.0f ? answered / considered : 0.0f;
        sample = rt_ycocg_to_rgb(mean) * sampleConf;
        sampleWeight = n > 0.0f ? 0.5f : 0.0f;
    }

    // History: virtual hit point first (glossy), then surface motion.
    float4 hist = 0.0f;
    float4 meta = 0.0f;
    bool haveHistory = false;
    if ((params.flags & RT_FLAG_HISTORY) != 0u) {
        float pa = rt_pixel_angle(frame);
        float NdotV = dot(N, V);
        float2 offsetPrev = params.tuning2.xy;
        RTReprojection rp;
        rp.valid = false;
        if (roughness < 0.6f && hd > 0.0f) {
            float3 X = frame.cameraPosition.xyz - V * (camDist + hd);
            float2 motion = refl_project_uv(frame.viewProjNoJitter, X) - refl_project_uv(frame.prevViewProjNoJitter, X);
            float2 prevUV = uv - motion - rt_jitter_uv_delta(frame);
            float expected = refl_prev_plane_depth(prevUV, P, N, frame);
            if (expected > 0.0f) {
                float tol = rt_depth_tolerance(expected, NdotV, pa, 2.0f * float(max(params.scale.x, params.scale.y)), 0.02f);
                rp = rt_reproject(prevGuide, prevUV, frame.prevRenderSize, rt_prev_trace_size(params.scale, frame), params.scale,
                                  uint2(offsetPrev), expected, tol, N, 0.9f);
            }
        }
        if (!rp.valid) {
            float2 prevUV = uv - velocity.read(p).xy - rt_jitter_uv_delta(frame);
            float expected = -(frame.prevView * float4(P, 1.0f)).z;
            float tol = rt_depth_tolerance(expected, NdotV, pa, 2.0f * float(max(params.scale.x, params.scale.y)), 0.03f);
            rp = rt_reproject(prevGuide, prevUV, frame.prevRenderSize, rt_prev_trace_size(params.scale, frame), params.scale,
                              uint2(offsetPrev), expected, tol, N, 0.9f);
        }
        if (rp.valid) {
            for (int i = 0; i < 4; ++i) {
                float w = rp.weights[i];
                if (w <= 0.0f) continue;
                uint2 t = uint2(rp.taps[i]);
                hist += prevAccum.read(t) * w;
                meta += prevMeta.read(t) * w;
            }
            haveHistory = true;
        }
    }

    float maxLen = mix(params.tuning2.z, params.tuning.z, saturate(roughness * 2.5f));
    // Fast-moving pixels keep a shorter history: a long one smears the
    // reflected image (which moves differently from the surface) under motion.
    float speed = length(velocity.read(p).xy * frame.renderSize);   // render px per frame
    maxLen = max(4.0f, maxLen / (1.0f + 0.25f * speed));
    float len = haveHistory ? min(meta.x + sampleWeight, maxLen) : max(sampleWeight, 1.0f);
    // The history's colour without its confidence: what the neighbourhood
    // statistics (answered samples only) compare against.
    float histConf = hist.a;
    float3 histColor = histConf > 1e-3f ? hist.rgb / histConf : float3(0.0f);
    if (haveHistory && n >= 3.0f && histConf > 1e-3f) {
        // Ghosting guard: history may not stray far from what this frame sees nearby.
        float k = mix(1.25f, 2.0f, saturate(roughness * 2.0f));
        float3 h = rt_rgb_to_ycocg(histColor);
        float3 hc = clamp(h, mean - k * sigma - 1e-4f, mean + k * sigma + 1e-4f);
        float moved = length(hc - h) / max(mean.x + k * sigma.x, 1e-4f);
        histColor = rt_ycocg_to_rgb(hc);
        hist.rgb = histColor * histConf;
        // A big clamp restarts the history (4 frames), but only on near-mirrors, where the
        // reprojection is exact and a big clamp means the reflected image really changed.
        // On glossy surfaces the clamp alone guards against ghosting. There, with one ray
        // per 4x4 block landing on a new spot each frame, big clamps happen all the time
        // next to bright emitters, and restarting made the fire's reflection on the hearth
        // boil while the camera moved.
        if (moved > 0.5f && roughness < 0.15f) len = min(len, 4.0f);
    }
    // Firefly guard on glossy surfaces: a ray far brighter than both its
    // neighbours (centre excluded) and the history is cut back. Costs some
    // energy from tiny bright emitters; keeps them from sparkling.
    if (roughness > 0.1f && traced && othersN >= 3.0f) {
        float ref = othersL / othersN;
        if (haveHistory) ref = max(ref, nf_luminance(histColor));
        float limit = ref * 4.0f + 0.01f;
        sample = rt_clamp_luminance(sample, limit);
    }

    float a = haveHistory ? sampleWeight / max(len, 1.0f) : 1.0f;
    float3 rgb = haveHistory ? mix(hist.rgb, sample, a) : sample;
    float conf = haveHistory ? mix(hist.a, sampleConf, a) : sampleConf;
    float hdOut = haveHistory ? mix(meta.y, hd, a) : hd;
    outAccum.write(float4(rt_sanitize(rgb), saturate(conf)), gid);
    outMeta.write(float4(len, hdOut, 0.0f, 0.0f), gid);
}

// MARK: - Spatial filter

constant float2 kVogel[8] = {
    float2( 0.3536f,  0.0000f), float2(-0.4677f,  0.4285f), float2( 0.0874f, -0.7859f), float2( 0.5785f,  0.6476f),
    float2(-0.9325f, -0.1528f), float2( 0.7986f, -0.5650f), float2(-0.2493f,  0.9353f), float2(-0.5367f, -0.8391f),
};

kernel void refl_spatial(texture2d<float> accum [[texture(0)]],
                         texture2d<float> metaTex [[texture(1)]],
                         texture2d<float> guide [[texture(2)]],
                         texture2d<float, access::write> outColor [[texture(3)]],
                         constant RTPassParams& params [[buffer(NFBufferIndexPass)]],
                         constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (any(gid >= params.traceSize)) return;
    float4 g = guide.read(gid);
    float4 c = accum.read(gid);
    if (rt_guide_is_sky(g)) { outColor.write(c, gid); return; }
    float roughness = g.w;
    float2 meta = metaTex.read(gid).xy;
    float lin = g.x;
    float hd = meta.y;
    // Size of the specular lobe on screen, in trace pixels: the reflected image
    // is blurred by about alpha * hitDistance / (viewDistance + hitDistance).
    float alpha = roughness * roughness;
    float pa = rt_pixel_angle(frame) * float(max(params.scale.x, params.scale.y));
    float radius = alpha * hd / ((lin + hd) * pa + 1e-6f);
    radius *= meta.x < 4.0f ? 2.0f : 1.0f;            // young history: lean on neighbours
    radius = min(radius, params.tuning.w);
    if (roughness < REFL_MIRROR_ROUGHNESS || radius < 0.75f) { outColor.write(c, gid); return; }

    uint2 p = rt_trace_pixel(gid, params.scale, params.pixelOffset, frame.renderSize);
    float3 Pc = rt_view_position(nf_pixel_uv(p, frame.invRenderSize), lin, frame);
    float3 Nc = rt_guide_normal(g);
    float3 NcV = (frame.view * float4(Nc, 0.0f)).xyz;
    float normalPower = mix(64.0f, 8.0f, saturate(roughness * 2.0f));
    float planeScale = 0.01f * lin + 0.01f;
    float angle = float(nf_hash(uint3(gid, frame.frameIndex)) & 1023u) * (2.0f * NF_PI / 1024.0f);
    float2x2 rot = float2x2(float2(cos(angle), sin(angle)), float2(-sin(angle), cos(angle)));
    int2 size = int2(params.traceSize);
    float4 sum = c;
    float wsum = 1.0f;
    for (int i = 0; i < 8; ++i) {
        int2 q = int2(float2(gid) + rot * kVogel[i] * radius + 0.5f);
        if (any(q < 0) || any(q >= size)) continue;
        float4 gq = guide.read(uint2(q));
        if (rt_guide_is_sky(gq)) continue;
        uint2 pq = rt_trace_pixel(uint2(q), params.scale, params.pixelOffset, frame.renderSize);
        float3 Pq = rt_view_position(nf_pixel_uv(pq, frame.invRenderSize), gq.x, frame);
        float w = rt_plane_weight(Pc, NcV, Pq, planeScale);
        w *= rt_normal_weight(Nc, rt_guide_normal(gq), normalPower);
        w *= exp(-abs(gq.w - roughness) * 12.0f);
        sum += accum.read(uint2(q)) * w;
        wsum += w;
    }
    outColor.write(sum / wsum, gid);
}

// MARK: - Upsample and fallbacks

// Premultiplied (rgb * confidence, confidence) -> the output's straight rgb
// and confidence. Under 1e-3 confidence the colour is dropped (it would be
// weighted by that confidence in the composite anyway).
static float4 refl_unpremultiply(float4 c) {
    float conf = saturate(c.a);
    float3 rgb = c.a > 1e-3f ? rt_sanitize(c.rgb) / c.a : float3(0.0f);
    return float4(rgb, conf);
}

kernel void refl_upsample(texture2d<float> filtered [[texture(0)]],
                          texture2d<float> guide [[texture(1)]],
                          depth2d<float, access::read> depth [[texture(2)]],
                          texture2d<float> gNormal [[texture(3)]],
                          texture2d<float> gMaterial [[texture(4)]],
                          texture2d<float, access::write> outRefl [[texture(5)]],
                          constant RTPassParams& params [[buffer(NFBufferIndexPass)]],
                          constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outRefl.get_width() || gid.y >= outRefl.get_height()) return;
    float d = depth.read(gid);
    if (d <= 0.0f) { outRefl.write(float4(0.0f), gid); return; }
    if (all(params.scale == 1u)) {
        outRefl.write(refl_unpremultiply(filtered.read(gid)), gid);
        return;
    }
    float lin = nf_linear_depth(d, frame);
    float3 N = nf_oct_decode(gNormal.read(gid).xy);
    float roughness = gMaterial.read(gid).r;
    // Position in trace pixels: integer exactly at a trace pixel's own render
    // pixel (gid = q * scale + pixelOffset gives pos = q), the convention of
    // rt_reproject and gi_upsample.
    float2 pos = (float2(gid) - float2(params.pixelOffset)) / float2(params.scale);
    int2 size = int2(params.traceSize);
    float4 sum = 0.0f;
    float wsum = 0.0f;
    float bestScore = -1.0f;
    float4 best = float4(0.0f);
    // 3x3 trace pixels around the nearest one, tent weight 1.5 trace pixels wide
    // centred on pos: the old 2x2 bilinear showed the trace grid as blocks at
    // quarter resolution. (Centring the tent on pos - 0.5 shifted the image half
    // a trace pixel towards +x/+y: at q's own pixel, q and q - 1 weighed the same.)
    float2 centre = pos;
    int2 c0 = int2(floor(pos + 0.5f));
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 q = clamp(c0 + int2(x, y), int2(0), size - 1);
            float4 gq = guide.read(uint2(q));
            if (rt_guide_is_sky(gq)) continue;
            float wz = exp(-abs(gq.x - lin) / (0.03f * lin + 0.01f));
            float wn = rt_normal_weight(N, rt_guide_normal(gq), 32.0f);
            float wr = exp(-abs(gq.w - roughness) * 12.0f);
            float2 dq = abs(float2(q) - centre);
            float wb = saturate(1.0f - dq.x / 1.5f) * saturate(1.0f - dq.y / 1.5f);
            float4 c = filtered.read(uint2(q));
            float score = wz * wn * wr;
            if (score > bestScore) { bestScore = score; best = c; }
            float w = (wb + 1e-3f) * score;
            sum += c * w;
            wsum += w;
        }
    }
    float4 result = wsum > 1e-4f ? sum / wsum : best;
    outRefl.write(refl_unpremultiply(result), gid);
}

// Reflections disabled: no answer anywhere (the composite uses the GI term).
kernel void refl_neutral(texture2d<float, access::write> outRefl [[texture(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outRefl.get_width() || gid.y >= outRefl.get_height()) return;
    outRefl.write(float4(0.0f), gid);
}

// NIGHTFALL_REFL_DEBUG=raw: the raw trace texture at render size, confidence 1
// where answered (not-traced pixels show black).
kernel void refl_debug_raw(texture2d<float> raw [[texture(0)]],
                           texture2d<float, access::write> outRefl [[texture(1)]],
                           constant RTPassParams& params [[buffer(NFBufferIndexPass)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outRefl.get_width() || gid.y >= outRefl.get_height()) return;
    uint2 q = min(gid / params.scale, params.traceSize - 1u);
    float4 c = raw.read(q);
    outRefl.write(float4(c.rgb, c.a >= 0.0f ? 1.0f : 0.0f), gid);
}
