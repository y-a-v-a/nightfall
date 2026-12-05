// Exposure.metal — ExposurePass. Presentation stage.
//
// Manual mode: the physical camera's exposure (aperture, shutter, ISO, which
// FrameUniforms carries as ev100), minus the extra compensation.
// Auto mode:
//   1. exposure_histogram: centre-weighted histogram of log2 luminance of
//      `resolved`, read as 2×2 averages (bilinear tap between four pixels),
//      threadgroup atomics merged into a global buffer.
//   2. exposure_adapt: one threadgroup. Averages log luminance between the low
//      and high percentiles (so the dark basin and the lamps both stop
//      dominating), converts to EV100 (K = 12.5), clamps to the night range,
//      applies compensation, then adapts from last frame's EV with separate
//      speeds up and down (exponential, frame-rate independent).
//
// Inputs:  resolved, FrameUniforms (camera EV100, deltaTime)
// Outputs: exposure buffer (NFExposure), read by TAA (next frame), DoF, bloom, lens, OutputPass

#include "ColorScience.h"

#define EXPOSURE_BINS 128

struct ExposureParams {
    float minLog2;          // log2 luminance of bin 0
    float log2Range;        // log2 span of all bins
    float lowPercentile;
    float highPercentile;
    float minEV;
    float maxEV;
    float compensation;     // stops, positive = brighter
    float speedUp;          // stops per second when EV rises (scene got brighter)
    float speedDown;        // stops per second when EV falls (scene got darker)
    float reset;            // 1 = snap to the target
    float centreWeight;
    float autoMode;         // 1 = auto, 0 = manual
};

struct ExposureState {
    float ev100;
    float valid;
    float _pad0;
    float _pad1;
};

kernel void exposure_clear(device atomic_uint* histogram [[buffer(NFBufferIndexPass)]],
                           uint gid [[thread_position_in_grid]]) {
    if (gid < EXPOSURE_BINS) atomic_store_explicit(&histogram[gid], 0u, memory_order_relaxed);
}

// Dispatched as whole EXPOSURE_GROUP × EXPOSURE_GROUP threadgroups (ExposurePass.encodeHistogram,
// never partial edge groups), so the fixed set of threads that clears and flushes the threadgroup
// bins always exists. Threads past the image only take part in that.
#define EXPOSURE_GROUP 8

kernel void exposure_histogram(texture2d<float> resolved [[texture(0)]],
                               device atomic_uint* histogram [[buffer(NFBufferIndexPass)]],
                               constant ExposureParams& p [[buffer(NFBufferIndexPass + 1)]],
                               uint2 gid [[thread_position_in_grid]],
                               uint2 lid2 [[thread_position_in_threadgroup]]) {
    threadgroup atomic_uint local[EXPOSURE_BINS];
    const uint groupThreads = EXPOSURE_GROUP * EXPOSURE_GROUP;
    uint lid = lid2.y * EXPOSURE_GROUP + lid2.x;
    for (uint i = lid; i < EXPOSURE_BINS; i += groupThreads) atomic_store_explicit(&local[i], 0u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // One thread per 2×2 block: the bilinear tap at the shared corner averages four pixels.
    float2 size = float2(resolved.get_width(), resolved.get_height());
    if (float(gid.x * 2 + 1) < size.x && float(gid.y * 2 + 1) < size.y) {
        float2 uv = (float2(gid) * 2.0f + 1.0f) / size;
        float lum = nf_luminance(nf_sanitize(resolved.sample(nf_linear_clamp, uv, level(0)).rgb));
        float t = saturate((log2(max(lum, 1e-6f)) - p.minLog2) / p.log2Range);
        uint bin = min(uint(t * float(EXPOSURE_BINS - 1) + 0.5f), uint(EXPOSURE_BINS - 1));
        // Centre weighting: 1 at the centre falling to (1 - centreWeight) at the corners.
        float2 d = (uv - 0.5f) * float2(size.x / size.y, 1.0f);
        float w = 1.0f - p.centreWeight * saturate(dot(d, d) * 2.5f);
        atomic_fetch_add_explicit(&local[bin], uint(w * 16.0f + 0.5f), memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint i = lid; i < EXPOSURE_BINS; i += groupThreads) {
        uint v = atomic_load_explicit(&local[i], memory_order_relaxed);
        if (v > 0u) atomic_fetch_add_explicit(&histogram[i], v, memory_order_relaxed);
    }
}

static inline float exposure_from_ev(float ev) { return 1.0f / (1.2f * exp2(ev)); }

kernel void exposure_adapt(device const uint* histogram [[buffer(NFBufferIndexPass)]],
                           constant ExposureParams& p [[buffer(NFBufferIndexPass + 1)]],
                           device ExposureState& state [[buffer(NFBufferIndexPass + 2)]],
                           device NFExposure& outExposure [[buffer(NFBufferIndexPass + 3)]],
                           constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                           uint tid [[thread_position_in_grid]]) {
    if (tid != 0) return;
    float avgLum = 0.0f;
    float target;
    if (p.autoMode > 0.5f) {
        float total = 0.0f;
        for (uint i = 0; i < EXPOSURE_BINS; ++i) total += float(histogram[i]);
        float lo = total * p.lowPercentile, hi = total * p.highPercentile;
        float acc = 0.0f, sum = 0.0f, weight = 0.0f;
        for (uint i = 0; i < EXPOSURE_BINS; ++i) {
            float c = float(histogram[i]);
            // Part of this bin inside [lo, hi].
            float inside = max(min(acc + c, hi) - max(acc, lo), 0.0f);
            float logLum = p.minLog2 + (float(i) / float(EXPOSURE_BINS - 1)) * p.log2Range;
            sum += inside * logLum;
            weight += inside;
            acc += c;
        }
        avgLum = weight > 0.0f ? exp2(sum / weight) : 1.0f;
        target = clamp(log2(max(avgLum, 1e-6f) * 100.0f / 12.5f), p.minEV, p.maxEV);
    } else {
        target = frame.ev100;
    }
    target -= p.compensation;
    // A broken camera setting (aperture 0, negative shutter) must not give inf/NaN: the TAA
    // history would keep it. Camera.ev100 is already sanitised; this is the GPU-side guard.
    bool prevValid = state.valid > 0.5f && nf_is_finite(state.ev100);
    target = nf_sanitize_range(target, NF_EV100_MIN, NF_EV100_MAX, prevValid ? state.ev100 : 0.0f);

    float ev = target;
    if (p.reset < 0.5f && prevValid && p.autoMode > 0.5f) {
        float prev = clamp(state.ev100, NF_EV100_MIN, NF_EV100_MAX);
        float speed = target > prev ? p.speedUp : p.speedDown;
        // Exponential approach: frame-rate independent; `speed` is the rate constant (1/s).
        ev = prev + (target - prev) * (1.0f - exp(-speed * max(frame.deltaTime, 0.0f)));
        ev = nf_sanitize_range(ev, NF_EV100_MIN, NF_EV100_MAX, target);
    }
    state.ev100 = ev;
    state.valid = 1.0f;
    NFExposure e;
    e.exposure = exposure_from_ev(ev);
    e.ev100 = ev;
    e.averageLuminance = avgLum;
    e._pad = 0.0f;
    outExposure = e;
}
