// Sky.metal — SkyPass. Stage 5 of the article.
//
// STUB. Target: physically based atmosphere LUTs (transmittance,
// multi-scattering, sky-view; Hillaire 2020), moon disc with phase, star
// field, urban sky-glow term, drawn into sceneColor behind everything.
//
// Inputs:  environment (NFSceneUniforms), depth
// Outputs: skyTransmittanceLUT, skyMultiScatteringLUT, skyViewLUT (layout in Sky.h),
//          sceneColor at sky pixels (depth 0)
//
// The stub fills skyViewLUT with a sky-glow gradient (bright at the horizon,
// dark at the zenith) and draws it plus a flat moon disc into sky pixels.

#include "Sky.h"

static float3 stub_sky_radiance(float3 dir, constant NFSceneUniforms& su) {
    float elevation = max(dir.y, 0.0f);
    float3 glow = su.skyGlow.rgb * pow(1.0f - elevation, max(su.skyGlow.w, 1.0f));
    float3 zenith = float3(0.0015f, 0.002f, 0.004f);
    float3 ground = su.skyGlow.rgb * 0.3f;
    return dir.y >= 0.0f ? glow + zenith : ground;
}

kernel void sky_view_lut_stub(texture2d<float, access::write> lut [[texture(0)]],
                              constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= lut.get_width() || gid.y >= lut.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(lut.get_width(), lut.get_height());
    float3 dir = nf_sky_view_dir(uv);
    lut.write(float4(stub_sky_radiance(dir, *scene.uniforms), 1.0f), gid);
}

kernel void sky_background_stub(depth2d<float, access::read> depth [[texture(0)]],
                                texture2d<float> lut [[texture(1)]],
                                texture2d<float, access::write> sceneColor [[texture(2)]],
                                constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= sceneColor.get_width() || gid.y >= sceneColor.get_height()) return;
    if (depth.read(gid) > 0.0f) return;
    constant NFSceneUniforms& su = *scene.uniforms;
    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float3 dir = nf_view_ray(uv, frame);
    float3 c = nf_sample_sky(lut, dir);
    // Moon disc: luminance = illuminance / solid angle.
    float r = max(su.moonAngularRadius, 1e-4f);
    float cosAngle = dot(dir, su.moonDirection.xyz);
    if (cosAngle > cos(r)) {
        float solidAngle = NF_PI * r * r;
        c += su.moonColor.rgb * su.moonDirection.w / solidAngle;
    }
    sceneColor.write(float4(c, 1.0f), gid);
}
