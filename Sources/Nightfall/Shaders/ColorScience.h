// ColorScience.h — colour helpers for the presentation chain (temporal
// resolve, exposure, depth of field, bloom, lens, output).
// Owner: presentation group (TemporalResolvePass … OutputPass).
//
// Contents: YCoCg, the "perceptual" luma-weighted tonemap used for TAA
// statistics, Oklab, Catmull-Rom history sampling, and the scene-referred
// sanitiser every post pass applies to its HDR inputs (fp16 overflow and NaN).

#ifndef NF_COLOR_SCIENCE_H
#define NF_COLOR_SCIENCE_H

#include "Common.h"

// Largest finite half. sceneColor is rgba16Float holding absolute nits, so a
// 1,000,000-nit lamp arrives as 65504 or +inf; NaNs can come from upstream.
#define NF_HALF_MAX 65504.0f

inline float3 nf_sanitize(float3 c) {
    // NaN test on the bits, like rt_sanitize: fast math lets the compiler
    // assume isnan() is false.
    uint3 bits = as_type<uint3>(c);
    c = select(c, float3(0.0f), (bits & 0x7fffffffu) > 0x7f800000u);
    return clamp(c, 0.0f, NF_HALF_MAX);
}

// Scalar tests on the bits (fast math folds isnan()/isinf()).
inline bool nf_is_nan(float x) { return (as_type<uint>(x) & 0x7fffffffu) > 0x7f800000u; }
inline bool nf_is_finite(float x) { return (as_type<uint>(x) & 0x7f800000u) != 0x7f800000u; }

// x clamped to [lo, hi]; NaN becomes `fallback` (±inf clamps to the nearer end).
inline float nf_sanitize_range(float x, float lo, float hi, float fallback) {
    return nf_is_nan(x) ? fallback : clamp(x, lo, hi);
}

// The exposure range every pass accepts: EV100 −20…40 (Exposure.ev100Range in Camera.swift).
#define NF_EV100_MIN (-20.0f)
#define NF_EV100_MAX 40.0f
#define NF_EXPOSURE_MIN 7.0e-13f   // 1 / (1.2 · 2^40)
#define NF_EXPOSURE_MAX 9.0e5f     // 1 / (1.2 · 2^-20)

// The exposure multiplier: ExposurePass's value, else the camera's, always finite and positive.
// One frame of inf/NaN exposure (a broken camera setting) must not reach the TAA history.
inline float nf_exposure_value(constant NFExposure& e, constant NFFrameUniforms& frame) {
    float x = e.exposure;
    if (!(nf_is_finite(x) && x > 0.0f)) x = frame.exposure;
    if (!(nf_is_finite(x) && x > 0.0f)) x = 1.0f;
    return clamp(x, NF_EXPOSURE_MIN, NF_EXPOSURE_MAX);
}

// MARK: - Bloom threshold

// The part of `c` the glare takes when `bloomThreshold` > 0: a quadratic soft knee (knee = half the
// threshold) on exposed luminance `e`·lum(c). BloomPass applies it per source pixel and OutputPass
// takes the glare's share of exactly this from each pixel, so light under the threshold is neither
// spread nor lost.
inline float3 nf_bloom_knee(float3 c, float e, float threshold) {
    float lum = nf_luminance(c) * e;
    float knee = 0.5f * threshold;
    float soft = clamp(lum - threshold + knee, 0.0f, 2.0f * knee);
    soft = soft * soft / (4.0f * knee + 1e-5f);
    float contribution = max(soft, lum - threshold) / max(lum, 1e-5f);
    return c * contribution;
}

// MARK: - YCoCg (Malvar), used for TAA neighbourhood statistics.

inline float3 nf_rgb_to_ycocg(float3 c) {
    return float3(dot(c, float3(0.25f, 0.5f, 0.25f)),
                  dot(c, float3(0.5f, 0.0f, -0.5f)),
                  dot(c, float3(-0.25f, 0.5f, -0.25f)));
}

inline float3 nf_ycocg_to_rgb(float3 c) {
    return float3(c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z);
}

// MARK: - Perceptual (Karis) mapping: c / (1 + luma). Invertible.
// `e` is the exposure, so the knee sits at display white whatever the scene units.

inline float3 nf_perceptual(float3 c, float e) {
    float3 x = c * e;
    return x / (1.0f + nf_luminance(x));
}

inline float3 nf_perceptual_inverse(float3 t, float e) {
    float l = nf_luminance(t);
    return t / (max(1.0f - l, 1e-4f) * e);
}

// MARK: - Oklab (Björn Ottosson), linear Rec.709 in.

inline float3 nf_linear_to_oklab(float3 c) {
    float3 lms = float3(dot(c, float3(0.4122214708f, 0.5363325363f, 0.0514459929f)),
                        dot(c, float3(0.2119034982f, 0.6806995451f, 0.1073969566f)),
                        dot(c, float3(0.0883024619f, 0.2817188376f, 0.6299787005f)));
    lms = sign(lms) * pow(abs(lms), 1.0f / 3.0f);
    return float3(dot(lms, float3(0.2104542553f, 0.7936177850f, -0.0040720468f)),
                  dot(lms, float3(1.9779984951f, -2.4285922050f, 0.4505937099f)),
                  dot(lms, float3(0.0259040371f, 0.7827717662f, -0.8086757660f)));
}

inline float3 nf_oklab_to_linear(float3 lab) {
    float3 lms = float3(lab.x + 0.3963377774f * lab.y + 0.2158037573f * lab.z,
                        lab.x - 0.1055613458f * lab.y - 0.0638541728f * lab.z,
                        lab.x - 0.0894841775f * lab.y - 1.2914855480f * lab.z);
    lms = lms * lms * lms;
    return float3(dot(lms, float3(4.0767416621f, -3.3077115913f, 0.2309699292f)),
                  dot(lms, float3(-1.2684380046f, 2.6097574011f, -0.3413193965f)),
                  dot(lms, float3(-0.0041960863f, -0.7034186147f, 1.7076147010f)));
}

// MARK: - Catmull-Rom sampling with 5 bilinear taps (Jimenez, "Filmic SMAA").
// Drops the four corner taps, whose weights are tiny. Can ring (negative lobes);
// callers clamp.

inline float3 nf_sample_catmull_rom(texture2d<float> tex, float2 uv, float2 size) {
    float2 pos = uv * size;
    float2 centre = floor(pos - 0.5f) + 0.5f;
    float2 f = pos - centre;
    float2 f2 = f * f, f3 = f2 * f;
    const float sharp = 0.5f;
    float2 w0 = -sharp * f3 + 2.0f * sharp * f2 - sharp * f;
    float2 w1 = (2.0f - sharp) * f3 - (3.0f - sharp) * f2 + 1.0f;
    float2 w2 = -(2.0f - sharp) * f3 + (3.0f - 2.0f * sharp) * f2 + sharp * f;
    float2 w3 = sharp * f3 - sharp * f2;
    float2 w12 = w1 + w2;
    float2 tc12 = (centre + w2 / w12) / size;
    float2 tc0 = (centre - 1.0f) / size;
    float2 tc3 = (centre + 2.0f) / size;
    float3 c = tex.sample(nf_linear_clamp, float2(tc12.x, tc0.y), level(0)).rgb * (w12.x * w0.y)
             + tex.sample(nf_linear_clamp, float2(tc0.x, tc12.y), level(0)).rgb * (w0.x * w12.y)
             + tex.sample(nf_linear_clamp, tc12, level(0)).rgb * (w12.x * w12.y)
             + tex.sample(nf_linear_clamp, float2(tc3.x, tc12.y), level(0)).rgb * (w3.x * w12.y)
             + tex.sample(nf_linear_clamp, float2(tc12.x, tc3.y), level(0)).rgb * (w12.x * w3.y);
    float wsum = w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y;
    return c / wsum;
}

#endif // NF_COLOR_SCIENCE_H
