// Lens.metal — LensPass. Presentation stage.
//
// Lens artefacts from bright lamps only (thresholded on absolute luminance in
// nits, so a lit wall never triggers them), at quarter resolution:
//   - diffraction spikes: one directional streak per spike (count from the
//     aperture blades: n spikes for even n, 2n for odd), built with three
//     Kawase streak passes (4 taps each, step growing ×b per pass), with a
//     slight spectral spread towards the tips;
//   - optional anamorphic streak (horizontal, blue-tinted);
//   - ghosts: defocused, tinted images of the lamps mirrored through the image
//     centre at several scales, with chromatic separation and an edge fade;
//   - halo: a ring around the image centre lit by lamps (Chapman).
// The result is composited into lensFlare (output/2), which OutputPass adds.
//
// Inputs:  bloom.down levels 1 (1/4) and 2 (1/8) from BloomPass
// Outputs: lensFlare

#include "ColorScience.h"

struct LensParams {
    float4 streak;      // xy = direction × step (texels), z = attenuation per tap, w = output weight (final pass)
    float4 dispersion;  // x = spectral spread of the final pass, y = threshold (nits), z = knee (nits), w = 0
    float4 ghost;       // x ghost intensity, y halo intensity, z halo radius, w aspect (width / height)
    float4 tint;        // rgb tint of this streak, w = 1 when this is the last pass (accumulate)
};

static inline float3 lens_threshold(float3 c, float threshold, float knee) {
    c = nf_sanitize(c);
    float lum = nf_luminance(c);
    float soft = clamp(lum - threshold + knee, 0.0f, 2.0f * knee);
    soft = soft * soft / (4.0f * knee + 1e-4f);
    float w = max(soft, lum - threshold) / max(lum, 1e-4f);
    return c * w;
}

kernel void lens_prefilter(texture2d<float> src [[texture(0)]],
                           texture2d<float, access::write> dst [[texture(1)]],
                           constant LensParams& p [[buffer(NFBufferIndexPass)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    // The bloom mip can be a texel smaller than dst (odd sizes, short chains).
    uint2 s = min(gid, uint2(src.get_width(), src.get_height()) - 1u);
    dst.write(float4(lens_threshold(src.read(s).rgb, p.dispersion.y, p.dispersion.z), 1.0f), gid);
}

// One Kawase streak pass: 4 taps along the direction, weights attenuation^(tap · step).
// The last pass adds its (spectrally spread) result to the accumulation texture.
kernel void lens_streak(texture2d<float> src [[texture(0)]],
                        texture2d<float, access::write> dst [[texture(1)]],
                        texture2d<float, access::read_write> accum [[texture(2)]],
                        constant LensParams& p [[buffer(NFBufferIndexPass)]],
                        uint2 gid [[thread_position_in_grid]]) {
    uint2 size = uint2(src.get_width(), src.get_height());
    if (gid.x >= size.x || gid.y >= size.y) return;
    float2 texel = 1.0f / float2(size);
    float2 uv = (float2(gid) + 0.5f) * texel;
    float2 step = p.streak.xy * texel;
    float stepLength = length(p.streak.xy);
    bool last = p.tint.w > 0.5f;
    float3 sum = 0.0f;
    float wsum = 0.0f;
    for (int s = 0; s < 4; ++s) {
        float w = pow(p.streak.z, float(s) * stepLength);
        if (last) {
            // Spectral spread: red reaches a little further than blue along the spike.
            float spread = p.dispersion.x * float(s);
            float r = src.sample(nf_linear_clamp, uv + step * float(s) * (1.0f + spread), level(0)).r;
            float g = src.sample(nf_linear_clamp, uv + step * float(s), level(0)).g;
            float b = src.sample(nf_linear_clamp, uv + step * float(s) * (1.0f - spread), level(0)).b;
            sum += float3(r, g, b) * w;
        } else {
            sum += src.sample(nf_linear_clamp, uv + step * float(s), level(0)).rgb * w;
        }
        wsum += w;
    }
    float3 result = sum / wsum;
    if (last) {
        accum.write(accum.read(gid) + float4(result * p.streak.w * p.tint.rgb, 0.0f), gid);
    } else {
        dst.write(float4(result, 1.0f), gid);
    }
}

kernel void lens_clear(texture2d<float, access::write> dst [[texture(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(float4(0.0f), gid);
}

constant float kGhostScale[5] = { -0.55f, -1.25f, 0.42f, -0.22f, 1.55f };
constant float3 kGhostTint[5] = {
    float3(1.00f, 0.72f, 0.38f),   // amber
    float3(0.40f, 0.85f, 0.75f),   // teal
    float3(0.72f, 0.50f, 1.00f),   // violet
    float3(0.55f, 1.00f, 0.50f),   // green (coating)
    float3(1.00f, 0.55f, 0.75f),   // rose
};
constant float kGhostWeight[5] = { 1.0f, 0.55f, 0.7f, 0.45f, 0.35f };

// Ghosts and halo from the soft 1/8-resolution source; writes the star texture's companion.
kernel void lens_ghosts(texture2d<float> soft [[texture(0)]],
                        texture2d<float, access::write> dst [[texture(1)]],
                        constant LensParams& p [[buffer(NFBufferIndexPass)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(dst.get_width(), dst.get_height());
    float threshold = p.dispersion.y, knee = p.dispersion.z;
    float3 sum = 0.0f;
    float2 d = uv - 0.5f;
    for (int k = 0; k < 5; ++k) {
        float s = kGhostScale[k];
        // A ghost at scale s shows the lamp at P where uv = 0.5 + (P - 0.5)·s.
        float ca = 0.008f;
        float2 pr = 0.5f + d / (s * (1.0f + ca));
        float2 pg = 0.5f + d / s;
        float2 pb = 0.5f + d / (s * (1.0f - ca));
        float edge = 1.0f - smoothstep(0.3f, 0.5f, max(abs(pg.x - 0.5f), abs(pg.y - 0.5f)));
        if (edge <= 0.0f) continue;
        float3 c = float3(lens_threshold(soft.sample(nf_linear_clamp, pr, level(0)).rgb, threshold, knee).r,
                          lens_threshold(soft.sample(nf_linear_clamp, pg, level(0)).rgb, threshold, knee).g,
                          lens_threshold(soft.sample(nf_linear_clamp, pb, level(0)).rgb, threshold, knee).b);
        // Energy spreads over the ghost's area (∝ 1/s²): smaller-scale ghosts are brighter.
        sum += c * kGhostTint[k] * kGhostWeight[k] * edge * min(s * s, 1.0f);
    }
    sum *= p.ghost.x;

    // Halo: lamps light a ring of radius h around the image centre (aspect-corrected).
    if (p.ghost.y > 0.0f) {
        float2 da = d * float2(p.ghost.w, 1.0f);
        float r = length(da);
        float2 dir = r > 1e-4f ? da / r : float2(0.0f);
        float2 src = uv - (dir * p.ghost.z) / float2(p.ghost.w, 1.0f);     // the lamp sits h towards the centre
        float ring = exp(-pow((r - p.ghost.z) / (0.18f * p.ghost.z), 2.0f)) + 0.35f;
        float inFrame = 1.0f - smoothstep(0.4f, 0.5f, max(abs(src.x - 0.5f), abs(src.y - 0.5f)));
        float3 h = lens_threshold(soft.sample(nf_linear_clamp, src, level(0)).rgb, threshold, knee);
        // Slight spectral tint of the ring: warm outside, cool inside.
        float3 spectral = mix(float3(0.6f, 0.75f, 1.0f), float3(1.0f, 0.8f, 0.6f), saturate((r - p.ghost.z * 0.9f) / (0.2f * p.ghost.z)));
        sum += h * spectral * ring * inFrame * p.ghost.y;
    }
    dst.write(float4(nf_sanitize(sum), 1.0f), gid);
}

kernel void lens_composite(texture2d<float> star [[texture(0)]],
                           texture2d<float> ghosts [[texture(1)]],
                           texture2d<float, access::write> lensFlare [[texture(2)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= lensFlare.get_width() || gid.y >= lensFlare.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(lensFlare.get_width(), lensFlare.get_height());
    float3 c = star.sample(nf_linear_clamp, uv, level(0)).rgb + ghosts.sample(nf_linear_clamp, uv, level(0)).rgb;
    lensFlare.write(float4(nf_sanitize(c), 1.0f), gid);
}
