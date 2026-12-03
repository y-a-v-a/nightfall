// DebugRayTrace.metal — DebugRayTracePass (not in the contract pass list):
// ray-traces primary visibility through the scene acceleration structure and
// writes the hit albedo or normal into `debug`. Compare with the rasterised
// albedo / normal views: they should line up pixel for pixel, which proves the
// BLAS/TLAS and the attribute lookup in RayTracing.h are right.

#include "RayTracing.h"

kernel void debug_raytrace_primary(texture2d<float, access::write> outDebug [[texture(0)]],
                                   constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                   constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                   constant uint& mode [[buffer(NFBufferIndexPass)]],
                                   uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outDebug.get_width() || gid.y >= outDebug.get_height()) return;
    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float3 origin = frame.cameraPosition.xyz;
    float3 dir = nf_view_ray(uv, frame);
    NFRayHit h = nf_trace_closest(scene, origin, dir, frame.nearPlane, 1.0e7f);
    float3 color;
    if (!h.hit) {
        color = float3(0.02f, 0.02f, 0.06f);   // miss
    } else {
        NFShadedHit s = nf_shade_hit(scene, h, dir, 0.0f);
        if (mode == 0u) {
            color = s.surface.albedo;          // linear, like the G-buffer albedo
        } else {
            // Display-encoded like the raster normal view: undo the sRGB encode OutputPass applies.
            color = nf_srgb_to_linear(s.normal * 0.5f + 0.5f);
        }
    }
    outDebug.write(float4(color, 1.0f), gid);
}
