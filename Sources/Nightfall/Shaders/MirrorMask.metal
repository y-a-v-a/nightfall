// MirrorMask.metal — the mirror mask (PlanarMirrors.h). Run by ForwardReflectionsPass
// after its trace, read by TransparentPass and DistantLightsPass.
//
//   fwr_mirror_raw      this frame, at the jittered pixel positions: for the front-most
//                       glass, if it lies in a chosen mirror plane, its slab reflectance
//                       x the share of the reflection that left the house, and the plane
//                       id. TransparentPass reads the id to leave the panorama out on
//                       those pixels (same pixels, same jitter). The haze between the eye
//                       and the pane is not in here: DistantLightsPass takes the haze over
//                       the whole reflected path (eye -> pane -> light) from the mirrored
//                       camera, and that path starts at the eye.
//   fwr_mirror_resolve  the same, un-jittered and averaged over frames (reprojected with
//                       the pane's own position, clamped to this frame's neighbourhood).
//                       The mirrored lights are drawn after the temporal resolve at output
//                       resolution with no jitter, so they need a mask that sits still:
//                       read raw, a pane edge would move by up to a pixel every frame and
//                       the lights along it would flicker.

#include "ForwardShading.h"
#include "PlanarMirrors.h"

// Keep in sync with ForwardReflectionsPass.swift (MirrorMaskParams).
struct MirrorMaskParams {
    float maxRoughness;    // rougher glass is not a mirror (keeps the panorama)
    float historyWeight;   // smallest weight of a new frame
    uint historyValid;
    uint pad;
    uint4 previousSlot;    // last frame's slot id - 1 -> this frame's slot id (0: that plane is gone)
};

kernel void fwr_mirror_raw(texture2d<float> front [[texture(0)]],
                           depth2d<float, access::read> frontDepth [[texture(1)]],
                           texture2d<float> reflAccum [[texture(2)]],
                           texture2d<float> reflGuide [[texture(3)]],
                           texture2d<float, access::write> outRaw [[texture(4)]],
                           constant MirrorMaskParams& p [[buffer(NFBufferIndexPass)]],
                           constant NFMirrorPlanes& mirrors [[buffer(NFBufferIndexPass + 1)]],
                           constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    float4 f = front.read(gid);
    if (f.w <= 0.0f || f.z > p.maxRoughness) { outRaw.write(float4(0.0f), gid); return; }
    float2 pixel = float2(gid) + 0.5f;
    float2 uv = pixel * frame.invRenderSize;
    float depth = frontDepth.read(gid);
    float3 P = nf_world_position(uv, depth, frame);
    float lin = nf_linear_depth(depth, frame);
    uint id = nf_mirror_plane_id(mirrors, P, nf_oct_decode(f.xy), lin);
    if (id == 0u) { outRaw.write(float4(0.0f), gid); return; }

    // The share of the reflection that left the local scene, as Transparent.metal weights the panorama.
    float4 t = fw_front_reflection(reflAccum, reflGuide, pixel, lin, frame.invRenderSize, fw_reflection_valid(reflAccum, frame));
    float escaped = t.w >= 0.0f ? fw_front_miss_fraction(t.w) : 1.0f;
    outRaw.write(float4(f.w * escaped, float(id), 0.0f, 0.0f), gid);
}

// Value of a gathered quad where the id matches, else 0.
static float4 fwr_same_plane(float4 values, float4 ids, uint id) {
    return select(float4(0.0f), values, uint4(ids + 0.5f) == id);
}

kernel void fwr_mirror_resolve(texture2d<float> raw [[texture(0)]],
                               depth2d<float, access::read> frontDepth [[texture(1)]],
                               texture2d<float> history [[texture(2)]],
                               texture2d<float, access::write> outMask [[texture(3)]],
                               constant MirrorMaskParams& p [[buffer(NFBufferIndexPass)]],
                               constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                               uint2 gid [[thread_position_in_grid]]) {
    int2 size = int2(frame.renderSize);   // valid region of the render-size textures
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) return;
    float2 inv = frame.invRenderCapacity;
    // A raw sample at pixel i shows the scene at i + 0.5 - jitter: this pixel's centre is at
    // raw position c + 0.5 + jitter. Bilinear over the four raw samples around it, keeping the
    // plane with the most weight (two planes rarely meet without a mullion between them).
    float2 t = float2(gid) + frame.jitterPixels;          // = position - 0.5 in raw texels
    int2 base = int2(floor(t));
    float2 f = t - float2(base);
    // A gather at the corner between texels base and base + 1 returns, in order, the texels
    // (base.x, base.y + 1), (base.x + 1, base.y + 1), (base.x + 1, base.y), (base.x, base.y).
    // Past the last valid column (row) the texel is the last valid one, as clamp-to-edge
    // would give: gather one texel further in and repeat its x1 column (y1 row).
    int2 cornerTexel = min(base + 1, size - 1);
    bool2 shifted = cornerTexel < base + 1;
    float2 corner = float2(cornerTexel) * inv;
    float4 values = raw.gather(nf_point_clamp, corner, int2(0), component::x);
    float4 idf = raw.gather(nf_point_clamp, corner, int2(0), component::y);
    if (shifted.x) { values.xw = values.yz; idf.xw = idf.yz; }
    if (shifted.y) { values.zw = values.yx; idf.zw = idf.yx; }
    uint4 ids = uint4(idf + 0.5f);
    // No mirror in any of the four: the mask is 0 whatever the history says.
    if (all(ids == 0u)) { outMask.write(float4(0.0f), gid); return; }
    float4 weights = float4((1.0f - f.x) * f.y, f.x * f.y, f.x * (1.0f - f.y), (1.0f - f.x) * (1.0f - f.y));
    uint id = 0u;
    float best = 0.0f;
    for (uint i = 0; i < 4; ++i) {
        if (ids[i] == 0u) continue;
        float w = dot(select(float4(0.0f), weights * max(values, 1e-4f), ids == ids[i]), float4(1.0f));
        if (w > best) { best = w; id = ids[i]; }
    }
    float cur = dot(fwr_same_plane(values, idf, id), weights);

    // The range of this frame's samples of the same plane in the 4x4 around (for clamping the
    // history): four gathers at the corners base, base + (2, 0), base + (0, 2), base + (2, 2).
    float lo = cur, hi = cur;
    for (int k = 0; k < 4; ++k) {
        // Moving a corner inward at the far edges keeps the same set of texels (the ones a
        // clamp-to-edge read would give), so min and max are unchanged.
        float2 c = float2(min(base + int2((k & 1) * 2, (k >> 1) * 2), size - 1)) * inv;
        float4 v = fwr_same_plane(raw.gather(nf_point_clamp, c, int2(0), component::x),
                                  raw.gather(nf_point_clamp, c, int2(0), component::y), id);
        lo = min(lo, min(min(v.x, v.y), min(v.z, v.w)));
        hi = max(hi, max(max(v.x, v.y), max(v.z, v.w)));
    }

    float result = cur;
    if (p.historyValid != 0u) {
        // Reproject with the surface seen at the nearest raw sample (the pane, or what is behind it).
        int2 q = clamp(int2(round(t)), int2(0), size - 1);
        float depth = frontDepth.read(uint2(q));
        if (depth > 0.0f) {
            float3 P = nf_world_position((float2(q) + 0.5f) * frame.invRenderSize, depth, frame);
            float4 pc = frame.prevViewProjNoJitter * float4(P, 1.0f);
            float2 prevUV = nf_ndc_to_uv(pc.xy / pc.w);
            if (pc.w > 0.0f && all(prevUV >= 0.0f) && all(prevUV <= 1.0f)) {
                // The history covers last frame's render region.
                float2 huv = nf_prev_render_uv(prevUV, frame);
                float histValue = history.sample(nf_linear_clamp, huv, level(0)).r;
                uint histSlot = uint(history.sample(nf_point_clamp, huv, level(0)).g + 0.5f);
                // Ids are per-frame slots (1..4): map last frame's slot to this frame's.
                uint histID = histSlot == 0u ? 0u : p.previousSlot[min(histSlot, 4u) - 1u];
                if (histID == id || histID == 0u) {
                    result = mix(clamp(histValue, lo, hi), cur, p.historyWeight);
                }
            }
        }
    }
    if (result < 1e-5f) { outMask.write(float4(0.0f), gid); return; }
    outMask.write(float4(result, float(id), 0.0f, 0.0f), gid);
}
