// LightCluster.metal — LightClusterPass. Stage 2 of the article: lights are
// assigned to 3D view-space clusters so the work per pixel stays bounded at
// night, when hundreds of small lights are on.
//
// 1. light_cluster_prepare (one thread per light): moves each light into view
//    space as an oriented box (its emitting shape) plus a range, and finds the
//    screen tiles and depth slices its influence can reach.
// 2. light_cluster_assign (one SIMD group of 32 threads per cluster): tests
//    32 lights at a time against the cluster's view-space box, compacts the
//    hits in light-index order, and appends the list to lightClusterIndices
//    with one atomic add. When more than NF_MAX_LIGHTS_PER_CLUSTER lights
//    touch a cluster, it keeps the brightest ones at the cluster centre.
// 3. light_cluster_debug: the `clusters` heat map.
//
// Shape tests (light frame: X right, Y up, Z forward = emission direction):
//   all shapes   distance from the cluster box to the shape's box <= range
//                (rect: w x h x 0, disk/spot: 2r x 2r x 0, tube: capsule's
//                box, sphere: its cube). The cluster box is moved into the
//                light frame as a (larger) box, so the test stays conservative.
//   one-sided    rect/disk/spot: the cluster must reach the lit side
//   spot         the cluster's bounding sphere must touch the cone, whose apex
//                sits behind the disk so the whole disk is inside it (spots
//                wider than about 88.85 degrees: one-sided test only)
//
// Inputs:  scene area lights, frame matrices
// Outputs: lightClusterGrid, lightClusterIndices (layout in Clusters.h)

#include "Clusters.h"

// One light, prepared in view space. Mirrors ClusterLightGPU in LightClusterPass.swift.
struct NFClusterLight {
    float4 center;      // xyz view-space centre of the shape, w = range (m)
    float4 axisX;       // xyz view-space right, w = half extent of the shape along it
    float4 axisY;       // up
    float4 axisZ;       // forward (emission), w = half extent along it
    float4 cone;        // spot: xyz view-space cone apex, w = cos(outer angle); otherwise w = -2
    float4 extra;       // x = sin(outer angle), y = cone length from the apex (m), z = importance scale, w = 0
    uint4 bounds;       // x = tile x min | max << 8 | y min << 16 | y max << 24, y = slice min, z = slice max, w = flags
};

enum NFClusterLightFlags {
    NFClusterLightVisible  = 1u << 0,
    NFClusterLightOneSided = 1u << 1,
    NFClusterLightSpot     = 1u << 2,
};

struct NFClusterParams {
    uint lightCount;
    uint _pad0;
    uint _pad1;
    uint _pad2;
};

inline uint nf_cluster_tile_x(float ndcX) { return uint(clamp((ndcX * 0.5f + 0.5f) * float(NF_CLUSTER_X), 0.0f, float(NF_CLUSTER_X - 1))); }
inline uint nf_cluster_tile_y(float ndcY) { return uint(clamp((0.5f - ndcY * 0.5f) * float(NF_CLUSTER_Y), 0.0f, float(NF_CLUSTER_Y - 1))); }

kernel void light_cluster_prepare(constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                  constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                  device NFClusterLight* out [[buffer(NFBufferIndexPass)]],
                                  constant NFClusterParams& params [[buffer(NFBufferIndexPass + 1)]],
                                  uint id [[thread_position_in_grid]]) {
    if (id >= params.lightCount) return;
    NFAreaLight light = scene.areaLights[id];
    float3x3 view3 = float3x3(frame.view[0].xyz, frame.view[1].xyz, frame.view[2].xyz);
    NFClusterLight c;
    float3 center = (frame.view * float4(light.position.xyz, 1.0f)).xyz;
    float range = max(light.position.w, 0.0f);
    float3 X = view3 * light.right.xyz, Y = view3 * light.up.xyz, Z = view3 * light.forward.xyz;
    float3 h;
    uint flags = 0u;
    bool twoSided = (light.flags & NFLightFlagTwoSided) != 0u;
    float area;
    switch (light.shape) {
        case NFLightShapeRect:
            h = float3(light.right.w, light.up.w, 0.0f);
            area = 4.0f * light.right.w * light.up.w;
            if (!twoSided) flags |= NFClusterLightOneSided;
            break;
        case NFLightShapeDisk:
            h = float3(light.right.w, light.right.w, 0.0f);
            area = NF_PI * light.right.w * light.right.w;
            if (!twoSided) flags |= NFClusterLightOneSided;
            break;
        case NFLightShapeSpot:
            h = float3(light.right.w, light.right.w, 0.0f);
            area = NF_PI * light.right.w * light.right.w;
            flags |= NFClusterLightOneSided;
            // The cone test needs cos(outer) in [0.02, 0.9999]; a spot wider
            // than about 88.85 degrees is culled as a one-sided disk (the
            // clamped cone would be narrower than the light).
            if (light.forward.w >= 0.02f) flags |= NFClusterLightSpot;
            break;
        case NFLightShapeTube:
            h = float3(light.right.w + light.up.w, light.up.w, light.up.w);
            area = 4.0f * light.up.w * light.right.w + NF_PI * light.up.w * light.up.w;
            break;
        default:
            h = float3(light.right.w);
            area = NF_PI * light.right.w * light.right.w;
            break;
    }
    c.center = float4(center, range);
    c.axisX = float4(X, h.x);
    c.axisY = float4(Y, h.y);
    c.axisZ = float4(Z, h.z);
    c.cone = float4(0.0f, 0.0f, 0.0f, -2.0f);
    c.extra = float4(0.0f, 0.0f, nf_luminance(light.luminance.rgb) * area, 0.0f);
    if ((flags & NFClusterLightSpot) != 0u) {
        float cosO = clamp(light.forward.w, 0.02f, 0.9999f);
        float sinO = sqrt(1.0f - cosO * cosO);
        float back = light.right.w * cosO / sinO;            // apex distance behind the disk
        c.cone = float4(center - Z * back, cosO);
        c.extra.x = sinO;
        c.extra.y = back + range + light.right.w;
    }

    // Screen tiles and slices reachable by the bounding sphere of the influence.
    float radius = length(h) + range;
    float zNear = -center.z - radius, zFar = -center.z + radius;
    uint tiles = 0u, sliceMin = 0u, sliceMax = 0u;
    bool visible = zFar > NF_CLUSTER_NEAR && radius > 0.0f && max3(light.luminance.r, light.luminance.g, light.luminance.b) > 0.0f;
    if (visible) {
        sliceMin = nf_cluster_slice(max(zNear, NF_CLUSTER_NEAR));
        sliceMax = nf_cluster_slice(min(zFar, NF_CLUSTER_LAST_SLICE_FAR));
        uint x0 = 0u, x1 = NF_CLUSTER_X - 1, y0 = 0u, y1 = NF_CLUSTER_Y - 1;
        if (zNear > NF_CLUSTER_NEAR) {
            float sx = 1.0f / (frame.tanHalfFovY * frame.aspect), sy = 1.0f / frame.tanHalfFovY;
            float xa = min((center.x - radius) / zNear, (center.x - radius) / zFar) * sx;
            float xb = max((center.x + radius) / zNear, (center.x + radius) / zFar) * sx;
            float ya = min((center.y - radius) / zNear, (center.y - radius) / zFar) * sy;
            float yb = max((center.y + radius) / zNear, (center.y + radius) / zFar) * sy;
            if (xa > 1.0f || xb < -1.0f || ya > 1.0f || yb < -1.0f) visible = false;
            x0 = nf_cluster_tile_x(xa); x1 = nf_cluster_tile_x(xb);
            y0 = nf_cluster_tile_y(yb); y1 = nf_cluster_tile_y(ya);
        }
        tiles = x0 | (x1 << 8) | (y0 << 16) | (y1 << 24);
    }
    if (visible) flags |= NFClusterLightVisible;
    c.bounds = uint4(tiles, sliceMin, sliceMax, flags);
    out[id] = c;
}

// Conservative test of a prepared light against a cluster's view-space box.
inline bool nf_cluster_light_test(NFClusterLight l, float3 boxCenter, float3 boxExtent) {
    float3 d = boxCenter - l.center.xyz;
    float3 cl = float3(dot(d, l.axisX.xyz), dot(d, l.axisY.xyz), dot(d, l.axisZ.xyz));
    float3 el = float3(dot(boxExtent, abs(l.axisX.xyz)), dot(boxExtent, abs(l.axisY.xyz)), dot(boxExtent, abs(l.axisZ.xyz)));
    float3 h = float3(l.axisX.w, l.axisY.w, l.axisZ.w);
    float3 gap = max(abs(cl) - el - h, 0.0f);
    float range = l.center.w;
    if (dot(gap, gap) > range * range) return false;
    if ((l.bounds.w & NFClusterLightOneSided) != 0u && cl.z + el.z < 0.0f) return false;
    if ((l.bounds.w & NFClusterLightSpot) != 0u) {
        float rs = length(boxExtent);
        float3 v = boxCenter - l.cone.xyz;
        float v1 = dot(v, l.axisZ.xyz);
        float perp = sqrt(max(dot(v, v) - v1 * v1, 0.0f));
        float distClosest = l.cone.w * perp - v1 * l.extra.x;
        if (distClosest > rs || v1 > rs + l.extra.y || v1 < -rs) return false;
    }
    return true;
}

// Estimated illuminance from the light at the cluster centre (overflow ranking).
inline float nf_cluster_light_importance(NFClusterLight l, float3 boxCenter) {
    float3 d = boxCenter - l.center.xyz;
    float3 cl = float3(dot(d, l.axisX.xyz), dot(d, l.axisY.xyz), dot(d, l.axisZ.xyz));
    float3 h = float3(l.axisX.w, l.axisY.w, l.axisZ.w);
    float3 gap = max(abs(cl) - h, 0.0f);
    float dist = length(gap);
    float x = dist / max(l.center.w, 1e-3f);
    float w = saturate(1.0f - x * x * x * x);
    float ext2 = max(dot(h, h), 1e-4f);
    return l.extra.z * w * w / max(dot(d, d), ext2);
}

inline uint nf_importance_bin(float importance) {
    // Half-stop bins from 2^-24 to 2^8.
    return uint(clamp(log2(max(importance, 1e-30f)) * 2.0f + 48.0f, 0.0f, 63.0f));
}

// LightClusterPass checks at init that the pipeline's SIMD group width is 32
// (the lane strides below) and dispatches NF_CLUSTERS_PER_GROUP x 32 threads.
#define NF_CLUSTERS_PER_GROUP 4u

kernel void light_cluster_assign(constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                 device const NFClusterLight* lights [[buffer(NFBufferIndexPass)]],
                                 constant NFClusterParams& params [[buffer(NFBufferIndexPass + 1)]],
                                 device NFClusterEntry* grid [[buffer(NFBufferIndexPass + 2)]],
                                 device uint* indices [[buffer(NFBufferIndexPass + 3)]],
                                 device atomic_uint* counter [[buffer(NFBufferIndexPass + 4)]],
                                 device uint* candidates [[buffer(NFBufferIndexPass + 5)]],
                                 uint group [[threadgroup_position_in_grid]],
                                 uint sg [[simdgroup_index_in_threadgroup]],
                                 uint lane [[thread_index_in_simdgroup]]) {
    threadgroup uint lists[NF_CLUSTERS_PER_GROUP][NF_MAX_LIGHTS_PER_CLUSTER];
    threadgroup atomic_uint histogram[NF_CLUSTERS_PER_GROUP][64];
    uint cluster = group * NF_CLUSTERS_PER_GROUP + sg;
    if (cluster >= NF_CLUSTER_COUNT) return;
    uint3 cc = nf_cluster_coords(cluster);
    float3 lo, hi;
    nf_cluster_view_bounds(cc, frame.tanHalfFovY, frame.aspect, lo, hi);
    float3 boxCenter = 0.5f * (lo + hi), boxExtent = 0.5f * (hi - lo);
    threadgroup uint* list = lists[sg];

    uint total = 0u;
    for (uint base = 0u; base < params.lightCount; base += 32u) {
        uint li = base + lane;
        bool hit = false;
        if (li < params.lightCount) {
            NFClusterLight l = lights[li];
            uint b = l.bounds.x;
            hit = (l.bounds.w & NFClusterLightVisible) != 0u &&
                  cc.x >= (b & 0xFFu) && cc.x <= ((b >> 8) & 0xFFu) &&
                  cc.y >= ((b >> 16) & 0xFFu) && cc.y <= (b >> 24) &&
                  cc.z >= l.bounds.y && cc.z <= l.bounds.z &&
                  nf_cluster_light_test(l, boxCenter, boxExtent);
        }
        uint pos = total + simd_prefix_exclusive_sum(hit ? 1u : 0u);
        if (hit && pos < NF_MAX_LIGHTS_PER_CLUSTER) list[pos] = li;
        total += simd_sum(hit ? 1u : 0u);
    }

    if (total > NF_MAX_LIGHTS_PER_CLUSTER) {
        // Overflow: keep the lights with the highest importance. Histogram of
        // importance bins, find the bin where the top 128 end, then admit
        // everything above it and the first lights (by index) of that bin.
        threadgroup atomic_uint* hist = histogram[sg];
        atomic_store_explicit(&hist[lane], 0u, memory_order_relaxed);
        atomic_store_explicit(&hist[lane + 32u], 0u, memory_order_relaxed);
        simdgroup_barrier(mem_flags::mem_threadgroup);
        for (uint base = 0u; base < params.lightCount; base += 32u) {
            uint li = base + lane;
            if (li >= params.lightCount) continue;
            NFClusterLight l = lights[li];
            uint b = l.bounds.x;
            bool hit = (l.bounds.w & NFClusterLightVisible) != 0u &&
                       cc.x >= (b & 0xFFu) && cc.x <= ((b >> 8) & 0xFFu) &&
                       cc.y >= ((b >> 16) & 0xFFu) && cc.y <= (b >> 24) &&
                       cc.z >= l.bounds.y && cc.z <= l.bounds.z &&
                       nf_cluster_light_test(l, boxCenter, boxExtent);
            if (hit) atomic_fetch_add_explicit(&hist[nf_importance_bin(nf_cluster_light_importance(l, boxCenter))], 1u, memory_order_relaxed);
        }
        simdgroup_barrier(mem_flags::mem_threadgroup);
        uint threshold = 0u, quota = 0u, above = 0u;
        for (int bin = 63; bin >= 0; --bin) {
            uint n = atomic_load_explicit(&hist[bin], memory_order_relaxed);
            if (above + n >= NF_MAX_LIGHTS_PER_CLUSTER) {
                threshold = uint(bin);
                quota = NF_MAX_LIGHTS_PER_CLUSTER - above;
                break;
            }
            above += n;
        }
        uint written = 0u, takenAtThreshold = 0u;
        for (uint base = 0u; base < params.lightCount; base += 32u) {
            uint li = base + lane;
            bool keep = false, atThreshold = false;
            if (li < params.lightCount) {
                NFClusterLight l = lights[li];
                uint b = l.bounds.x;
                bool hit = (l.bounds.w & NFClusterLightVisible) != 0u &&
                           cc.x >= (b & 0xFFu) && cc.x <= ((b >> 8) & 0xFFu) &&
                           cc.y >= ((b >> 16) & 0xFFu) && cc.y <= (b >> 24) &&
                           cc.z >= l.bounds.y && cc.z <= l.bounds.z &&
                           nf_cluster_light_test(l, boxCenter, boxExtent);
                if (hit) {
                    uint bin = nf_importance_bin(nf_cluster_light_importance(l, boxCenter));
                    keep = bin > threshold;
                    atThreshold = bin == threshold;
                }
            }
            uint rank = takenAtThreshold + simd_prefix_exclusive_sum(atThreshold ? 1u : 0u);
            keep = keep || (atThreshold && rank < quota);
            takenAtThreshold += simd_sum(atThreshold ? 1u : 0u);
            uint pos = written + simd_prefix_exclusive_sum(keep ? 1u : 0u);
            if (keep && pos < NF_MAX_LIGHTS_PER_CLUSTER) list[pos] = li;
            written += simd_sum(keep ? 1u : 0u);
        }
        simdgroup_barrier(mem_flags::mem_threadgroup);
    }

    uint stored = min(total, uint(NF_MAX_LIGHTS_PER_CLUSTER));
    uint offset = 0u;
    if (lane == 0u) offset = atomic_fetch_add_explicit(counter, stored, memory_order_relaxed);
    offset = simd_broadcast_first(offset);
    simdgroup_barrier(mem_flags::mem_threadgroup);
    for (uint i = lane; i < stored; i += 32u) indices[offset + i] = list[i];
    if (lane == 0u) {
        NFClusterEntry e;
        e.offset = offset;
        e.count = stored;
        grid[cluster] = e;
        candidates[cluster] = total;
    }
}

// Fallback when the pass is disabled: every cluster lists the first
// NF_MAX_LIGHTS_PER_CLUSTER lights (correct for small scenes, just slow).
kernel void light_cluster_all(device NFClusterEntry* grid [[buffer(NFBufferIndexPass)]],
                              device uint* indices [[buffer(NFBufferIndexPass + 1)]],
                              device uint* candidates [[buffer(NFBufferIndexPass + 2)]],
                              constant NFClusterParams& params [[buffer(NFBufferIndexPass + 3)]],
                              uint cluster [[thread_position_in_grid]]) {
    if (cluster >= NF_CLUSTER_COUNT) return;
    uint count = min(params.lightCount, uint(NF_MAX_LIGHTS_PER_CLUSTER));
    uint offset = cluster * NF_MAX_LIGHTS_PER_CLUSTER;
    NFClusterEntry e;
    e.offset = offset;
    e.count = count;
    grid[cluster] = e;
    candidates[cluster] = params.lightCount;
    for (uint i = 0; i < count; ++i) indices[offset + i] = i;
}

// Clusters debug view: lights in each pixel's cluster as a heat map (log
// scale, black = none, red = 128), lightly shaded by the surface normal so the
// scene stays readable. Clusters that overflowed get magenta stripes; thin
// lines show the tile grid.
kernel void light_cluster_debug(depth2d<float, access::read> depth [[texture(0)]],
                                texture2d<float, access::write> outDebug [[texture(1)]],
                                texture2d<float, access::read> gNormal [[texture(2)]],
                                device const NFClusterEntry* grid [[buffer(NFBufferIndexPass)]],
                                device const uint* candidates [[buffer(NFBufferIndexPass + 1)]],
                                constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outDebug.get_width() || gid.y >= outDebug.get_height()) return;
    float d = depth.read(gid);
    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float3 P = nf_world_position(uv, max(d, 1e-7f), frame);
    uint cluster = d > 0.0f ? nf_cluster_at_world(frame, P) : nf_cluster_for(uv, NF_CLUSTER_FAR);
    uint count = grid[cluster].count;
    float t = log2(1.0f + float(count)) / log2(1.0f + float(NF_MAX_LIGHTS_PER_CLUSTER));
    float3 c = saturate(float3(1.5f - abs(4.0f * t - 3.0f), 1.5f - abs(4.0f * t - 2.0f), 1.5f - abs(4.0f * t - 1.0f)));
    if (count == 0u) c = float3(0.02f);
    if (d > 0.0f) {
        float3 N = nf_oct_decode(gNormal.read(gid).xy);
        float3 V = normalize(frame.cameraPosition.xyz - P);
        c *= 0.55f + 0.45f * saturate(dot(N, V));
    } else {
        c *= 0.35f;
    }
    if (candidates[cluster] > NF_MAX_LIGHTS_PER_CLUSTER && ((gid.x + gid.y) / 6u) % 2u == 0u) c = float3(1.0f, 0.0f, 1.0f);
    float2 tile = uv * float2(NF_CLUSTER_X, NF_CLUSTER_Y);
    float2 edge = abs(fract(tile) - 0.5f) * 2.0f;
    float2 width = float2(NF_CLUSTER_X, NF_CLUSTER_Y) * frame.invRenderSize * 2.0f;
    if (any(edge > 1.0f - width)) c = mix(c, float3(1.0f), 0.25f);
    outDebug.write(float4(c, 1.0f), gid);
}
