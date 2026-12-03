// VolumetricFog.metal — VolumetricFogPass. Stage 5 of the article.
//
// STUB. Target: 160 x 88 x 64 froxel grid to 160 m (layout in Fog.h), moon +
// clustered local lights with shadow-map visibility, temporal reprojection,
// front-to-back integration; then a half-resolution far raymarch that keeps
// local-light scattering by sampling the top-down city emission map. Applied
// to opaque pixels of sceneColor here; WaterPass and TransparentPass apply it
// to their own layers.
//
// Inputs:  depth, environment fog, lightClusterGrid/Indices, shadow maps
// Outputs: fogVolume, sceneColor (fogged)
//
// The stub writes "no fog" (in-scatter 0, transmittance 1) into fogVolume and
// leaves sceneColor alone.

#include "Fog.h"

kernel void fog_volume_stub(texture3d<float, access::write> fogVolume [[texture(0)]],
                            uint3 gid [[thread_position_in_grid]]) {
    if (gid.x >= fogVolume.get_width() || gid.y >= fogVolume.get_height() || gid.z >= fogVolume.get_depth()) return;
    fogVolume.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid);
}

// Fog debug view: in-scattering (rgb) and 1 - transmittance (as a blue tint) at each pixel's depth.
kernel void fog_debug(depth2d<float, access::read> depth [[texture(0)]],
                      texture3d<float> fogVolume [[texture(1)]],
                      texture2d<float, access::write> outDebug [[texture(2)]],
                      constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                      constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outDebug.get_width() || gid.y >= outDebug.get_height()) return;
    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float z = nf_linear_depth(depth.read(gid), frame);
    float4 f = nf_sample_fog(fogVolume, uv, z, scene.uniforms->fogAlbedo.w);
    outDebug.write(float4(f.rgb * frame.exposure + float3(0.0f, 0.0f, 1.0f - f.a), 1.0f), gid);
}
