// VolumetricFog.metal — VolumetricFogPass. Stage 5 of the article.
//
// Near the camera, the froxel grid of RDR2 (160 x 88 x 64 cells to 160 m by
// default, exponential slices, layout in Fog.h):
//   fog_inject     per froxel, at a jittered position: density (height fog +
//                  marine layer, broken up by 3D noise), light scattered from the
//                  moon (cascade shadow visibility), from every volumetric local
//                  light of the froxel's cluster (shadow-map visibility), from
//                  the city below (emission pyramid) and from the sky; blended
//                  with last frame's froxels reprojected (history rejected
//                  off-screen).
//   fog_integrate  front-to-back, energy-conserving integration per column into
//                  fogVolume.
// Beyond the grid, at half resolution:
//   fog_far_march    raymarch from the grid's end to the surface (or the far
//                    distance for sky): height fog, marine layer and, for
//                    geometry, the air (aerial perspective). Local lights at
//                    distance come in through the city emission map: every
//                    texel is a sheet of street lights lighting the haze above it.
//   fog_far_temporal reprojection + neighbourhood clamp, so the dithered
//                    raymarch converges.
// Then:
//   fog_composite  render resolution: clouds over opaque pixels, then near fog
//                  and depth-aware upsampled far fog over every pixel. Writes the
//                  fog debug view (left: in-scattering, right: transmittance).
//
// Inputs:  AtmosphereParams (buffer 2), depth, cloudLayer(Depth), skyViewLUT,
//          cityLightPyramid, noise, light clusters, shadow maps, area lights
// Outputs: fogVolume, fogFarScatter, fogFarTransmittance, sceneColor, debug

#include "Fog.h"
#include "FogLights.h"
#include "Atmosphere.h"

constexpr sampler fog_noise_sampler(filter::linear, mip_filter::linear, address::repeat);
constexpr sampler fog_linear_clamp(filter::linear, address::clamp_to_edge);

enum FogFlags {
    FogFlagHistoryValid = 1u << 0,
    FogFlagRayTracedShadows = 1u << 1,
    FogFlagFarEnabled = 1u << 2,
    FogFlagFarHistoryValid = 1u << 3,
    FogFlagDebug = 1u << 4,
    FogFlagClouds = 1u << 5,
    FogFlagLighting = 1u << 6,     // `lighting` (NFLightingResources) is bound
    FogFlagHalfRate = 1u << 7,     // light half the froxels per frame (Volumetrics.halfRateLighting)
};

struct FogPassParams {
    uint4 grid;          // xyz froxel counts, w = FogFlags
    float4 jitter;       // xyz this frame's froxel jitter (cells, z in [0,1)), w = froxel temporal blend
    float4 sizes;        // xy far (half-res) size, zw render size
    float4 far;          // x far steps, y far temporal blend, z range (m), w cloud trace scale (render px per cloud texel)
};

kernel void fog_volume_clear(texture3d<float, access::write> fogVolume [[texture(0)]],
                             uint3 gid [[thread_position_in_grid]]) {
    if (gid.x >= fogVolume.get_width() || gid.y >= fogVolume.get_height() || gid.z >= fogVolume.get_depth()) return;
    fogVolume.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid);
}

// Per-frame constants computed on the GPU: [0] sky ambient radiance, [1] and
// [2] the city light (upward and sideways) at the camera. The froxel grid only
// reaches `froxelRange` (160 m) from the camera, over which the city light
// changes by a few percent, so the inject uses these instead of looking the
// city up in every froxel.
kernel void fog_ambient(texture2d<float> skyView [[texture(0)]],
                        texture2d<float> cityPyramid [[texture(1)]],
                        constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                        constant AtmosphereParams& a [[buffer(NFBufferIndexPass)]],
                        device float4* out [[buffer(NFBufferIndexPass + 1)]],
                        uint gid [[thread_position_in_grid]]) {
    if (gid > 0u) return;
    out[0] = float4(atmo_sky_ambient(skyView), 0.0f);
    AtmoCityLight city = atmo_city_light(cityPyramid, a, frame.cameraPosition.xyz);
    out[1] = float4(city.up, 0.0f);
    out[2] = float4(city.side, 0.0f);
}

// View ray through screen uv (un-jittered, so the grid is stable).
inline float3 fog_ray(float2 uv, constant NFFrameUniforms& frame) {
    float4 p = frame.invViewProjNoJitter * float4(nf_uv_to_ndc(uv), 1.0f, 1.0f);
    return normalize(p.xyz / p.w - frame.cameraPosition.xyz);
}

// Fog extinction with noise near the camera.
inline float fog_density(float3 p, constant AtmosphereParams& a, texture3d<float> noise) {
    float heightFog = atmo_height_fog(a, p.y);
    float marine = atmo_marine_layer(a, p.y);
    float amount = a.fogNoise.x;
    if (amount > 0.0f) {
        float3 q = (p + float3(a.fogNoise.z, 0.0f, a.fogNoise.w)) / (a.fogNoise.y * 8.0f);
        float4 n = noise.sample(fog_noise_sampler, q, level(0));
        float v = n.r * 0.6f + n.g * 0.4f;
        float m = saturate((v - 0.25f) * 2.2f) * 1.6f;
        heightFog *= mix(1.0f, m, amount);
        marine *= mix(1.0f, 0.5f + m * 0.5f, amount);
    }
    return heightFog + marine;
}

kernel void fog_inject(texture3d<float, access::write> outInject [[texture(0)]],
                       texture3d<float> history [[texture(1)]],
                       texture3d<float> noise [[texture(2)]],
                       texture2d<float> cityPyramid [[texture(3)]],
                       constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                       constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                       constant AtmosphereParams& a [[buffer(NFBufferIndexPass)]],
                       constant FogPassParams& fp [[buffer(NFBufferIndexPass + 1)]],
                       device const float4* ambientBuf [[buffer(NFBufferIndexPass + 2)]],
                       constant NFLightingResources& lighting [[buffer(NFBufferIndexPass + 3)]],
                       uint3 gid [[thread_position_in_grid]]) {
    uint3 grid = fp.grid.xyz;
    if (any(gid >= grid)) return;
    float range = fp.far.z;
    float3 cam = frame.cameraPosition.xyz;
    float3 fwd = -frame.invView[2].xyz;

    // Jittered sample position inside the froxel: the frame's offset plus a
    // per-column dither so neighbouring columns sample different depths.
    float colDither = atmo_ign(float2(gid.xy) + float2(gid.z * 7u, gid.z * 3u));
    float3 j = float3(fp.jitter.xy, fract(fp.jitter.z + colDither));
    float2 uv = (float2(gid.xy) + 0.5f + (j.xy - 0.5f) * 0.6f) / float2(grid.xy);
    float depth = nf_fog_slice_depth((float(gid.z) + j.z) / float(grid.z), range);
    float3 dir = fog_ray(uv, frame);
    float cosV = max(dot(dir, fwd), 1e-3f);
    float3 P = cam + dir * (depth / cosV);

    // Temporal reprojection of the froxel centre into last frame's grid. Done first, so that a
    // froxel whose turn it is to skip (half rate) is lit anyway when it has no usable history.
    float4 h = 0.0f;
    bool haveHistory = false;
    if ((fp.grid.w & FogFlagHistoryValid) != 0u) {
        float2 cuv = (float2(gid.xy) + 0.5f) / float2(grid.xy);
        float cdepth = nf_fog_slice_depth((float(gid.z) + 0.5f) / float(grid.z), range);
        float3 cdir = fog_ray(cuv, frame);
        float3 C = cam + cdir * (cdepth / max(dot(cdir, fwd), 1e-3f));
        float4 prev = frame.prevViewProjNoJitter * float4(C, 1.0f);
        float prevDepth = -(frame.prevView * float4(C, 1.0f)).z;
        if (prev.w > 1e-4f && prevDepth > 0.0f) {
            float2 puv = nf_ndc_to_uv(prev.xy / prev.w);
            float pw = nf_fog_slice_coord(prevDepth, range);
            float3 tc = float3(puv, pw);
            if (all(tc >= 0.0f) && all(tc <= 1.0f) && prevDepth < range) {
                h = history.sample(fog_linear_clamp, tc, level(0));
                // A NaN/Inf that got into the history would stay there for
                // good: drop such a history sample (bit test, as fast math
                // may fold isfinite()).
                bool4 finite = (as_type<uint4>(h) & 0x7f800000u) != 0x7f800000u;
                haveHistory = all(finite);
            }
        }
    }
    // Half rate: alternate slabs of four depth slices skip the lighting and keep their history.
    // Slabs of four match the 4x4x4 threadgroups, so whole SIMD groups skip; a finer checkerboard
    // saved nothing, because half the threads of every group still did the work.
    bool halfRate = (fp.grid.w & FogFlagHalfRate) != 0u;
    if (halfRate && haveHistory && (((gid.z >> 2) + frame.frameIndex) & 1u) != 0u) {
        outInject.write(h, gid);
        return;
    }

    float sigmaT = fog_density(P, a, noise);
    float3 sigmaS = sigmaT * a.fogAlbedo.rgb;
    float3 Lin = 0.0f;   // phase-weighted incoming radiance (nits)
    if (sigmaT > 1e-8f) {
        bool lit = (fp.grid.w & FogFlagLighting) != 0u;
        // Moon and sun. The cascades follow whichever of them is the
        // directional light (NF_SCENE_FLAG_SUN_KEY); that one gets their
        // shadow visibility (tinted by glass), the other none.
        float3 vis = lit ? fog_moon_visibility(lighting, P) : float3(1.0f);
        bool sunKey = (scene.uniforms->flags & NF_SCENE_FLAG_SUN_KEY) != 0u;
        Lin += a.moonGround.rgb * atmo_fog_phase(a, dot(a.moonDir.xyz, dir)) * (sunKey ? float3(1.0f) : vis);
        if (a.sunE.w > 0.0f) {
            Lin += a.sunGround.rgb * atmo_fog_phase(a, dot(a.sunDir.xyz, dir)) * (sunKey ? vis : float3(1.0f));
        }
        // Local lights of this froxel's cluster.
        uint2 range2 = lit ? fog_cluster_lights(lighting, uv, depth) : uint2(0u);
        bool rt = (fp.grid.w & FogFlagRayTracedShadows) != 0u;
        for (uint k = 0; k < range2.y; ++k) {
            uint li = lighting.clusterIndices[range2.x + k];
            if (li >= scene.uniforms->areaLightCount) continue;
            // Reject lights out of range from their position and size alone,
            // before loading the whole light record. The range is measured
            // from the emitting shape, so add the shape's half diagonal (rect),
            // radius, or half length plus radius (tube): no point within reach
            // is further from the centre than that.
            float4 lp = scene.areaLights[li].position;
            float3 toL = lp.xyz - P;
            float d2 = dot(toL, toL);
            float reach = lp.w + length(float2(scene.areaLights[li].right.w, scene.areaLights[li].up.w));
            if (d2 >= max(reach * reach, lp.w * lp.w * 1.5f + 4.0f)) continue;
            NFAreaLight light = scene.areaLights[li];
            if ((light.flags & NFLightFlagVolumetric) == 0u) continue;
            float3 L;
            float3 E = fog_light_illuminance(light, P, L);
            if (all(E <= 0.0f)) continue;
            float3 v = fog_local_visibility(lighting, light, scene, P, L, sqrt(d2), rt);
            Lin += E * atmo_fog_phase(a, dot(L, dir)) * v;
        }
        // The city below: emissive surfaces at distance, as an upward sheet plus
        // the lamps' sideways light (worked out once at the camera, fog_ambient).
        Lin += ambientBuf[1].rgb * atmo_hemi_phase_from_below(a.fog.w, dir.y) + ambientBuf[2].rgb * atmo_ring_phase(a.fog.w, dir.y);
        // Sky light from above (isotropic over the upper hemisphere).
        Lin += ambientBuf[0].rgb * 0.5f;
    }
    float4 current = float4(sigmaS * Lin, sigmaT);
    // At half rate a froxel is lit every second frame: blend in twice as strongly (weight squared),
    // so the fog follows a change in the light as fast as at full rate.
    float keepHistory = halfRate ? fp.jitter.w * fp.jitter.w : fp.jitter.w;
    float4 result = haveHistory ? mix(current, h, keepHistory) : current;
    outInject.write(result, gid);
}

kernel void fog_integrate(texture3d<float> inject [[texture(0)]],
                          texture3d<float, access::write> fogVolume [[texture(1)]],
                          constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                          constant FogPassParams& fp [[buffer(NFBufferIndexPass + 1)]],
                          uint2 gid [[thread_position_in_grid]]) {
    uint3 grid = fp.grid.xyz;
    if (any(gid >= grid.xy)) return;
    float range = fp.far.z;
    float2 uv = (float2(gid) + 0.5f) / float2(grid.xy);
    float3 dir = fog_ray(uv, frame);
    float cosV = max(dot(dir, -frame.invView[2].xyz), 1e-3f);
    float3 L = 0.0f;
    float T = 1.0f;
    float d0 = 0.0f;
    for (uint z = 0; z < grid.z; ++z) {
        float d1 = nf_fog_slice_depth(float(z + 1u) / float(grid.z), range);
        float len = (d1 - d0) / cosV;
        float4 s = inject.read(uint3(gid, z));
        float sigmaT = max(s.a, 1e-9f);
        float sampleT = exp(-sigmaT * len);
        L += T * (s.rgb - s.rgb * sampleT) / sigmaT;
        T *= sampleT;
        fogVolume.write(float4(L, T), uint3(gid, z));
        d0 = d1;
    }
}

// Half-resolution raymarch beyond the froxel grid.
kernel void fog_far_march(depth2d<float, access::read> depth [[texture(0)]],
                          texture2d<float> cityPyramid [[texture(1)]],
                          texture2d<float, access::write> outScatter [[texture(2)]],
                          texture2d<float, access::write> outTransmittance [[texture(3)]],
                          constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                          constant AtmosphereParams& a [[buffer(NFBufferIndexPass)]],
                          constant FogPassParams& fp [[buffer(NFBufferIndexPass + 1)]],
                          device const float4* ambientBuf [[buffer(NFBufferIndexPass + 2)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (any(gid >= uint2(fp.sizes.xy))) return;
    float range = fp.far.z;
    // Representative depth of the 2x2 block: alternate nearest and farthest in
    // a checkerboard, so the upsample finds a match on both sides of an edge.
    uint2 rs = uint2(fp.sizes.zw);
    float zmin = 1e30f, zmax = 0.0f;
    for (uint k = 0; k < 4u; ++k) {
        uint2 p = min(gid * 2u + uint2(k & 1u, k >> 1u), rs - 1u);
        float z = nf_linear_depth(depth.read(p), frame);
        zmin = min(zmin, z);
        zmax = max(zmax, z);
    }
    float z = ((gid.x + gid.y) & 1u) != 0u ? zmax : zmin;
    bool sky = z >= NF_SKY_LINEAR_DEPTH * 0.5f;

    float2 uv = (float2(gid) + 0.5f) / fp.sizes.xy;
    float3 dir = fog_ray(uv, frame);
    float3 fwd = -frame.invView[2].xyz;
    float cosV = max(dot(dir, fwd), 1e-3f);
    float3 cam = frame.cameraPosition.xyz;

    float endDepth = sky ? a.fogFar.x * cosV : z;
    if (endDepth <= range || (fp.grid.w & FogFlagFarEnabled) == 0u) {
        outScatter.write(float4(0.0f, 0.0f, 0.0f, sky ? -max(endDepth, range) : max(endDepth, range)), gid);
        outTransmittance.write(float4(1.0f), gid);
        return;
    }
    float t0 = range / cosV;
    float t1 = endDepth / cosV;
    if (sky) {
        // Sky: stop where the ray leaves the fog for good (the air above is in the sky LUT).
        float ceiling = atmo_fog_ceiling(a);
        if (dir.y > 1e-4f) t1 = min(t1, max((ceiling - cam.y) / dir.y, t0 * 1.001f));
    }
    int steps = int(fp.far.x);
    float jitter = fract(atmo_ign(float2(gid)) + 0.61803398875f * float(frame.frameIndex % 64u));
    float ratio = t1 / t0;
    float3 L = 0.0f, T = 1.0f;
    float3 ambient = ambientBuf[0].rgb * 0.5f;
    float cosMoon = dot(a.moonDir.xyz, dir);
    float cosSun = dot(a.sunDir.xyz, dir);
    float fogPhaseMoon = atmo_fog_phase(a, cosMoon);
    float fogPhaseSun = atmo_fog_phase(a, cosSun);
    float pR = atmo_rayleigh_phase(cosMoon), pM = atmo_cs_phase(cosMoon, a.mieExtinction.w);
    // The sun's air phases, as the sky-view LUT uses them (Rayleigh, Cornette-Shanks Mie).
    bool sunOn = a.sunE.w > 0.0f;
    float pRSun = atmo_rayleigh_phase(cosSun), pMSun = atmo_cs_phase(cosSun, a.mieExtinction.w);
    float hemiFog = atmo_hemi_phase_from_below(a.fog.w, dir.y);
    float hemiMie = atmo_hemi_phase_from_below(a.mieExtinction.w, dir.y);
    float ringFog = atmo_ring_phase(a.fog.w, dir.y);
    float ringMie = atmo_ring_phase(a.mieExtinction.w, dir.y);
    // Geometric steps: each boundary is the previous one times q.
    float q = pow(ratio, 1.0f / float(steps));
    float qj = pow(q, jitter);
    float ta = t0;
    AtmoCityLight city = { float3(0.0f), float3(0.0f) };
    for (int i = 0; i < steps; ++i) {
        float tb = ta * q;
        float t = ta * qj;
        float dt = tb - ta;
        ta = tb;
        float3 P = cam + dir * t;
        // Fog.
        float sigmaFog = atmo_fog_extinction(a, P.y);
        // The city light changes slowly along the ray: look it up on every
        // second step (at that step's position) and reuse it on the next.
        if ((i & 1) == 0) city = atmo_city_light(cityPyramid, a, P);
        float3 S = sigmaFog * a.fogAlbedo.rgb * (a.moonGround.rgb * fogPhaseMoon + city.up * hemiFog + city.side * ringFog + ambient);
        if (sunOn) S += sigmaFog * a.fogAlbedo.rgb * a.sunGround.rgb * fogPhaseSun;
        float3 ext = float3(sigmaFog);
        if (!sky) {
            // The air between the camera and distant geometry (aerial
            // perspective). The sky LUT already holds it for sky pixels.
            AtmoMedium m = atmo_medium(a, atmo_altitude_km(a, P.y));
            float3 sR = m.scatterR * 0.001f, sM = m.scatterM * 0.001f;
            S += a.moonGround.rgb * (sR * pR + sM * pM) + city.up * (sR * 0.5f + sM * hemiMie)
               + city.side * (sR * atmo_ring_phase_rayleigh(dir.y) + sM * ringMie) + (sR + sM) * ambient;
            if (sunOn) S += a.sunGround.rgb * (sR * pRSun + sM * pMSun);
            ext += m.extinction * 0.001f;
        }
        ext = max(ext, float3(1e-9f));
        float3 sampleT = exp(-ext * dt);
        L += T * (S - S * sampleT) / ext;
        T *= sampleT;
    }
    outScatter.write(float4(L, sky ? -endDepth : endDepth), gid);
    outTransmittance.write(float4(T, dot(T, float3(0.2126f, 0.7152f, 0.0722f))), gid);
}

kernel void fog_far_temporal(texture2d<float> rawScatter [[texture(0)]],
                             texture2d<float> rawTransmittance [[texture(1)]],
                             texture2d<float> histScatter [[texture(2)]],
                             texture2d<float> histTransmittance [[texture(3)]],
                             texture2d<float, access::write> outScatter [[texture(4)]],
                             texture2d<float, access::write> outTransmittance [[texture(5)]],
                             constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                             constant FogPassParams& fp [[buffer(NFBufferIndexPass + 1)]],
                             uint2 gid [[thread_position_in_grid]]) {
    int2 size = int2(fp.sizes.xy);
    if (any(int2(gid) >= size)) return;
    float4 s = rawScatter.read(gid);
    float4 t = rawTransmittance.read(gid);
    float3 slo = s.rgb, shi = s.rgb, tlo = t.rgb, thi = t.rgb;
    for (int y = -1; y <= 1; ++y)
        for (int x = -1; x <= 1; ++x) {
            uint2 q = uint2(clamp(int2(gid) + int2(x, y), int2(0), size - 1));
            float4 ns = rawScatter.read(q);
            // Only neighbours on the same surface (or also sky) bound the history.
            if ((ns.a < 0.0f) != (s.a < 0.0f) || abs(ns.a - s.a) > 0.1f * abs(s.a)) continue;
            float4 nt = rawTransmittance.read(q);
            slo = min(slo, ns.rgb); shi = max(shi, ns.rgb);
            tlo = min(tlo, nt.rgb); thi = max(thi, nt.rgb);
        }
    float4 rs = s, rt = t;
    if ((fp.grid.w & FogFlagFarHistoryValid) != 0u) {
        float2 uv = (float2(gid) + 0.5f) / fp.sizes.xy;
        float3 dir = fog_ray(uv, frame);
        float cosV = max(dot(dir, -frame.invView[2].xyz), 1e-3f);
        float3 P = frame.cameraPosition.xyz + dir * (abs(s.a) / cosV);
        float4 prev = frame.prevViewProjNoJitter * float4(P, 1.0f);
        if (prev.w > 1e-4f) {
            float2 puv = nf_ndc_to_uv(prev.xy / prev.w);
            if (all(puv >= 0.0f) && all(puv <= 1.0f)) {
                // The histories cover last frame's half-size region.
                float2 huv = nf_region_uv(puv, nf_prev_render_valid(0.5f, frame), histScatter);
                float4 hs = histScatter.sample(fog_linear_clamp, huv, level(0));
                float4 ht = histTransmittance.sample(fog_linear_clamp, huv, level(0));
                // Reject history from another surface (disocclusion).
                float prevDepth = -(frame.prevView * float4(P, 1.0f)).z;
                bool sameKind = (hs.a < 0.0f) == (s.a < 0.0f);
                float w = sameKind && abs(abs(hs.a) - prevDepth) < 0.1f * prevDepth ? fp.far.y : 0.0f;
                hs.rgb = clamp(hs.rgb, slo, shi);
                ht.rgb = clamp(ht.rgb, tlo, thi);
                rs.rgb = mix(s.rgb, hs.rgb, w);
                rt.rgb = mix(t.rgb, ht.rgb, w);
            }
        }
    }
    outScatter.write(float4(rs.rgb, s.a), gid);
    outTransmittance.write(float4(rt.rgb, dot(rt.rgb, float3(0.2126f, 0.7152f, 0.0722f))), gid);
}

kernel void fog_composite(depth2d<float, access::read> depth [[texture(0)]],
                          texture3d<float> fogVolume [[texture(1)]],
                          texture2d<float> farScatter [[texture(2)]],
                          texture2d<float> farTransmittance [[texture(3)]],
                          texture2d<float> cloudLayer [[texture(4)]],
                          texture2d<float, access::read_write> sceneColor [[texture(5)]],
                          texture2d<float, access::write> debugOut [[texture(6)]],
                          texture2d<float> cloudLayerDepth [[texture(7)]],
                          constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                          constant FogPassParams& fp [[buffer(NFBufferIndexPass + 1)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    float d = depth.read(gid);
    float z = nf_linear_depth(d, frame);
    bool sky = d <= 0.0f;
    float range = fp.far.z;
    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float3 c = sceneColor.read(gid).rgb;

    // Clouds: depth-aware upsample of the quarter-resolution cloud layer.
    // Each trace texel knows the scene depth it was traced against; texels
    // traced against the same surface (or sky) get the weight, so clouds
    // neither leak onto silhouettes nor leave holes beside them.
    if ((fp.grid.w & FogFlagClouds) != 0u) {
        float2 csize = nf_render_valid(1.0f / fp.far.w, frame);   // valid region of the cloud layer
        float2 p = uv * csize - 0.5f;
        int2 i0 = int2(floor(p));
        float2 f = p - floor(p);
        float4 sum = 0.0f;
        float wsum = 0.0f, distSum = 0.0f;
        float4 nearest = float4(0.0f, 0.0f, 0.0f, 1.0f);
        float nearestDist = 0.0f, bestErr = 1e30f;
        for (int k = 0; k < 4; ++k) {
            int2 o = int2(k & 1, k >> 1);
            uint2 q = uint2(clamp(i0 + o, int2(0), int2(csize) - 1));
            float2 cd = cloudLayerDepth.read(q).xy;
            float4 col = cloudLayer.read(q);
            float bw = (o.x ? f.x : 1.0f - f.x) * (o.y ? f.y : 1.0f - f.y);
            float err = abs(cd.y - z) / max(min(cd.y, z), 1.0f);
            float w = bw / (1e-3f + err * 20.0f);
            sum += col * w; distSum += cd.x * w; wsum += w;
            if (err < bestErr) { bestErr = err; nearest = col; nearestDist = cd.x; }
        }
        float4 cloud = wsum > 1e-4f ? sum / wsum : nearest;
        float cloudDist = wsum > 1e-4f ? distSum / wsum : nearestDist;
        if (!sky) {
            // Geometry in front of the clouds hides them.
            float3 dir = nf_view_ray(uv, frame);
            float dist = z / max(dot(dir, -frame.invView[2].xyz), 1e-3f);
            if (dist < cloudDist) cloud = float4(0.0f, 0.0f, 0.0f, 1.0f);
        }
        c = c * saturate(cloud.a) + max(cloud.rgb, 0.0f);
    }

    float4 nearFog = nf_sample_fog(fogVolume, uv, z, range);

    // Far fog: depth-aware upsample of the half-resolution march.
    float3 farS = 0.0f, farT = 1.0f;
    if (z > range) {
        float2 p = uv * fp.sizes.xy - 0.5f;
        int2 i0 = int2(floor(p));
        float2 f = p - floor(p);
        int2 size = int2(fp.sizes.xy);
        float target = z;
        float wsum = 0.0f;
        float3 ss = 0.0f, ts = 0.0f;
        float bestErr = 1e30f;
        float3 bestS = 0.0f, bestT = 1.0f;
        for (int k = 0; k < 4; ++k) {
            int2 o = int2(k & 1, k >> 1);
            uint2 q = uint2(clamp(i0 + o, int2(0), size - 1));
            float4 s = farScatter.read(q);
            float4 t = farTransmittance.read(q);
            float bw = (o.x ? f.x : 1.0f - f.x) * (o.y ? f.y : 1.0f - f.y);
            // Sky texels store their end depth negated: match sky to sky.
            bool texSky = s.a < 0.0f;
            float err = sky ? (texSky ? 0.0f : 1.0f) : (texSky ? 1.0f : abs(s.a - target) / max(target, 1.0f));
            float w = bw / (1e-3f + err * 30.0f);
            ss += s.rgb * w; ts += t.rgb * w; wsum += w;
            if (err < bestErr) { bestErr = err; bestS = s.rgb; bestT = t.rgb; }
        }
        if (wsum > 1e-3f) { farS = ss / wsum; farT = ts / wsum; }
        else { farS = bestS; farT = bestT; }
    }

    float3 outC = nearFog.rgb + nearFog.a * (farS + farT * c);
    sceneColor.write(float4(outC, 1.0f), gid);

    if ((fp.grid.w & FogFlagDebug) != 0u) {
        float3 inscatter = nearFog.rgb + nearFog.a * farS;
        float T = nearFog.a * dot(farT, float3(0.2126f, 0.7152f, 0.0722f));
        float3 v = uv.x < 0.5f ? inscatter * frame.exposure : float3(T);
        debugOut.write(float4(v, 1.0f), gid);
    }
}
