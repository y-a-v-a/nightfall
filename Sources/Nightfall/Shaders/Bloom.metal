// Bloom.metal — BloomPass. Presentation stage.
//
// The round part of the camera's glare (GlareModel.swift): a point-spread
// function with a tight core and a long tail. The image is filtered down a
// mip chain with the 13-tap "dual box" filter (Jimenez, CoD: Advanced
// Warfare), then added back up with a 3×3 tent. Level i carries an RGB weight
// w_i (lens scatter as a power law, aperture diffraction as r^-3, red film
// halation at one size), so the result is sum(w_i · level_i). OutputPass
// takes sum(w_i) of the image per channel (of the part over the threshold,
// when there is one): the glare moves light, it never adds or loses any.
//
// No threshold by default (an optional soft knee exists). The Karis average
// on the first downsample is optional and off by default: TAA has already
// made fireflies stable, and the Karis weights take energy out of exactly the
// sub-pixel lamps that must bloom.
//
// Inputs:  postColor, exposure buffer (for the soft knee), optional dirt mask
// Outputs: bloomPyramid mip 0 (output/2), read by OutputPass

#include "ColorScience.h"

struct BloomDownParams {
    float2 srcTexel;       // 1 / source size
    float karis;           // 0 = plain average, 1 = full Karis weighting (first level only)
    float threshold;       // soft-knee threshold in exposed luminance, 0 = none
};

struct BloomUpParams {
    float4 weight;         // rgb = w_i: weight of this level's downsampled image
    float4 upWeight;       // rgb = scale of the upsampled smaller levels (1, or w of the smallest level)
    float2 srcTexel;       // 1 / size of the lower (smaller) level
    float dirt;            // dirt-mask intensity (final step only)
    float _pad;
};

static inline float karis_weight(float3 c, float e, float k) {
    return 1.0f / (1.0f + k * nf_luminance(c) * e);
}

// With a threshold (first level only): the bilinear tap at the pixel corner `corner` (in source
// pixels), made of the four pixels' thresholded colours. Thresholding each pixel before any
// averaging is what OutputPass takes away per pixel, so the two agree exactly.
static inline float3 bloom_knee_tap(texture2d<float> src, int2 corner, float e, float threshold) {
    int2 mx = int2(src.get_width(), src.get_height()) - 1;
    float3 s = 0.0f;
    for (int q = 0; q < 4; ++q) {
        int2 pixel = clamp(corner + int2(q & 1, q >> 1) - 1, int2(0), mx);
        s += nf_bloom_knee(nf_sanitize(src.read(uint2(pixel)).rgb), e, threshold);
    }
    return s * 0.25f;
}

kernel void bloom_downsample(texture2d<float> src [[texture(0)]],
                             texture2d<float, access::write> dst [[texture(1)]],
                             constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                             constant NFExposure& exposureData [[buffer(NFBufferIndexPass)]],
                             constant BloomDownParams& p [[buffer(NFBufferIndexPass + 1)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(dst.get_width(), dst.get_height());
    float2 t = p.srcTexel;
    // 13 bilinear taps: 4 inner (±1 texel), 9 outer (0, ±2 texels).
    float3 a, b, c, d, e, f, g, h, i, j, k, l, m;
    if (p.threshold > 0.0f) {
        // The taps sit on source pixel corners: read the pixels and threshold each one.
        float ex = nf_exposure_value(exposureData, frame);
        int2 o = int2(round(uv / t));
        a = bloom_knee_tap(src, o + int2(-2, -2), ex, p.threshold);
        b = bloom_knee_tap(src, o + int2( 0, -2), ex, p.threshold);
        c = bloom_knee_tap(src, o + int2( 2, -2), ex, p.threshold);
        d = bloom_knee_tap(src, o + int2(-2,  0), ex, p.threshold);
        e = bloom_knee_tap(src, o, ex, p.threshold);
        f = bloom_knee_tap(src, o + int2( 2,  0), ex, p.threshold);
        g = bloom_knee_tap(src, o + int2(-2,  2), ex, p.threshold);
        h = bloom_knee_tap(src, o + int2( 0,  2), ex, p.threshold);
        i = bloom_knee_tap(src, o + int2( 2,  2), ex, p.threshold);
        j = bloom_knee_tap(src, o + int2(-1, -1), ex, p.threshold);
        k = bloom_knee_tap(src, o + int2( 1, -1), ex, p.threshold);
        l = bloom_knee_tap(src, o + int2(-1,  1), ex, p.threshold);
        m = bloom_knee_tap(src, o + int2( 1,  1), ex, p.threshold);
    } else {
        a = src.sample(nf_linear_clamp, uv + t * float2(-2, -2), level(0)).rgb;
        b = src.sample(nf_linear_clamp, uv + t * float2( 0, -2), level(0)).rgb;
        c = src.sample(nf_linear_clamp, uv + t * float2( 2, -2), level(0)).rgb;
        d = src.sample(nf_linear_clamp, uv + t * float2(-2,  0), level(0)).rgb;
        e = src.sample(nf_linear_clamp, uv, level(0)).rgb;
        f = src.sample(nf_linear_clamp, uv + t * float2( 2,  0), level(0)).rgb;
        g = src.sample(nf_linear_clamp, uv + t * float2(-2,  2), level(0)).rgb;
        h = src.sample(nf_linear_clamp, uv + t * float2( 0,  2), level(0)).rgb;
        i = src.sample(nf_linear_clamp, uv + t * float2( 2,  2), level(0)).rgb;
        j = src.sample(nf_linear_clamp, uv + t * float2(-1, -1), level(0)).rgb;
        k = src.sample(nf_linear_clamp, uv + t * float2( 1, -1), level(0)).rgb;
        l = src.sample(nf_linear_clamp, uv + t * float2(-1,  1), level(0)).rgb;
        m = src.sample(nf_linear_clamp, uv + t * float2( 1,  1), level(0)).rgb;
    }
    // Five overlapping 2×2 boxes: centre (weight 0.5) and four corners (0.125 each).
    float3 g0 = (j + k + l + m) * 0.25f;
    float3 g1 = (a + b + d + e) * 0.25f;
    float3 g2 = (b + c + e + f) * 0.25f;
    float3 g3 = (d + e + g + h) * 0.25f;
    float3 g4 = (e + f + h + i) * 0.25f;
    float3 result;
    if (p.karis > 0.0f) {
        float ex = nf_exposure_value(exposureData, frame);
        float w0 = 0.5f * karis_weight(g0, ex, p.karis);
        float w1 = 0.125f * karis_weight(g1, ex, p.karis);
        float w2 = 0.125f * karis_weight(g2, ex, p.karis);
        float w3 = 0.125f * karis_weight(g3, ex, p.karis);
        float w4 = 0.125f * karis_weight(g4, ex, p.karis);
        result = (g0 * w0 + g1 * w1 + g2 * w2 + g3 * w3 + g4 * w4) / (w0 + w1 + w2 + w3 + w4);
    } else {
        result = g0 * 0.5f + (g1 + g2 + g3 + g4) * 0.125f;
    }
    result = nf_sanitize(result);
    dst.write(float4(result, 1.0f), gid);
}

// up_i = w_i · down_i + tent3x3(up_{i+1}).  Used for every level, including the
// last step that writes bloomPyramid mip 0 (with the optional dirt term).
kernel void bloom_upsample(texture2d<float> lower [[texture(0)]],
                           texture2d<float> down [[texture(1)]],
                           texture2d<float, access::write> dst [[texture(2)]],
                           texture2d<float> dirtMask [[texture(3)]],
                           constant BloomUpParams& p [[buffer(NFBufferIndexPass)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(dst.get_width(), dst.get_height());
    float2 t = p.srcTexel;
    float3 s = lower.sample(nf_linear_clamp, uv, level(0)).rgb * 4.0f;
    s += (lower.sample(nf_linear_clamp, uv + t * float2(-1, 0), level(0)).rgb
        + lower.sample(nf_linear_clamp, uv + t * float2( 1, 0), level(0)).rgb
        + lower.sample(nf_linear_clamp, uv + t * float2( 0, -1), level(0)).rgb
        + lower.sample(nf_linear_clamp, uv + t * float2( 0,  1), level(0)).rgb) * 2.0f;
    s += lower.sample(nf_linear_clamp, uv + t * float2(-1, -1), level(0)).rgb
       + lower.sample(nf_linear_clamp, uv + t * float2( 1, -1), level(0)).rgb
       + lower.sample(nf_linear_clamp, uv + t * float2(-1,  1), level(0)).rgb
       + lower.sample(nf_linear_clamp, uv + t * float2( 1,  1), level(0)).rgb;
    float3 up = s * (1.0f / 16.0f) * p.upWeight.rgb;
    float3 result = down.read(gid).rgb * p.weight.rgb + up;
    if (p.dirt > 0.0f) {
        // Lens dirt lights up with the wide glare (the upsampled lower levels), not the core.
        result += up * dirtMask.sample(nf_linear_clamp, uv).rgb * p.dirt;
    }
    dst.write(float4(nf_sanitize(result), 1.0f), gid);
}

kernel void bloom_clear(texture2d<float, access::write> mip0 [[texture(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= mip0.get_width() || gid.y >= mip0.get_height()) return;
    mip0.write(float4(0.0f), gid);
}
