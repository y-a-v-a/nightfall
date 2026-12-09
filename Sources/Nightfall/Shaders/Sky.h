// Sky.h — sky radiance lookups. Owner: SkyPass. Read by ReflectionPass (miss
// fallback), DiffuseGIPass (miss), WaterPass and TransparentPass.
//
// skyViewLUT is rgba16Float 192 x 108, rebuilt every frame for the current
// camera position: u = azimuth / 2pi (0 at -Z, turning towards +X), v =
// elevation mapped non-linearly (more texels near the horizon):
// v = 0.5 - 0.5 * sign(e) * sqrt(|e| / (pi/2)), so the top row is the zenith
// and the bottom row the nadir. Values are radiance in nits (cd/m^2).
//
// What the LUT holds: light scattered towards the camera by the whole
// atmosphere (Rayleigh, Mie, ozone, multiple scattering) from the moon and,
// when its illuminance is non-zero, the sun; plus the urban sky glow, which
// is the city's upward emission (Environment.cityEmissionMap) scattered back
// down along each view ray. Rays that hit the planet below the horizon end on
// the ground and include the city's own emission there (blurred) and
// moonlight on dark ground. Not in the LUT: the moon disc, the stars, clouds
// and the low fog / marine layer (VolumetricFogPass adds that to whatever it
// covers). nf_sample_sky_moon adds the moon disc for reflection rays.
//
// Cost: nf_sample_sky is one bilinear fetch; nf_sample_sky_moon adds a dot
// product and a few ALU ops. Both are fine per ray.

#ifndef NF_SKY_H
#define NF_SKY_H

#include "Common.h"

inline float2 nf_sky_view_uv(float3 dir) {
    float azimuth = atan2(dir.x, -dir.z);               // 0 at -Z
    float u = fract(azimuth / (2.0f * NF_PI) + 1.0f);
    float e = asin(clamp(dir.y, -1.0f, 1.0f));
    float v = 0.5f - 0.5f * sign(e) * sqrt(abs(e) / (0.5f * NF_PI));
    return float2(u, v);
}

inline float3 nf_sky_view_dir(float2 uv) {
    float azimuth = uv.x * 2.0f * NF_PI;
    float s = (0.5f - uv.y) * 2.0f;                     // signed sqrt of elevation fraction
    float e = sign(s) * s * s * 0.5f * NF_PI;
    float c = cos(e);
    return float3(sin(azimuth) * c, sin(e), -cos(azimuth) * c);
}

constexpr sampler nf_sky_sampler(filter::linear, address::repeat, t_address::clamp_to_edge);

// Sky radiance (nits) arriving from world direction `dir` (unit, pointing
// away from the viewer), without the moon disc and stars.
//   skyViewLUT: frame texture `.skyViewLUT`.
inline float3 nf_sample_sky(texture2d<float> skyViewLUT, float3 dir) {
    return skyViewLUT.sample(nf_sky_sampler, nf_sky_view_uv(dir), level(0)).rgb;
}

// Sky radiance (nits) from `dir` including the moon, for a reflection or
// refraction lobe of half-angle `coneHalfAngle` radians (0 for a mirror; use
// roughly roughness^2 for a GGX lobe). The moon's illuminance is spread over
// the lobe, so a rough surface shows a soft highlight of the right energy and
// a mirror shows the disc.
//   su: *scene.uniforms (NFSceneUniforms).
inline float3 nf_sample_sky_moon(texture2d<float> skyViewLUT, constant NFSceneUniforms& su,
                                 float3 dir, float coneHalfAngle) {
    float3 sky = nf_sample_sky(skyViewLUT, dir);
    float radius = max(max(su.moonAngularRadius, coneHalfAngle), 1e-4f);
    float cosAngle = dot(dir, su.moonDirection.xyz);
    float angle = acos(clamp(cosAngle, -1.0f, 1.0f));
    if (angle < radius * 1.2f && su.moonDirection.y > -0.02f) {
        float edge = 1.0f - smoothstep(radius * 0.85f, radius * 1.2f, angle);
        float solidAngle = NF_PI * radius * radius;
        sky += su.moonColor.rgb * su.moonDirection.w / solidAngle * edge;
    }
    return sky;
}

// The planet in the sky (Environment.planet) as a ray that misses sees it: a disc of its mean
// radiance (nits) in its direction, 0 elsewhere or when its light is already the directional
// light (su.planetRadiance.w = 0). SkyPass draws the detailed, lit sphere; rays only need the
// right amount of light from the right place. The sun is not added here: the directional light
// (AreaLights.h nf_eval_moon) already gives every surface its sun glint, sized by the disc.
//   su: *scene.uniforms (NFSceneUniforms).
inline float3 nf_sky_planet_disc(constant NFSceneUniforms& su, float3 dir) {
    if (su.planetRadiance.w <= 0.0f) return float3(0.0f);
    float3 C = su.planetDirection.xyz;
    float c = dot(dir, C);
    if (c <= 0.0f) return float3(0.0f);
    float s = length(cross(dir, C));            // sine of the angle to the centre (accurate when small)
    return s < sin(su.planetDirection.w) ? su.planetRadiance.rgb : float3(0.0f);
}

#endif // NF_SKY_H
