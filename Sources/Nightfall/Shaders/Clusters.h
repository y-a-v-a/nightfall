// Clusters.h — view-space light clusters (16 x 9 x 24).
// Owner: LightClusterPass. Read by DeferredLightingPass, VolumetricFogPass and
// TransparentPass. Changing the slicing here changes it for every reader.
//
// Buffers (FrameResources):
//   lightClusterGrid    NFClusterEntry[NF_CLUSTER_COUNT]   offset/count into the index list
//   lightClusterIndices uint[NF_CLUSTER_COUNT * NF_MAX_LIGHTS_PER_CLUSTER]  area-light indices
//
// Slices are logarithmic in linear view depth between NF_CLUSTER_NEAR and
// NF_CLUSTER_FAR. Cluster (x, y) tiles the render target uniformly.

#ifndef NF_CLUSTERS_H
#define NF_CLUSTERS_H

#include "Common.h"

inline uint nf_cluster_slice(float linearDepth) {
    float d = clamp(linearDepth, NF_CLUSTER_NEAR, NF_CLUSTER_FAR);
    float s = log(d / NF_CLUSTER_NEAR) / log(NF_CLUSTER_FAR / NF_CLUSTER_NEAR);
    return min(uint(s * float(NF_CLUSTER_Z)), uint(NF_CLUSTER_Z - 1));
}

// Near and far linear depth of a slice.
inline float2 nf_cluster_slice_range(uint slice) {
    float r = NF_CLUSTER_FAR / NF_CLUSTER_NEAR;
    return float2(NF_CLUSTER_NEAR * pow(r, float(slice) / float(NF_CLUSTER_Z)),
                  NF_CLUSTER_NEAR * pow(r, float(slice + 1) / float(NF_CLUSTER_Z)));
}

inline uint nf_cluster_index(uint3 c) {
    return (c.z * NF_CLUSTER_Y + c.y) * NF_CLUSTER_X + c.x;
}

// Cluster for a pixel uv (0..1) and linear view depth.
inline uint nf_cluster_for(float2 uv, float linearDepth) {
    uint x = min(uint(uv.x * float(NF_CLUSTER_X)), uint(NF_CLUSTER_X - 1));
    uint y = min(uint(uv.y * float(NF_CLUSTER_Y)), uint(NF_CLUSTER_Y - 1));
    return nf_cluster_index(uint3(x, y, nf_cluster_slice(linearDepth)));
}

#endif // NF_CLUSTERS_H
