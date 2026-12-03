// DiffuseGI.metal — DiffuseGIPass. Stage 3 of the article.
//
// STUB. Target: one ray per pixel at half resolution; screen trace against
// the Hi-Z pyramid first, continue into the BVH (RayTracing.h) on a miss;
// simplified hit lighting; further bounces from a camera-centred clipmap of
// SH irradiance probes; temporal + a-trous denoise; depth/normal-aware upsample.
//
// Inputs:  depth, gbufferNormal, gbufferAlbedo, linearDepthPyramid, velocity,
//          sceneColorHistory (previous lit frame), directDiffuse, scene BVH, skyViewLUT
// Outputs: giDiffuse (rgb = indirect irradiance / pi, a = AO)
//
// The stub writes the scene's constant ambient term with AO = 1.

#include "Common.h"

kernel void diffuse_gi_stub(texture2d<float, access::write> outGI [[texture(0)]],
                            constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outGI.get_width() || gid.y >= outGI.get_height()) return;
    outGI.write(float4(scene.uniforms->ambient.rgb, 1.0f), gid);
}
