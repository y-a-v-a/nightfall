// Skin.metal — SkinPass. Stage 6 of the article.
//
// STUB. Target: separable screen-space subsurface scattering (Jimenez) on
// pixels whose shading model is NFShadingModelSkin (gbufferAlbedo.a), blurring
// the diffuse lighting only.
//
// Inputs:  sceneColor, directDiffuse, giDiffuse, gbufferAlbedo, depth
// Outputs: sceneColor (skin pixels)
//
// The stub does nothing (no scattering is the neutral result).

#include "Common.h"

kernel void skin_reserved(texture2d<float, access::read_write> sceneColor [[texture(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
}
