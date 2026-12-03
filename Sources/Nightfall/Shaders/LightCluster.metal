// LightCluster.metal — LightClusterPass. Stage 2 of the article.
//
// STUB. Target: 16 x 9 x 24 view-space clusters (Clusters.h), light lists built
// in compute by testing each area light's bounding volume against each
// cluster's frustum.
//
// Inputs:  area lights, frame matrices
// Outputs: lightClusterGrid (NFClusterEntry per cluster), lightClusterIndices
//
// The stub is conservative: every cluster lists every light (up to
// NF_MAX_LIGHTS_PER_CLUSTER), which is correct but slow to consume.

#include "Clusters.h"

kernel void light_cluster_stub(device NFClusterEntry* grid [[buffer(NFBufferIndexPass)]],
                               device uint* indices [[buffer(NFBufferIndexPass + 1)]],
                               constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                               uint cluster [[thread_position_in_grid]]) {
    if (cluster >= NF_CLUSTER_COUNT) return;
    uint count = min(scene.uniforms->areaLightCount, uint(NF_MAX_LIGHTS_PER_CLUSTER));
    uint offset = cluster * NF_MAX_LIGHTS_PER_CLUSTER;
    NFClusterEntry e;
    e.offset = offset;
    e.count = count;
    grid[cluster] = e;
    for (uint i = 0; i < count; ++i) indices[offset + i] = i;
}

// Clusters debug view: number of lights in each pixel's cluster as a heat map.
kernel void light_cluster_debug(depth2d<float, access::read> depth [[texture(0)]],
                                texture2d<float, access::write> outDebug [[texture(1)]],
                                device const NFClusterEntry* grid [[buffer(NFBufferIndexPass)]],
                                constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outDebug.get_width() || gid.y >= outDebug.get_height()) return;
    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float z = nf_linear_depth(depth.read(gid), frame);
    uint count = grid[nf_cluster_for(uv, z)].count;
    float t = saturate(float(count) / 32.0f);
    float3 c = saturate(float3(1.5f - abs(4.0f * t - 3.0f), 1.5f - abs(4.0f * t - 2.0f), 1.5f - abs(4.0f * t - 1.0f)));
    if (count == 0u) c = float3(0.0f);
    outDebug.write(float4(c, 1.0f), gid);
}
