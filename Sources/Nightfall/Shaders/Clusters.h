// Clusters.h — view-space light clusters (16 x 9 x 24).
// Owner: LightClusterPass. Read by DeferredLightingPass, VolumetricFogPass,
// TransparentPass and WaterPass. Changing the slicing here changes it for
// every reader (and for the Swift mirror in LightClusterPass.swift).
//
// ---------------------------------------------------------------------------
// HOW TO USE (any pass that shades a world position inside the camera view)
// ---------------------------------------------------------------------------
//
//   Swift: bind the two buffers produced by LightClusterPass, e.g.
//       enc.setBuffer(frame.buffer(.lightClusterGrid),    offset: 0, index: 2)
//       enc.setBuffer(frame.buffer(.lightClusterIndices), offset: 0, index: 3)
//   (or bind the single `lightingResources` argument buffer, see AreaLights.h,
//   which carries both pointers).
//
//   Metal:
//       #include "Clusters.h"
//       NF_FOR_EACH_CLUSTER_LIGHT(grid, indices, frame, worldPos, lightIndex) {
//           NFAreaLight light = scene.areaLights[lightIndex];
//           ... evaluate it, e.g. nf_eval_area_light(...) from AreaLights.h
//       }
//
//   `grid` is `device const NFClusterEntry*`, `indices` is `device const uint*`,
//   `frame` is `constant NFFrameUniforms&`, `worldPos` a float3, and
//   `lightIndex` is the name of a uint variable the macro declares. `break`
//   and `continue` work as in a normal loop.
//
//   Without the macro:
//       uint c = nf_cluster_at_world(frame, worldPos);   // or nf_cluster_for(uv, linearDepth)
//       NFClusterEntry e = grid[c];
//       for (uint i = 0; i < e.count; ++i) { uint lightIndex = indices[e.offset + i]; ... }
//
// What the lists guarantee: every area light whose influence volume (its
// emitting shape grown by its range, only the lit half-space for one-sided
// rect/disk/spot lights, only the cone for spots) touches the cluster is
// listed, in increasing light index order. Lights are culled against the
// cluster volume, not per position, so a listed light can still contribute 0
// at your position; the evaluation functions in AreaLights.h return 0 there.
//
// Positions outside the view frustum are clamped to the nearest edge cluster,
// where lights that only affect the outside may be missing. Positions beyond
// NF_CLUSTER_LAST_SLICE_FAR (8 km) see no local lights.
//
// Overflow: a cluster keeps at most NF_MAX_LIGHTS_PER_CLUSTER (128) lights.
// When more touch it, the builder keeps the 128 with the highest estimated
// illuminance at the cluster centre (ties broken by index), so what is lost is
// the dimmest far light, not an arbitrary one. The `clusters` debug view
// shows overflowing clusters with magenta stripes.
//
// Layout:
//   lightClusterGrid    NFClusterEntry[NF_CLUSTER_COUNT]   offset/count into the index list
//   lightClusterIndices uint[]  compact: each cluster's list is contiguous
//                       (allocated with an atomic counter, order between
//                       clusters is unspecified)
//   cluster index       (z * NF_CLUSTER_Y + y) * NF_CLUSTER_X + x
//   x, y                uniform tiles of the render target, y = 0 at the top
//   z                   slice 0 covers [NF_CLUSTER_NEAR, NF_CLUSTER_SLICE0_END);
//                       slices 1..23 are exponential from NF_CLUSTER_SLICE0_END
//                       to NF_CLUSTER_FAR; the last slice also takes
//                       everything up to NF_CLUSTER_LAST_SLICE_FAR.
//   x, y use the un-jittered projection (frame.tanHalfFovY, frame.aspect).

#ifndef NF_CLUSTERS_H
#define NF_CLUSTERS_H

#include "Common.h"

// End of the first, special depth slice (m). The space between the near plane
// and 1 m is almost empty in practice, so it gets one slice instead of six.
#define NF_CLUSTER_SLICE0_END 1.0f
// Lights are culled against the last slice as if it ended here (m).
#define NF_CLUSTER_LAST_SLICE_FAR 8000.0f

// Slice index for a linear view depth (-z_view, metres).
inline uint nf_cluster_slice(float linearDepth) {
    if (linearDepth < NF_CLUSTER_SLICE0_END) return 0u;
    float s = log2(linearDepth * (1.0f / NF_CLUSTER_SLICE0_END)) *
              (float(NF_CLUSTER_Z - 1) / log2(NF_CLUSTER_FAR / NF_CLUSTER_SLICE0_END));
    return min(1u + uint(max(s, 0.0f)), uint(NF_CLUSTER_Z - 1));
}

// Near and far linear depth of a slice (the last slice's far end is
// NF_CLUSTER_FAR here; culling extends it to NF_CLUSTER_LAST_SLICE_FAR).
inline float2 nf_cluster_slice_range(uint slice) {
    if (slice == 0u) return float2(NF_CLUSTER_NEAR, NF_CLUSTER_SLICE0_END);
    float r = NF_CLUSTER_FAR / NF_CLUSTER_SLICE0_END;
    float k = 1.0f / float(NF_CLUSTER_Z - 1);
    return float2(NF_CLUSTER_SLICE0_END * pow(r, float(slice - 1u) * k),
                  NF_CLUSTER_SLICE0_END * pow(r, float(slice) * k));
}

inline uint nf_cluster_index(uint3 c) {
    return (c.z * NF_CLUSTER_Y + c.y) * NF_CLUSTER_X + c.x;
}

inline uint3 nf_cluster_coords(uint index) {
    return uint3(index % NF_CLUSTER_X, (index / NF_CLUSTER_X) % NF_CLUSTER_Y, index / (NF_CLUSTER_X * NF_CLUSTER_Y));
}

// Cluster for a pixel uv (0..1, y down) and linear view depth.
inline uint nf_cluster_for(float2 uv, float linearDepth) {
    uint x = min(uint(saturate(uv.x) * float(NF_CLUSTER_X)), uint(NF_CLUSTER_X - 1));
    uint y = min(uint(saturate(uv.y) * float(NF_CLUSTER_Y)), uint(NF_CLUSTER_Y - 1));
    return nf_cluster_index(uint3(x, y, nf_cluster_slice(linearDepth)));
}

// Cluster containing a world position (clamped to the frustum).
inline uint nf_cluster_at_world(constant NFFrameUniforms& frame, float3 worldPos) {
    float3 v = (frame.view * float4(worldPos, 1.0f)).xyz;
    float depth = -v.z;
    float d = max(depth, 1e-4f);
    float2 ndc = float2(v.x / (d * frame.tanHalfFovY * frame.aspect), v.y / (d * frame.tanHalfFovY));
    return nf_cluster_for(nf_ndc_to_uv(ndc), depth);
}

// Iterates the area lights listed for the cluster containing `worldPos`.
// Declares `uint lightIndex` (use any name) inside the loop.
#define NF_FOR_EACH_CLUSTER_LIGHT(grid, indices, frame, worldPos, lightIndex)                                  \
    for (NFClusterEntry _nf_cluster = (grid)[nf_cluster_at_world((frame), (worldPos))];                         \
         _nf_cluster.offset != NF_INVALID_INDEX; _nf_cluster.offset = NF_INVALID_INDEX)                         \
        for (uint _nf_i = 0u, lightIndex = 0u;                                                                  \
             _nf_i < _nf_cluster.count && ((lightIndex = (indices)[_nf_cluster.offset + _nf_i]), true); ++_nf_i)

// View-space AABB of a cluster (min in .xyz of `lo`, max in `hi`), for an
// un-jittered perspective with the given tan(fovY / 2) and aspect.
inline void nf_cluster_view_bounds(uint3 c, float tanHalfFovY, float aspect, thread float3& lo, thread float3& hi) {
    float2 range = nf_cluster_slice_range(c.z);
    if (c.z == uint(NF_CLUSTER_Z - 1)) range.y = NF_CLUSTER_LAST_SLICE_FAR;
    float x0 = -1.0f + 2.0f * float(c.x) / float(NF_CLUSTER_X);
    float x1 = -1.0f + 2.0f * float(c.x + 1u) / float(NF_CLUSTER_X);
    float y0 = 1.0f - 2.0f * float(c.y + 1u) / float(NF_CLUSTER_Y);
    float y1 = 1.0f - 2.0f * float(c.y) / float(NF_CLUSTER_Y);
    float sx = tanHalfFovY * aspect, sy = tanHalfFovY;
    // x/y extremes of a frustum chunk are at its near or far end.
    float xa = min(x0 * sx * range.x, x0 * sx * range.y), xb = max(x1 * sx * range.x, x1 * sx * range.y);
    float ya = min(y0 * sy * range.x, y0 * sy * range.y), yb = max(y1 * sy * range.x, y1 * sy * range.y);
    lo = float3(xa, ya, -range.y);
    hi = float3(xb, yb, -range.x);
}

#endif // NF_CLUSTERS_H
