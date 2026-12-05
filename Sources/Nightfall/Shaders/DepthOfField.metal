// DepthOfField.metal — DepthOfFieldPass. Presentation stage.
//
// Physically based depth of field, gathered at half resolution:
//   0. dof_stable_coc: a stable circle of confusion at output resolution. The depth
//      is render-size and jittered, and this runs after the temporal resolve:
//      read straight at output pixels, a silhouette's CoC moved by up to half a
//      render pixel on the jitter cycle and the matte flickered. So, like
//      taa_resolve: the 3×3 render samples around the output pixel centre with
//      the jitter removed, weighted by their true distance to it, accumulated
//      into a small CoC history (reprojected with the dilated velocity and
//      clamped to the neighbourhood's CoC range, so nothing ghosts and a focus
//      change is immediate where the neighbourhood agrees).
//   1. dof_prefilter: half-res colour, plus the signed circle-of-confusion
//      radius in alpha (half-res pixels; far = positive, near = negative; the
//      nearest of the four stable CoCs). The colour gets a mip chain
//      afterwards (blit).
//   2. dof_tiles: per 16×16 tile, the largest near and far radius.
//   3. dof_gather: samples an aperture-shaped kernel (polygon from the blade
//      count, rotation and roundness; generated on the CPU), with separate
//      near and far fields:
//        - far: a sample only counts if its own blur disc reaches this
//          pixel, and its radius is capped at this pixel's radius, so a
//          sharp object never smears onto the blurred background behind it;
//        - near: blurred foreground spreads over everything behind it (this
//          is what a real lens does), with an alpha for the composite.
//      Lamps become clean discs: each sample reads a mip whose footprint
//      matches the sample spacing (energy-correct "scatter as gather"), and
//      samples near the rim of their own disc weigh a little more, which
//      gives the slightly brighter edge real bokeh has. Towards the frame
//      corners the disc is squashed towards the centre (cat's eye).
//   4. dof_composite: full resolution, sharp → far blur by the pixel's own
//      (stable) CoC, then the near field over it. Writes postColor.
//
// Inputs:  resolved (output size), linearDepthPyramid mip 0 and velocity
//          (render size), dof.cocHistory (output size, last frame's CoC)
// Outputs: postColor, dof.coc (this frame's stable CoC, next frame's history)

#include "ColorScience.h"

struct DoFParams {
    float4 coc;      // x = CoC scale (half-res px of radius), y = focus distance (m), z = max radius (half-res px), w = 0
    float4 shape;    // x = rim boost, y = cat's eye strength, z = aspect (w/h), w = tile reach (tiles each side)
    float4 temporal; // x = 1 when the CoC history is valid, y = history blend (current weight) for still pixels, zw = 0
};

constant int2 kDoFNeighbours[9] = {
    int2(-1, -1), int2(0, -1), int2(1, -1),
    int2(-1,  0), int2(0,  0), int2(1,  0),
    int2(-1,  1), int2(0,  1), int2(1,  1),
};

constant uint kDoFTile = 16;

static inline float dof_coc(float linearDepth, constant DoFParams& p) {
    float d = max(linearDepth, 1e-3f);
    return clamp(p.coc.x * (1.0f - p.coc.y / d), -p.coc.z, p.coc.z);
}

// Stable CoC at output resolution (step 0 above).
kernel void dof_stable_coc(texture2d<float> linearDepth [[texture(0)]],
                    texture2d<float> velocity [[texture(1)]],
                    texture2d<float> history [[texture(2)]],
                    texture2d<float, access::write> cocOut [[texture(3)]],
                    constant DoFParams& p [[buffer(NFBufferIndexPass)]],
                    constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                    uint2 gid [[thread_position_in_grid]]) {
    float2 outputSize = float2(cocOut.get_width(), cocOut.get_height());
    if (gid.x >= cocOut.get_width() || gid.y >= cocOut.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / outputSize;
    float2 renderSize = frame.renderSize;
    float2 jitter = frame.jitterPixels;
    // Output pixel centre in render pixels; a render sample at pixel i shows the scene at i + 0.5 - jitter.
    float2 xr = uv * renderSize;
    int2 i0 = int2(floor(xr + jitter));
    int2 maxPixel = int2(renderSize) - 1;
    float outPerRender = outputSize.x / renderSize.x;
    float sum = 0.0f, wsum = 0.0f, cmin = 1e9f, cmax = -1e9f, closest = 1e30f;
    int2 closestPixel = clamp(i0, int2(0), maxPixel);
    for (int k = 0; k < 9; ++k) {
        int2 ip = clamp(i0 + kDoFNeighbours[k], int2(0), maxPixel);
        float z = linearDepth.read(uint2(ip)).r;
        float c = dof_coc(z, p);
        float2 d = ((float2(ip) + 0.5f - jitter) - xr) * outPerRender;
        float w = exp(-2.29f * dot(d, d));   // the same reconstruction weight as taa_resolve
        sum += c * w;
        wsum += w;
        cmin = min(cmin, c);
        cmax = max(cmax, c);
        if (z < closest) { closest = z; closestPixel = ip; }
    }
    float current = sum / max(wsum, 1e-6f);
    float result = current;
    if (p.temporal.x > 0.5f) {
        float2 v = velocity.read(uint2(closestPixel)).xy;   // dilated: the nearest surface's motion
        float2 prevUV = uv - v;
        if (all(prevUV >= 0.0f) && all(prevUV <= 1.0f)) {
            float h = nf_sanitize_range(history.sample(nf_linear_clamp, prevUV, level(0)).r, cmin, cmax, current);
            float motion = length(v * outputSize);
            float alpha = mix(p.temporal.y, 0.5f, saturate(motion * 0.5f));
            result = mix(h, current, alpha);
        }
    }
    cocOut.write(float4(result, 0.0f, 0.0f, 0.0f), gid);
}

kernel void dof_prefilter(texture2d<float> resolved [[texture(0)]],
                          texture2d<float> cocTex [[texture(1)]],
                          texture2d<float, access::write> halfTex [[texture(2)]],
                          constant DoFParams& p [[buffer(NFBufferIndexPass)]],
                          constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= halfTex.get_width() || gid.y >= halfTex.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(halfTex.get_width(), halfTex.get_height());
    // One bilinear tap at the corner of the 2×2 block = its box average (keeps lamp energy).
    float3 c = nf_sanitize(resolved.sample(nf_linear_clamp, uv, level(0)).rgb);
    // Nearest (most negative) CoC of the footprint, so thin foreground edges keep their near CoC.
    float4 q = cocTex.gather(nf_point_clamp, uv);
    float coc = min(min(q.x, q.y), min(q.z, q.w));
    halfTex.write(float4(c, coc), gid);
}

// One 8×8 threadgroup per 16×16 tile: each thread takes a 2×2 block, then the group reduces.
kernel void dof_tiles(texture2d<float> halfTex [[texture(0)]],
                      texture2d<float, access::write> tiles [[texture(1)]],
                      uint2 gid [[thread_position_in_grid]],
                      uint2 lid [[thread_position_in_threadgroup]],
                      uint2 group [[threadgroup_position_in_grid]]) {
    threadgroup float2 shared[64];
    uint2 size = uint2(halfTex.get_width(), halfTex.get_height());
    float nearMax = 0.0f, farMax = 0.0f;
    for (uint k = 0; k < 4; ++k) {
        uint2 q = min(gid * 2u + uint2(k & 1u, k >> 1u), size - 1);
        float coc = halfTex.read(q).a;
        nearMax = max(nearMax, -coc);
        farMax = max(farMax, coc);
    }
    uint index = lid.y * 8u + lid.x;
    shared[index] = float2(nearMax, farMax);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (index != 0u) return;
    float2 m = 0.0f;
    for (uint k = 0; k < 64u; ++k) m = max(m, shared[k]);
    if (group.x < tiles.get_width() && group.y < tiles.get_height()) tiles.write(float4(m, 0.0f, 0.0f), group);
}

// How much of a sample whose blur disc has radius `radius` lands at distance `r` (1-pixel soft edge).
static inline float dof_cover(float radius, float r) { return radius < 0.5f ? 0.0f : saturate(radius - r + 0.5f); }

// The gather kernel for a blur of radius R (half-res px). The kernel buffer holds the 1-, 2-, 3- and
// 4-ring kernels back to back (7, 19, 37, 61 samples); rings are kept ~4 half-res px apart. The mip
// matches the area each sample stands for (πR²/N): a small lamp is caught by about one sample
// wherever it sits, so it becomes a solid disc. (Coarser mips show their texel grid.)
struct DoFKernel { int first; int count; float lod; };

static inline DoFKernel dof_kernel(float R) {
    int rings = clamp(int(ceil(R / 4.5f)), 1, 4);
    DoFKernel k;
    k.count = 3 * rings * (rings + 1) + 1;
    k.first = rings == 1 ? 0 : (rings == 2 ? 7 : (rings == 3 ? 26 : 63));
    k.lod = clamp(0.5f * log2(3.14159f * R * R / float(k.count)), 0.0f, 4.0f);
    return k;
}

kernel void dof_gather(texture2d<float> halfTex [[texture(0)]],
                       texture2d<float> tiles [[texture(1)]],
                       texture2d<float, access::write> farOut [[texture(2)]],
                       texture2d<float, access::write> nearOut [[texture(3)]],
                       constant DoFParams& p [[buffer(NFBufferIndexPass)]],
                       constant float2* kernelOffsets [[buffer(NFBufferIndexPass + 1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    uint2 size = uint2(halfTex.get_width(), halfTex.get_height());
    if (gid.x >= size.x || gid.y >= size.y) return;
    float4 centre = halfTex.read(gid);
    float centreCoc = centre.a;

    // Largest near radius that can reach this pixel (tile max, dilated by the tile reach).
    int2 tile = int2(gid / kDoFTile);
    int2 tileMax = int2(tiles.get_width(), tiles.get_height()) - 1;
    int reach = int(p.shape.w);
    float nearReach = 0.0f;
    for (int y = -reach; y <= reach; ++y)
        for (int x = -reach; x <= reach; ++x)
            nearReach = max(nearReach, tiles.read(uint2(clamp(tile + int2(x, y), int2(0), tileMax))).r);
    float farRadius = max(centreCoc, 0.0f);
    if (max(nearReach, farRadius) < 0.5f) {
        farOut.write(float4(centre.rgb, 0.0f), gid);
        nearOut.write(float4(0.0f), gid);
        return;
    }

    float2 texel = 1.0f / float2(size);
    float2 uv = (float2(gid) + 0.5f) * texel;
    // Cat's eye: towards the corners the disc is squashed along the direction to the image centre
    // (optical vignetting). A continuous squash, not sample rejection, so neighbouring pixels agree.
    float2 fromCentre = (uv - 0.5f) * float2(p.shape.z, 1.0f);
    float edge = length(fromCentre) / length(float2(0.5f * p.shape.z, 0.5f));
    float2 radial = length(fromCentre) > 1e-4f ? normalize(fromCentre) : float2(1.0f, 0.0f);
    float squash = p.shape.y * edge * edge;

    // Far field: sized by this pixel's own radius. (Sized by the near reach as well, a slightly
    // blurred background pixel next to a strongly blurred foreground got only its centre tap, read
    // at the near field's coarse mip, which mixes in the foreground; it switched at tile boundaries.)
    float3 farC = centre.rgb;
    if (farRadius >= 0.5f) {
        DoFKernel k = dof_kernel(farRadius);
        float3 farSum = 0.0f;
        float farW = 0.0f;
        for (int i = 0; i < k.count; ++i) {
            float2 o = kernelOffsets[k.first + i];
            o -= radial * (dot(o, radial) * squash);
            float r = length(o) * farRadius;
            float2 suv = uv + o * farRadius * texel;
            float sCoc = halfTex.sample(nf_point_clamp, suv, level(0)).a;
            // Capped at this pixel's radius, so sharp things in front do not smear backwards.
            float farR = min(max(sCoc, 0.0f), farRadius);
            float wf = dof_cover(farR, r);
            // Rim: samples near the edge of their own disc count a bit more (bright bokeh edges).
            float rimF = 1.0f + p.shape.x * smoothstep(0.65f, 1.0f, r / max(farR, 1e-3f));
            farSum += halfTex.sample(nf_linear_clamp, suv, level(k.lod)).rgb * (wf * rimF);
            farW += wf * rimF;
        }
        if (farW > 1e-4f) farC = farSum / farW;
    }

    // Near field: sized by the largest near radius that can reach this pixel. Foreground spreads
    // over anything behind it.
    float3 nearC = centre.rgb;
    float nearA = 0.0f;
    if (nearReach >= 0.5f) {
        DoFKernel k = dof_kernel(nearReach);
        float3 nearSum = 0.0f;
        float nearW = 0.0f, nearHits = 0.0f;
        for (int i = 0; i < k.count; ++i) {
            float2 o = kernelOffsets[k.first + i];
            o -= radial * (dot(o, radial) * squash);
            float r = length(o) * nearReach;
            float2 suv = uv + o * nearReach * texel;
            float sCoc = halfTex.sample(nf_point_clamp, suv, level(0)).a;
            float nearR = max(-sCoc, 0.0f);
            float wn = dof_cover(nearR, r);
            float rimN = 1.0f + p.shape.x * smoothstep(0.65f, 1.0f, r / max(nearR, 1e-3f));
            nearSum += halfTex.sample(nf_linear_clamp, suv, level(k.lod)).rgb * (wn * rimN);
            nearW += wn * rimN;
            nearHits += wn;
        }
        if (nearW > 1e-4f) nearC = nearSum / nearW;
        // Near alpha: the fraction of the kernel covered by foreground (twice it, so a solid foreground is opaque).
        nearA = saturate(2.0f * nearHits / float(k.count));
    }
    farOut.write(float4(nf_sanitize(farC), farRadius), gid);
    nearOut.write(float4(nf_sanitize(nearC), nearA), gid);
}

kernel void dof_composite(texture2d<float> resolved [[texture(0)]],
                          texture2d<float> cocTex [[texture(1)]],
                          texture2d<float> farTex [[texture(2)]],
                          texture2d<float> nearTex [[texture(3)]],
                          texture2d<float, access::write> postColor [[texture(4)]],
                          constant DoFParams& p [[buffer(NFBufferIndexPass)]],
                          constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= postColor.get_width() || gid.y >= postColor.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(postColor.get_width(), postColor.get_height());
    float3 c = nf_sanitize(resolved.read(gid).rgb);
    float coc = cocTex.read(gid).r;
    // Far blur fades in over the first full-res pixel of radius (0.5 half-res px).
    float farAmount = smoothstep(0.15f, 0.6f, coc);
    // Four bilinear taps (a small tent over ~2 half-res px) hide the gather's sampling pattern.
    float2 t = 0.75f / float2(farTex.get_width(), farTex.get_height());
    float3 farC = 0.0f;
    float4 nearC = 0.0f;
    for (int k = 0; k < 4; ++k) {
        float2 o = float2((k & 1) ? t.x : -t.x, (k & 2) ? t.y : -t.y);
        farC += farTex.sample(nf_linear_clamp, uv + o, level(0)).rgb;
        nearC += nearTex.sample(nf_linear_clamp, uv + o, level(0));
    }
    c = mix(c, farC * 0.25f, farAmount);
    nearC *= 0.25f;
    c = mix(c, nearC.rgb, nearC.a);
    postColor.write(float4(c, 1.0f), gid);
}
