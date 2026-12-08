// TemporalResolve.metal — TemporalResolvePass. Presentation stage of the
// article (the PSSR role): in-house temporal upscaling anti-aliasing.
//
// Inputs:  sceneColor (render size, jittered, nits), velocity (render, UV,
//          current - previous, un-jittered), depth (render, reverse-Z),
//          linearDepthPyramid mip 0, sceneColorHistory (output size, rgb =
//          colour, a = accumulated sample weight), taa.prevDepth (last
//          frame's linear depth, valid in last frame's render region,
//          frame.prevRenderSize), exposure buffer (last frame's value).
//          Render-size inputs are read only inside renderSize.
// Outputs: resolved (output size; rgb colour, a = sample weight). Sharpening
//          is done by OutputPass on the display path. When the city lights
//          run, the same colour (alpha 0) also goes to distantLights.lit.
//
// How a pixel of the output is made:
//   1. Find the render pixel closest to the output pixel centre, taking the
//      jitter into account (a render sample at pixel i shows the scene at
//      i + 0.5 - jitter).
//   2. Velocity dilation: use the velocity of the nearest-depth pixel in the
//      3×3 render neighbourhood, so edges carry the foreground motion.
//   3. Current-frame estimate: the 3×3 render samples weighted by a
//      Blackman-Harris-like kernel on their distance (in output pixels) to
//      the output pixel centre. The unnormalised weight sum says how well this
//      frame sampled this output pixel; it is the frame's "sample count" in
//      the accumulation (upscaling-aware accumulation, as in Karis's TAAU).
//   4. History: Catmull-Rom at the reprojected position.
//   5. Rejection: variance clip in YCoCg of the luma-weighted (perceptual)
//      colours. The box widens for still pixels and where the previous depth
//      confirms the history (no disocclusion), and narrows under motion.
//      Isolated bright points keep part of their history (anti-flicker).
//      History weight decays with how far the clip moved it.
//   6. Blend: weighted accumulation, the current weight reduced for very
//      bright samples under motion (luma weighting) so sparse lights do not
//      flicker.

#include "ColorScience.h"

struct TAAParams {
    float4 jitter;        // xy = jitter in render pixels (+x right, +y down), zw = 0
    float4 sizes;         // xy = render size, zw = output size
    float minBlend;       // smallest current-frame weight fraction
    float antiFlicker;    // clip-box widening for trusted pixels
    float historyValid;   // 0 on the first frame / after a cut
    float litBase;        // 1: also write the result, alpha 0, into litBase (DistantLightsPass draws onto it)
    float prevDepthValid; // 1 when taa.prevDepth is last frame's (0 after MetalFX or native frames)
    float _pad0, _pad1, _pad2;
};

constant float2 kOffsets[9] = {
    float2(-1, -1), float2(0, -1), float2(1, -1),
    float2(-1,  0), float2(0,  0), float2(1,  0),
    float2(-1,  1), float2(0,  1), float2(1,  1),
};

// Finite and positive whatever the camera or ExposurePass produced (nf_exposure_value).
static inline float taa_exposure(constant NFExposure& e, constant NFFrameUniforms& frame) {
    return nf_exposure_value(e, frame);
}

kernel void taa_resolve(texture2d<float> sceneColor [[texture(0)]],
                        texture2d<float> velocity [[texture(1)]],
                        depth2d<float> depth [[texture(2)]],
                        texture2d<float> history [[texture(3)]],
                        texture2d<float> prevLinearDepth [[texture(4)]],
                        texture2d<float, access::write> resolved [[texture(5)]],
                        texture2d<float, access::write> litBase [[texture(6)]],
                        constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                        constant NFExposure& exposureData [[buffer(NFBufferIndexPass)]],
                        constant TAAParams& p [[buffer(NFBufferIndexPass + 1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    float2 renderSize = p.sizes.xy;
    float2 outputSize = p.sizes.zw;
    if (gid.x >= uint(outputSize.x) || gid.y >= uint(outputSize.y)) return;
    float e = taa_exposure(exposureData, frame);
    float2 uv = (float2(gid) + 0.5f) / outputSize;
    float2 jitter = p.jitter.xy;

    // 1. Output pixel centre in render pixels, and the nearest render sample.
    float2 xr = uv * renderSize;
    int2 i0 = int2(floor(xr + jitter));
    int2 maxPixel = int2(renderSize) - 1;
    float outPerRender = outputSize.x / renderSize.x;   // output pixels per render pixel (> 1 when upscaling)

    // 2–3. Neighbourhood: colour statistics, reconstruction weights, closest depth.
    float3 m1 = 0.0f, m2 = 0.0f;
    float3 cmin = float3(1e9f), cmax = float3(-1e9f);
    float3 sum = 0.0f;
    float wsum = 0.0f;
    float closestDepth = -1.0f;
    int2 closestPixel = i0;
    float maxLuma = 0.0f;
    for (int k = 0; k < 9; ++k) {
        int2 ip = clamp(i0 + int2(kOffsets[k]), int2(0), maxPixel);
        float3 c = nf_sanitize(sceneColor.read(uint2(ip)).rgb);
        float3 t = nf_perceptual(c, e);
        float3 y = nf_rgb_to_ycocg(t);
        m1 += y;
        m2 += y * y;
        cmin = min(cmin, y);
        cmax = max(cmax, y);
        // Distance from the sample's true (un-jittered) position to the output pixel centre, in output pixels.
        float2 d = ((float2(ip) + 0.5f - jitter) - xr) * outPerRender;
        float w = exp(-2.29f * dot(d, d));        // Gaussian fit of Blackman-Harris, 1 output pixel wide
        // Reconstruct in linear light: averaging in a compressed space would undercount sparse lamps.
        sum += c * w;
        wsum += w;
        float dz = depth.read(uint2(ip));
        if (dz > closestDepth) { closestDepth = dz; closestPixel = ip; }
        maxLuma = max(maxLuma, y.x);
    }
    // Normalised current estimate. When no sample is near (wsum tiny) this is still the nearest-weighted average.
    float3 currentC = sum / max(wsum, 1e-6f);
    float3 currentY = nf_rgb_to_ycocg(nf_perceptual(currentC, e));
    float3 mean = m1 / 9.0f;
    float3 sigma = sqrt(max(m2 / 9.0f - mean * mean, 0.0f));

    // 2. Dilated velocity and reprojection.
    float2 v = velocity.read(uint2(closestPixel)).xy;
    float2 prevUV = uv - v;
    float motionPixels = length(v * outputSize);
    bool offscreen = any(prevUV < 0.0f) || any(prevUV > 1.0f);

    // Disocclusion: does last frame's depth at the reprojected spot match where this surface was?
    // Without last frame's depth (the first TAA frame after MetalFX or native frames: taa.prevDepth is
    // older than that) nothing confirms the history, so it gets the cautious, untrusted treatment.
    float trust = 0.0f;
    if (p.historyValid > 0.5f && p.prevDepthValid > 0.5f && !offscreen) {
        float2 sampleUV = (float2(closestPixel) + 0.5f) / renderSize;   // jittered pixel centre, matches the jittered matrices
        float3 world = nf_world_position(sampleUV, closestDepth, frame);
        float expected = closestDepth > 0.0f ? -(frame.prevView * float4(world, 1.0f)).z : NF_SKY_LINEAR_DEPTH;
        // Nearest of the 2×2 previous depths (point sampling avoids mixing foreground and background).
        // Last frame's depth covers last frame's render size (it differs after a dynamic-resolution step).
        float2 pp = prevUV * frame.prevRenderSize - 0.5f;
        int2 b = int2(floor(pp));
        int2 maxPrevPixel = int2(frame.prevRenderSize) - 1;
        float best = 1e30f;
        for (int j = 0; j < 4; ++j) {
            int2 q = clamp(b + int2(j & 1, j >> 1), int2(0), maxPrevPixel);
            float zp = prevLinearDepth.read(uint2(q)).r;
            // Only "something was in front of this point last frame" is a disocclusion (history shows the
            // occluder). A farther previous depth means new geometry appeared in front (or a sub-pixel lamp
            // missed by last frame's samples); the clip box handles that, so it is not distrusted.
            float rel = max(expected - zp, 0.0f) / max(zp, 1e-3f);
            best = min(best, rel);
        }
        bool sky = expected >= NF_SKY_LINEAR_DEPTH * 0.5f;
        trust = sky ? 1.0f : 1.0f - smoothstep(0.02f, 0.08f, best);
    }

    float3 outC;
    float outWeight;
    if (p.historyValid < 0.5f || offscreen) {
        outC = currentC;
        outWeight = max(wsum, 0.5f);
    } else {
        float4 hist = history.sample(nf_linear_clamp, prevUV, level(0));
        float3 histC = max(nf_sample_catmull_rom(history, prevUV, outputSize), 0.0f);
        histC = nf_sanitize(histC);
        // The accumulated weight is history too: a NaN or inf in it (from any one bad frame) would
        // otherwise stay in the history for good. Bit-pattern test: fast math folds isnan().
        float maxWeight = 1.0f / max(p.minBlend, 1e-3f);
        float histWeight = nf_sanitize_range(hist.a, 0.0f, maxWeight, 0.0f);
        float3 histT = nf_perceptual(histC, e);
        float3 histY = nf_rgb_to_ycocg(histT);

        // 5. Clip box. Still pixels and depth-confirmed history get a wider box (they cannot ghost much);
        //    moving or disoccluded pixels get the classic tight box.
        float still = 1.0f - smoothstep(0.05f, 0.75f, motionPixels);
        float gamma = 1.0f + p.antiFlicker * (0.6f * trust + 2.0f * still * trust);
        float3 boxMin = max(mean - gamma * sigma, cmin - (gamma - 1.0f) * sigma);
        float3 boxMax = min(mean + gamma * sigma, cmax + (gamma - 1.0f) * sigma);
        boxMin = min(boxMin, currentY);
        boxMax = max(boxMax, currentY);

        // Clip towards the box centre along the line to the history (Playdead/INSIDE).
        float3 centre = 0.5f * (boxMax + boxMin);
        float3 extent = 0.5f * (boxMax - boxMin) + 1e-5f;
        float3 offset = histY - centre;
        float3 ratio = abs(offset / extent);
        float maxRatio = max(ratio.x, max(ratio.y, ratio.z));
        float3 clippedY = maxRatio > 1.0f ? centre + offset / maxRatio : histY;

        // Still pixels whose depth history agrees cannot ghost from motion: skip most of the clip, so
        // sub-pixel lamps that this frame's samples missed converge to their true (coverage) average.
        // The weight cap (minBlend) still lets lighting changes through within ~1/minBlend frames.
        float relax = saturate(p.antiFlicker) * still * trust;
        clippedY = mix(clippedY, histY, relax * 0.97f);
        // Anti-flicker under slow motion for isolated bright points: a history much brighter than the whole
        // neighbourhood, on trusted surfaces, keeps most of its brightness and decays over several frames
        // instead of vanishing in one.
        float excess = max(histY.x - max(boxMax.x, maxLuma), 0.0f);
        // Only for slow motion: a lamp that really moved several pixels must not leave a trail.
        float slow = 1.0f - smoothstep(0.5f, 2.5f, motionPixels);
        float keep = saturate(p.antiFlicker) * trust * 0.75f * saturate(excess * 8.0f) * slow;
        float3 keptY = mix(clippedY, histY, keep);

        // History confidence falls with how far the clip moved it (disocclusion, lighting change).
        float moved = length(keptY - histY) / (histY.x + 0.02f);
        float decay = exp(-4.0f * moved);
        histWeight *= decay * mix(0.25f, 1.0f, trust);

        // 6. Accumulate. Under motion, very bright current samples get less weight (luma weighting) so
        //    lamps that are only sometimes sampled do not pulse.
        float curWeight = wsum;
        float motionish = 1.0f - still;
        float lumaWeightCur = 1.0f / (1.0f + motionish * currentY.x * 4.0f);
        float lumaWeightHist = 1.0f / (1.0f + motionish * keptY.x * 4.0f);
        histWeight = nf_sanitize_range(histWeight, 0.0f, maxWeight, 0.0f);
        float a = curWeight * lumaWeightCur;
        float b = histWeight * lumaWeightHist;
        // Blend in linear light (energy-correct for lamps sampled on only some frames).
        // Untouched history goes through as is (the perceptual inverse is ill-conditioned for lamps).
        float3 keptC = all(abs(keptY - histY) < 1e-5f) ? histC : nf_perceptual_inverse(max(nf_ycocg_to_rgb(keptY), 0.0f), e);
        outC = (currentC * a + keptC * b) / max(a + b, 1e-6f);
        outWeight = nf_sanitize_range(histWeight + curWeight, 0.0f, maxWeight, 0.0f);
    }
    float3 result = nf_sanitize(outC);
    resolved.write(float4(result, outWeight), gid);
    // A second copy for the city lights to be drawn onto, so the history above stays without them.
    // Alpha 0: the lights add their aureole luminance there.
    if (p.litBase > 0.5f) litBase.write(float4(result, 0.0f), gid);
}

// Double exposure, before the temporal resolve: each render pixel of sceneColor gets the gain of
// its own depth (same jittered pixel, so the two always line up). Doing it after the resolve, at
// output resolution, read the jittered depth at the wrong place every frame, and silhouettes
// against the far field (window frames against the city) flickered with the jitter pattern.
kernel void taa_far_exposure(texture2d<float, access::read_write> sceneColor [[texture(0)]],
                             texture2d<float, access::read> linearDepth [[texture(1)]],
                             constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    float4 c = sceneColor.read(gid);
    sceneColor.write(float4(c.rgb * nf_far_exposure_gain(linearDepth.read(gid).r, frame), c.a), gid);
}

// Bilinear upscale of sceneColor into resolved: the pass's neutral output
// (disabled pass, or the `.native` mode where the sizes match).
kernel void taa_passthrough(texture2d<float> sceneColor [[texture(0)]],
                            texture2d<float, access::write> resolved [[texture(1)]],
                            constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= resolved.get_width() || gid.y >= resolved.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(resolved.get_width(), resolved.get_height());
    float3 c = nf_sanitize(sceneColor.sample(nf_linear_clamp, nf_render_uv(uv, frame), level(0)).rgb);
    resolved.write(float4(c, 1.0f), gid);
}

// MetalFX exposure input: a 1×1 texture holding the exposure multiplier.
kernel void taa_exposure_texture(texture2d<float, access::write> dst [[texture(0)]],
                                 constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                 constant NFExposure& exposureData [[buffer(NFBufferIndexPass)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x != 0 || gid.y != 0) return;
    dst.write(float4(taa_exposure(exposureData, frame)), gid);
}

// MetalFX input sanitiser: fp16 overflow (inf) and NaN would poison its history.
kernel void taa_sanitize(texture2d<float> src [[texture(0)]],
                         texture2d<float, access::write> dst [[texture(1)]],
                         constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    dst.write(float4(nf_sanitize(src.read(gid).rgb), 1.0f), gid);
}
