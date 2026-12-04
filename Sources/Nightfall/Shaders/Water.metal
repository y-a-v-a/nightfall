// Water.metal — WaterPass. Stage 7 of the article.
//
// Water surfaces (scene waterSurfaces) drawn into sceneColor, velocity and
// depth, after the opaque scene has been lit and fogged: planes as a displaced
// grid (water_vertex), meshes as their own triangles (water_mesh_vertex).
//
// Waves: 6 Gerstner waves around the surface's dominant wavelength and
// direction (they move the grid), plus 8 small ripples of 1.5–12 cm and
// 0.3–1.5 mm height (shading only). Each wave fades out once it gets smaller
// than about 4 pixels, so far water does not shimmer.
//
// Per pixel:
//   refraction  bend the view ray at the surface, step it to the opaque depth
//               below and look up the copied scene there. If the bent lookup
//               lands on something in front of the water, use the straight one.
//   absorption  Beer–Lambert exp(-(absorption + scattering) * path length),
//               plus light scattered towards the eye by the water itself:
//               ambient, and an analytic glow around each underwater lamp.
//   caustics    waves focus light on the floor. Light refracted at a surface
//               of height h(x, z) lands on the floor at depth D displaced by
//               about D * (1 - 1/n) * grad h. The local brightness is
//               1 / det(I + D * (1 - 1/n) * Hessian(h)), the change of area
//               of a small patch of light. Applied to the floor's light.
//   reflection  Fresnel (exact dielectric). The front-most surface at a pixel
//               reads the reflection ForwardReflections traced at reduced
//               resolution; water seen through glass uses sky + panorama.
//   specular    moon and the clustered area lights that can make a visible
//               highlight (fw_eval_specular_lights), front-most surface only.
//   shoreline   the surface fades in over the first few cm of water depth.
//   from below  the surface reflects the pool (total internal reflection past
//               the critical angle) and transmits the sky above it (coarse).
//
// Inputs:  waterSurfaces, sceneColor copy, opaque linear depth (a copy of linearDepthPyramid
//          mip 0: this pass writes the water into mip 0, so it must not read it), skyViewLUT,
//          distantLightsPanorama, fogVolume, fogFar*, lightingResources,
//          ForwardReflections (front depth, reflection, guide)
// Outputs: sceneColor, velocity, depth, linearDepthPyramid mip 0 (water pixels)

#include "ForwardShading.h"

#define WATER_WAVES 6u
#define WATER_RIPPLES 8u

// Keep in sync with WaterPass.swift (WaterParams).
struct WaterParams {
    float4 settings;   // x underwater lamp count, y unused, z caustics (1/0), w shoreline softness (m)
    float4 misc;       // x time (s), y frame index, z pixel angle (rad), w 1 when ForwardReflections ran
    uint4 lamps[2];    // indices of up to 8 lamps near the water (chosen on the CPU)
};

struct Wave {
    float2 dir;
    float k;           // 2 pi / wavelength
    float amplitude;
    float omega;
    float phase;
};

// Wave i of the surface. Main waves first, then ripples.
inline Wave water_wave(NFWaterSurface s, uint i) {
    Wave w;
    float baseLength = max(s.waves.y, 0.05f);
    float spread = s.waveDirection.z;
    float h = nf_random(i * 7919u + 13u);
    float angle;
    float wavelength;
    if (i < WATER_WAVES) {
        // 0.5x .. 1.6x the dominant wavelength; amplitude follows the wavelength.
        float f = 0.5f + 1.1f * float(i) / float(WATER_WAVES - 1u);
        wavelength = baseLength * f;
        w.amplitude = s.waves.x * f * 0.55f;
        angle = (h - 0.5f) * NF_PI * (0.25f + 1.5f * spread);
    } else {
        // Ripples: 1.5 cm .. 12 cm, about 1% steepness, all directions.
        uint j = i - WATER_WAVES;
        wavelength = 0.015f * pow(8.0f, float(j) / float(WATER_RIPPLES - 1u));
        w.amplitude = min(wavelength * 0.0125f, 0.0015f) * saturate(s.waves.x / 0.002f);
        angle = h * 2.0f * NF_PI;
    }
    float2 d = s.waveDirection.xy;
    float c = cos(angle), sn = sin(angle);
    w.dir = float2(d.x * c - d.y * sn, d.x * sn + d.y * c);
    w.k = 2.0f * NF_PI / wavelength;
    // Gravity and capillary dispersion: omega^2 = g k + (sigma / rho) k^3.
    w.omega = sqrt(9.81f * w.k + 7.4e-5f * w.k * w.k * w.k) * s.waves.w;
    w.phase = nf_random(i * 104729u + 7u) * 2.0f * NF_PI;
    return w;
}

// Height derivatives at world xz: gradient (x, z) and Hessian (xx, xz, zz).
// `footprint` (m) fades out waves that are too small for the pixel.
struct WaveSlope {
    float2 gradient;
    float3 hessian;
    float slopeVariance;         // mean squared slope of the waves faded out (adds roughness)
};

inline WaveSlope water_slope(NFWaterSurface s, float2 xz, float time, float footprint) {
    WaveSlope r;
    r.gradient = 0.0f;
    r.hessian = 0.0f;
    r.slopeVariance = 0.0f;
    for (uint i = 0; i < WATER_WAVES + WATER_RIPPLES; ++i) {
        Wave w = water_wave(s, i);
        float wavelength = 2.0f * NF_PI / w.k;
        float fade = saturate(wavelength / (8.0f * footprint) - 1.0f);
        // A sine of slope amplitude a k has mean squared slope (a k)^2 / 2. The part of the
        // wave that is too small to draw still scatters light, so it becomes roughness.
        float ak = w.amplitude * w.k;
        r.slopeVariance += 0.5f * ak * ak * (1.0f - fade * fade);
        if (fade <= 0.0f) continue;
        float theta = w.k * dot(w.dir, xz) - w.omega * time + w.phase;
        float a = w.amplitude * fade;
        r.gradient += a * w.k * cos(theta) * w.dir;
        float hk = -a * w.k * w.k * sin(theta);
        r.hessian += hk * float3(w.dir.x * w.dir.x, w.dir.x * w.dir.y, w.dir.y * w.dir.y);
    }
    return r;
}

// Gerstner displacement of the main waves (vertices).
inline float3 water_displace(NFWaterSurface s, float2 xz, float time) {
    float3 o = 0.0f;
    float q = s.waves.z;
    for (uint i = 0; i < WATER_WAVES; ++i) {
        Wave w = water_wave(s, i);
        float theta = w.k * dot(w.dir, xz) - w.omega * time + w.phase;
        o.y += w.amplitude * sin(theta);
        o.xz -= q * w.amplitude * cos(theta) * w.dir;
    }
    return o;
}

struct WaterVaryings {
    float4 position [[position]];
    float3 world;
    float2 restXZ;               // undisplaced position (waves are evaluated here)
    uint surface [[flat]];
};

// The grid: `grid.x` cells per side, `grid.y` = 1 to displace vertices by the
// waves (0 when the cells are much larger than the waves, see WaterPass.swift).
vertex WaterVaryings water_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant WaterParams& p [[buffer(NFBufferIndexPass)]],
                                  constant uint2& grid [[buffer(NFBufferIndexPass + 1)]],
                                  constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                  constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    NFWaterSurface s = scene.waterSurfaces[iid];
    WaterVaryings o;
    o.surface = iid;
    if (s.extent.z != 0.0f) {          // mesh water is not supported yet
        o.position = float4(2.0f, 2.0f, -1.0f, 1.0f);
        o.world = 0.0f; o.restXZ = 0.0f;
        return o;
    }
    const uint2 corner[6] = { uint2(0, 0), uint2(1, 0), uint2(0, 1), uint2(1, 0), uint2(1, 1), uint2(0, 1) };
    uint cell = vid / 6u;
    uint n = max(grid.x, 1u);
    uint2 c = uint2(cell % n, cell / n) + corner[vid % 6u];
    float2 local = (float2(c) / float(n) * 2.0f - 1.0f) * s.extent.xy;
    float4 world = s.transform * float4(local.x, 0.0f, local.y, 1.0f);
    // Keep the rim fixed so the surface meets the walls.
    float rim = (c.x == 0u || c.y == 0u || c.x == n || c.y == n) ? 0.0f : 1.0f;
    float3 P = world.xyz;
    if (grid.y != 0u) P += water_displace(s, world.xz, p.misc.x) * float3(rim, 1.0f, rim);
    o.world = P;
    o.restXZ = world.xz;
    o.position = frame.viewProj * float4(P, 1.0f);
    return o;
}

// Mesh water (`WaterSurface.Geometry.mesh`): the mesh's top surface, vertex-pulled from
// the scene buffers (drawn indexed with baseVertex = submesh vertex offset and
// baseInstance = water surface index). The mesh is not displaced: waves are
// shading-only here (normals, caustics), which suits pools whose waves are
// millimetres high and whose outline must meet the walls exactly.
vertex WaterVaryings water_mesh_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                       constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                       constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    NFWaterSurface s = scene.waterSurfaces[iid];
    float4 world = s.transform * float4(scene.vertices[vid].position, 1.0f);
    WaterVaryings o;
    o.surface = iid;
    o.world = world.xyz;
    o.restXZ = world.xz;
    o.position = frame.viewProj * world;
    return o;
}

struct WaterOut {
    float4 color [[color(0)]];
    float2 velocity [[color(1)]];
    float linearDepth [[color(2)]];   // linearDepthPyramid mip 0
};

// Single scattering of a point light (intensity I, cd) along the segment
// P + T * t, t in [0, L], inside water: integral of I / r^2 over the segment
// (closed form with atan), times the scattering coefficient and an isotropic phase.
inline float3 water_lamp_glow(float3 I, float3 c, float3 P, float3 T, float L, float3 sigmaS, float3 sigmaT) {
    float tc = clamp(dot(c - P, T), 0.0f, L);
    float3 closest = P + T * tc;
    float h = max(length(c - closest), 0.05f);
    float t0 = (0.0f - dot(c - P, T)), t1 = (L - dot(c - P, T));
    float angle = atan(t1 / h) - atan(t0 / h);
    float3 attenuation = exp(-sigmaT * (tc + h));
    return sigmaS * I * (angle / h) * (1.0f / (4.0f * NF_PI)) * attenuation;
}

// Reflection seen by this fragment: the traced one for the front-most surface
// (ForwardReflections), otherwise sky + distant-city panorama.
inline FWReflection water_reflection(bool front, texture2d<float> accum, texture2d<float> guide, float2 pixel, float linearDepth,
                                     texture2d<float> sky, texture2d<float> panorama, float3 R, float2 invRenderSize) {
    FWReflection r;
    float4 t = front ? fw_front_reflection(accum, guide, pixel, linearDepth, invRenderSize) : float4(0.0f, 0.0f, 0.0f, -1.0f);
    // The traced reflection holds hits and sky; the city lights come from the panorama in this
    // pixel's own (rippled) mirror direction, so ripples break them into streaks per pixel.
    if (t.w >= 0.0f) { r.radiance = t.rgb + fw_distant_light_panorama(panorama, R) * fw_front_miss_fraction(t.w); r.distance = t.w; }
    else { r.radiance = fw_sky_radiance(sky, panorama, R); r.distance = 1.0e4f; }
    return r;
}

// Front-surface pre-pass (ForwardReflections): normal, roughness and reflectance of the
// water at this pixel. The normal is filtered for a footprint twice the pixel's, because
// reflections are traced at reduced resolution; the waves too small for that footprint
// become roughness, which the trace turns into a blur over a few frames.
fragment float4 water_front_fragment(WaterVaryings in [[stage_in]],
                                     constant WaterParams& p [[buffer(NFBufferIndexPass)]],
                                     constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                     constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    NFWaterSurface s = scene.waterSurfaces[in.surface];
    float3 cam = frame.cameraPosition.xyz;
    float3 V = normalize(cam - in.world);
    float surfaceY = s.extent.z != 0.0f ? in.world.y : s.transform[3].y;
    bool fromAbove = cam.y >= surfaceY;
    // Geometric mean of the footprint's short and long axes: a grazing reflection
    // should stay sharp across and streak along the view direction.
    float footprint = max(2.0f * fw_view_depth(in.position) * p.misc.z / sqrt(max(abs(V.y), 0.02f)), 1e-4f);
    WaveSlope slope = water_slope(s, in.restXZ, p.misc.x, footprint);
    float r0 = max(s.absorption.w, 0.02f);
    float roughness = sqrt(sqrt(r0 * r0 * r0 * r0 + 2.0f * slope.slopeVariance));
    float3 N = normalize(float3(-slope.gradient.x, 1.0f, -slope.gradient.y));
    if (!fromAbove) N = -N;
    float n = max(s.scattering.w, 1.0f);
    float F = fw_fresnel_dielectric(max(dot(N, V), 1e-3f), fromAbove ? 1.0f / n : n);
    return float4(nf_oct_encode(N), roughness, max(F, 1e-3f));
}

fragment WaterOut water_fragment(WaterVaryings in [[stage_in]],
                                 bool frontFacing [[front_facing]],
                                 constant WaterParams& p [[buffer(NFBufferIndexPass)]],
                                 constant NFLightingResources& lighting [[buffer(NFBufferIndexPass + 1)]],
                                 texture2d<float> sceneCopy [[texture(0)]],
                                 texture2d<float> linearDepth [[texture(1)]],      // opaque only (a copy, see the header)
                                 texture2d<float> skyViewLUT [[texture(2)]],
                                 texture2d<float> panorama [[texture(3)]],
                                 texture3d<float> fogVolume [[texture(4)]],
                                 texture2d<float> fogFarScatter [[texture(5)]],
                                 texture2d<float> fogFarTransmittance [[texture(6)]],
                                 depth2d<float, access::read> frontDepth [[texture(7)]],
                                 texture2d<float> reflAccum [[texture(8)]],
                                 texture2d<float> reflGuide [[texture(9)]],
                                 constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                 constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    constant NFSceneUniforms& su = *scene.uniforms;
    // Only the front-most surface has a traced reflection and lamp highlights;
    // anything behind glass gets sky + panorama.
    bool front = p.misc.w > 0.0f && fw_is_front(frontDepth, in.position);
    NFWaterSurface s = scene.waterSurfaces[in.surface];
    float3 cam = frame.cameraPosition.xyz;
    float3 P = in.world;
    float3 toCam = cam - P;
    float distance = length(toCam);
    float3 V = toCam / distance;
    float2 uv = in.position.xy * frame.invRenderSize;
    float waterDepth = fw_view_depth(in.position);          // linear view depth of the surface
    // Plane water lies at the transform's height; mesh water at its own (flat) surface.
    float surfaceY = s.extent.z != 0.0f ? in.world.y : s.transform[3].y;
    bool fromAbove = cam.y >= surfaceY;
    float time = p.misc.x;
    float n = max(s.scattering.w, 1.0f);
    float3 sigmaS = s.scattering.rgb;
    float3 sigmaT = s.absorption.rgb + sigmaS;
    float roughness = max(s.absorption.w, 0.02f);

    // Normal from the wave slopes, filtered to the pixel footprint.
    // Length of the pixel along the view direction on the water (the long axis at grazing angles).
    // Twice the pixel: ripples close to pixel size become roughness instead of
    // single-pixel lamp glints that flicker from frame to frame.
    float footprint = max(2.0f * waterDepth * p.misc.z / max(abs(V.y), 0.02f), 1e-4f);
    WaveSlope slope = water_slope(s, in.restXZ, time, footprint);
    // GGX alpha^2 grows by about twice the slope variance (perceptual roughness = sqrt(alpha)).
    float alpha = sqrt(roughness * roughness * roughness * roughness + 2.0f * slope.slopeVariance);
    roughness = sqrt(alpha);
    float3 N = normalize(float3(-slope.gradient.x, 1.0f, -slope.gradient.y));
    if (!fromAbove) N = -N;
    float NdotV = max(dot(N, V), 1e-3f);
    float eta = fromAbove ? 1.0f / n : n;
    float F = fw_fresnel_dielectric(NdotV, eta);
    float3 T = refract(-V, N, eta);
    bool tir = all(T == 0.0f);

    // Opaque scene straight behind the surface (for the shoreline and as a fallback).
    float opaqueDepth = linearDepth.read(uint2(in.position.xy)).r;
    float3 opaqueP = cam - V * distance * (opaqueDepth / waterDepth);
    float straightPath = max(length(opaqueP - P), 0.0f);
    float verticalDepth = fromAbove ? max(surfaceY - opaqueP.y, 0.0f) : 1.0f;
    float3 background = sceneCopy.sample(nf_linear_clamp, uv, level(0)).rgb;

    float shadowNoise = nf_shadow_noise(uint2(in.position.xy), frame.frameIndex);
    float3 color;
    float3 Rdir = reflect(-V, N);
    float3 refracted = 0.0f;

    if (fromAbove) {
        // Refraction validated against depth.
        float2 uvR = uv;
        float pathLength = straightPath;
        float3 floorP = opaqueP;
        if (!tir) {
            float3 bent = P + T * min(straightPath, 30.0f);
            float3 proj = fw_project(bent, frame);
            float2 uvB = clamp(proj.xy, float2(0.001f), float2(0.999f));
            float depthB = linearDepth.sample(nf_point_clamp, uvB, level(0)).r;
            float3 surfaceAtB = fw_project(P, frame);       // the water lies at about this depth
            // Off screen (near the bottom edge the bent ray often leaves it): keep the
            // straight lookup; clamping to the edge row smears it into stripes.
            bool onScreen = all(proj.xy > 0.001f) && all(proj.xy < 0.999f);
            if (onScreen && proj.z > 0.0f && depthB > surfaceAtB.z - 0.02f) {
                uvR = uvB;
                floorP = fw_world_from_linear(uvB, depthB, frame);
                pathLength = length(floorP - P);
            }
        }
        float floorDepth = linearDepth.sample(nf_point_clamp, uvR, level(0)).r;
        float3 floorColor = sceneCopy.sample(nf_linear_clamp, uvR, level(0)).rgb;
        // Undo the fog the fog pass put on the floor; the water's own fog is applied below.
        float4 floorFog = fw_fog_sample(fogVolume, fogFarScatter, fogFarTransmittance, uvR, floorDepth, su);
        floorColor = max((floorColor - floorFog.rgb) / max(floorFog.a, 1e-3f), 0.0f);

        // Caustics on the floor (see the header).
        if (p.settings.z > 0.0f) {
            float D = max(surfaceY - floorP.y, 0.0f);
            float floorFootprint = max(length(floorP - cam) * p.misc.z, 1e-4f);
            // The focusing ripple is where the moonlight entered the water, up the refracted moon
            // ray, not straight above. Looking straight up gave every point of a vertical wall
            // the same ripple, so the walls and step faces showed vertical stripes.
            float3 Lm = su.moonDirection.xyz;
            float moonUp = smoothstep(0.0f, 0.1f, Lm.y) * saturate(su.moonDirection.w / 0.05f);
            float3 down = Lm.y > 0.0f ? refract(-Lm, float3(0.0f, 1.0f, 0.0f), 1.0f / n) : float3(0.0f, -1.0f, 0.0f);
            float slant = 1.0f / max(-down.y, 0.3f);
            float2 entry = floorP.xz - down.xz * (D * slant);
            WaveSlope fs = water_slope(s, entry, time, floorFootprint);
            float k = D * slant * (1.0f - 1.0f / n);
            float a = 1.0f + k * fs.hessian.x, b = k * fs.hessian.y, d = 1.0f + k * fs.hessian.z;
            float focus = 1.0f / max(abs(a * d - b * b), 0.2f);
            // About 40% of the floor's light reaches it through the surface by moonlight;
            // only that part is focused. Without the moon that light is the diffuse sky glow,
            // which a rippled surface hardly focuses (10%).
            floorColor *= mix(1.0f, min(focus, 5.0f), mix(0.1f, 0.4f, moonUp) * saturate(D / 0.3f));
        }

        // The opaque pass lit the floor as if the pool were dry. Light reaching it
        // crosses the water too (straight down for light from above, about as far
        // sideways for the lamps in the walls), so absorb along that path as well.
        // This doubles the tint with depth: the deep end goes darker and bluer.
        floorColor *= exp(-sigmaT * max(surfaceY - floorP.y, 0.0f));
        float3 transmittance = exp(-sigmaT * pathLength);
        // Light scattered by the water towards the eye: ambient plus lamp glow.
        float3 albedo = sigmaS / max(sigmaT, float3(1e-5f));
        float3 inScatter = albedo * (1.0f - transmittance) * su.ambient.rgb;
        float3 Tdir = tir ? -V : T;
        // Only the lamps WaterPass found near the water (not every light in the scene).
        uint count = min(uint(p.settings.x), 8u);
        for (uint k = 0; k < count; ++k) {
            uint i = p.lamps[k >> 2u][k & 3u];
            if (i >= su.areaLightCount) continue;
            NFAreaLight light = scene.areaLights[i];
            float3 c = light.position.xyz;
            if (c.y > surfaceY) continue;
            // A lamp in some other pool (plane water: outside its rectangle; mesh water: far away).
            float2 reach = s.extent.z != 0.0f ? float2(20.0f) : s.extent.xy + 1.0f;
            float2 centre = s.extent.z != 0.0f ? P.xz : s.transform[3].xz;
            if (any(abs(c.xz - centre) > reach)) continue;
            float3 I = fw_area_light_intensity(light, normalize(P + Tdir * min(pathLength, 2.0f) - c));
            inScatter += water_lamp_glow(I, c, P, Tdir, pathLength, sigmaS, sigmaT);
        }
        refracted = floorColor * transmittance + inScatter;

        // Reflection and specular.
        Rdir.y = max(Rdir.y, 0.01f);
        Rdir = normalize(Rdir);
        FWReflection refl = water_reflection(front, reflAccum, reflGuide, in.position.xy, waterDepth, skyViewLUT, panorama, Rdir,
                                             frame.invRenderSize);
        float3 f0 = float3((n - 1.0f) * (n - 1.0f) / ((n + 1.0f) * (n + 1.0f)));
        float3 specular = front ? fw_eval_specular_lights(scene, lighting, uv, waterDepth, P, N, V, f0, roughness, shadowNoise)
                                : float3(0.0f);
        color = F * refl.radiance + (1.0f - F) * refracted;
        specular += fw_moon_specular(scene, lighting, P, N, V, f0, roughness, waterDepth, shadowNoise);
        color += specular;

        // Shoreline: fade the surface in over the first few cm of depth.
        float shore = saturate(verticalDepth / max(p.settings.w, 1e-3f));
        float4 fog = fw_fog_sample(fogVolume, fogFarScatter, fogFarTransmittance, uv, waterDepth, su);
        color = nf_apply_fog(color, fog);
        color = mix(background, color, shore);

        WaterOut o;
        o.color = float4(min(color, float3(60000.0f)), 1.0f);
        o.linearDepth = waterDepth;
        float2 surfaceVelocity = fw_static_velocity(P, frame);
        o.velocity = fw_reflection_velocity(P, V, refl.distance, F, surfaceVelocity, frame);
        return o;
    }

    // From below: reflect the pool, transmit the world above (coarse: sky + panorama, and
    // the screen where the bent ray lands on something).
    FWReflection refl = water_reflection(front, reflAccum, reflGuide, in.position.xy, waterDepth, skyViewLUT, panorama, Rdir,
                                         frame.invRenderSize);
    float3 above = tir ? 0.0f : fw_sky_radiance(skyViewLUT, panorama, T);
    color = F * refl.radiance + (1.0f - F) * above;
    // Water between the camera and the surface.
    float3 transmittance = exp(-sigmaT * distance);
    color = color * transmittance + (sigmaS / max(sigmaT, float3(1e-5f))) * (1.0f - transmittance) * su.ambient.rgb;
    WaterOut o;
    o.color = float4(min(color, float3(60000.0f)), 1.0f);
    o.linearDepth = waterDepth;
    o.velocity = fw_static_velocity(P, frame);
    return o;
}
