// SceneAccess.h — reading scene data from the NFSceneResources argument buffer:
// vertices of a triangle, materials, the texture table, procedural windows.
// Owner: foundation. Used by the G-buffer, ray-tracing hit shading and
// anything else that shades scene surfaces.

#ifndef NF_SCENE_ACCESS_H
#define NF_SCENE_ACCESS_H

#include "Common.h"

// Samples entry `index` of the scene texture table (bilinear, repeat, mips).
// `index` < 0 returns `fallback`.
inline float4 nf_sample_scene_texture(constant NFSceneResources& scene, int index, float2 uv, float4 fallback) {
    if (index < 0) return fallback;
    return scene.textures[index].texture.sample(nf_linear_repeat, uv);
}

// Same with an explicit mip level (ray tracing has no derivatives).
inline float4 nf_sample_scene_texture_level(constant NFSceneResources& scene, int index, float2 uv, float lod, float4 fallback) {
    if (index < 0) return fallback;
    return scene.textures[index].texture.sample(nf_linear_repeat, uv, level(lod));
}

// A material evaluated at one surface point.
struct NFSurface {
    float3 albedo;
    float opacity;
    float roughness;
    float metallic;
    float occlusion;
    float3 emissive;          // nits
    float3 tangentNormal;     // tangent-space normal (0,0,1 when no normal map)
    uint shadingModel;
};

// Shifts a lamp colour along the black-body line by `dMired` (1/K, warmer when
// positive) and keeps its luminance. Wien's approximation: a black body's
// radiance at wavelength λ goes as exp(-c2 / (λ T)), so changing 1/T by d
// multiplies each channel by exp(-c2/λ · d). The constants are c2 = 1.4388e-2 m·K
// over rough effective wavelengths of the linear Rec.709 primaries (600, 550, 465 nm).
inline float3 nf_shift_mired(float3 color, float dMired) {
    float3 tinted = color * exp(-float3(23980.0f, 26160.0f, 30940.0f) * dMired);
    return tinted * (nf_luminance(color) / max(nf_luminance(tinted), 1e-6f));
}

// Procedural lit windows on facades (Material.proceduralWindows).
// uv is in metres (v up). Returns emitted luminance and darkens the frame/glass in albedo.
//
// Which windows are lit depends only on the cell's hash, as before. Each lit
// window is then its own room:
//   - brightness spread evenly in log between 0.2x and 2x (rooms differ in lamps,
//     wall colour and how deep the room is),
//   - colour moved along the black-body line by up to ±55 mired around the
//     material's colour (a 2700 K material gives 2400–3100 K bulbs),
//   - an open room is brighter at the top (the lit ceiling) and darker near the
//     frame (the window reveal), and some show a lamp as a soft bright spot;
//   - about a fifth have the curtains closed (dim, uniform, warmer) and some have
//     them half drawn,
//   - about one in twenty is lit only by a TV: dim and blue.
// The factors are scaled so that the average lit window still has the
// material's luminance (`windowEmission`, nits).
inline float3 nf_procedural_windows(NFMaterial m, float2 uv, thread float3& albedo, thread float& roughness) {
    float2 cells = uv * m.windowParams.xy;
    float2 cell = floor(cells);
    float2 f = fract(cells);
    float frame = m.windowEmission.w * 0.5f;
    float2 q = (f - frame) / max(1.0f - 2.0f * frame, 1e-3f);   // 0..1 across the glass
    bool inWindow = all(q > 0.0f) && all(q < 1.0f);
    if (!inWindow) return float3(0.0f);
    uint h = nf_hash(uint3(uint(int(cell.x) + 65536), uint(int(cell.y) + 65536), uint(m.windowParams.w * 977.0f)));
    float r = float(h & 0xFFFFu) / 65535.0f;
    albedo *= 0.25f;
    roughness = 0.05f;
    if (r > m.windowParams.z) return float3(0.0f);

    uint h2 = nf_hash(uint3(h, 0x51EDu, 0x2701u));
    float uBright = float((h >> 16) & 0xFFu) / 255.0f;
    float uColour = float(h2 & 0xFFu) / 255.0f;
    float uKind = float((h2 >> 8) & 0xFFu) / 255.0f;
    float uA = float((h2 >> 16) & 0xFFu) / 255.0f;
    float uB = float(h2 >> 24) / 255.0f;

    // Log-uniform on [0.2, 2]: mean (2 - 0.2) / ln 10 = 0.78.
    float brightness = exp2(mix(-2.3219f, 1.0f, uBright));
    float dMired = (uColour - 0.5f) * 110e-6f;
    float shape;
    float3 tint = float3(1.0f);
    // An open room: ceiling-bright gradient times the reveal's falloff at the frame.
    float edge = min(min(q.x, 1.0f - q.x), min(q.y, 1.0f - q.y));
    float room = mix(0.7f, 1.25f, q.y) * mix(0.6f, 1.0f, smoothstep(0.0f, 0.18f, edge));
    if (uKind < 0.05f) {
        // TV: a dim cold flicker-free glow, a little brighter low in the room.
        brightness *= 0.35f;
        dMired = -150e-6f;
        tint = float3(0.85f, 0.95f, 1.25f);
        shape = mix(1.15f, 0.85f, q.y);
    } else if (uKind < 0.27f) {
        // Curtains closed: light through fabric, even and warmer.
        shape = 0.45f * mix(0.8f, 1.0f, smoothstep(0.0f, 0.1f, edge));
        dMired += 40e-6f;
    } else if (uKind < 0.41f) {
        // Curtain drawn over part of the window, from one side.
        float split = mix(0.3f, 0.6f, uA);
        float x = uB < 0.5f ? q.x : 1.0f - q.x;
        shape = x < split ? 0.45f : room;
    } else {
        shape = room;
        if (uB > 0.6f) {
            // A lamp in view: a soft spot low in the room.
            float2 lamp = float2(mix(0.2f, 0.8f, uA), mix(0.15f, 0.5f, uB));
            float2 d = q - lamp;
            shape += 0.8f * exp(-dot(d, d) / 0.02f);
        }
    }
    // Mean of brightness x shape over all lit windows: 0.78 from the spread times
    // 0.72 for the mix of rooms above (Monte Carlo; 0.563).
    float3 color = nf_shift_mired(m.windowEmission.rgb, dMired) * tint;
    return color * (brightness * shape / 0.563f);
}

// The procedural windows averaged over one pixel. `uvDx` / `uvDy` are the uv steps to the
// next pixel (screen derivatives). Where a window cell covers fewer than about four pixels,
// four samples spread over the pixel (rotated grid) are averaged. A single sample per pixel
// made far windows blink on and off from frame to frame as the jittered sample moved across
// their edges, and the distant city's buildings shimmered while the camera moved. The
// windows stay sharp dots; the pattern's mean brightness does not change.
inline float3 nf_procedural_windows_filtered(NFMaterial m, float2 uv, float2 uvDx, float2 uvDy,
                                             thread float3& albedo, thread float& roughness) {
    float2 cx = uvDx * m.windowParams.xy, cy = uvDy * m.windowParams.xy;
    float cellsPerPixel = sqrt(length(cx) * length(cy));
    if (cellsPerPixel < 0.25f) return nf_procedural_windows(m, uv, albedo, roughness);
    const float2 offsets[4] = { float2(-0.125f, -0.375f), float2(0.375f, -0.125f), float2(0.125f, 0.375f), float2(-0.375f, 0.125f) };
    float3 e = 0.0f, a = 0.0f;
    float r = 0.0f;
    for (int i = 0; i < 4; ++i) {
        float3 ai = albedo;
        float ri = roughness;
        e += nf_procedural_windows(m, uv + offsets[i].x * uvDx + offsets[i].y * uvDy, ai, ri);
        a += ai; r += ri;
    }
    albedo = a * 0.25f;
    roughness = r * 0.25f;
    return e * 0.25f;
}

// Evaluates a material. `vertexColor` multiplies base colour. Pass lod < 0 to
// use hardware derivatives (raster); ray-tracing callers pass an explicit lod.
// `uvDx` / `uvDy`: the uv steps to the next pixel, from a fragment function's
// screen derivatives; they let the procedural windows average over the pixel.
// Zero (ray hits) samples the windows once.
inline NFSurface nf_eval_material(constant NFSceneResources& scene, NFMaterial m, float2 uv, float4 vertexColor, float lod,
                                  float2 uvDx = float2(0.0f), float2 uvDy = float2(0.0f)) {
    NFSurface s;
    float4 base = m.baseColor * vertexColor;
    float4 orm = float4(1.0f);
    float4 nrm = float4(0.5f, 0.5f, 1.0f, 1.0f);
    float4 emi = float4(1.0f);
    if (lod < 0.0f) {
        base *= nf_sample_scene_texture(scene, m.baseColorTexture, uv, float4(1.0f));
        orm = nf_sample_scene_texture(scene, m.ormTexture, uv, float4(1.0f));
        nrm = nf_sample_scene_texture(scene, m.normalTexture, uv, nrm);
        emi = nf_sample_scene_texture(scene, m.emissiveTexture, uv, float4(1.0f));
    } else {
        base *= nf_sample_scene_texture_level(scene, m.baseColorTexture, uv, lod, float4(1.0f));
        orm = nf_sample_scene_texture_level(scene, m.ormTexture, uv, lod, float4(1.0f));
        nrm = nf_sample_scene_texture_level(scene, m.normalTexture, uv, lod, nrm);
        emi = nf_sample_scene_texture_level(scene, m.emissiveTexture, uv, lod, float4(1.0f));
    }
    s.albedo = base.rgb;
    s.opacity = base.a;
    s.roughness = saturate(m.roughness * orm.g);
    s.metallic = saturate(m.metallic * orm.b);
    s.occlusion = mix(1.0f, orm.r, m.occlusionStrength);
    s.emissive = m.emissive.rgb * emi.rgb;
    float2 txy = (nrm.xy * 2.0f - 1.0f) * m.normalScale;
    s.tangentNormal = normalize(float3(txy, sqrt(saturate(1.0f - dot(txy, txy)))));
    s.shadingModel = m.shadingModel;
    if (s.shadingModel == NFShadingModelRegolith) {
        // No metal and no specular lobe (BRDF.h): fully rough, so every reflection pass
        // (maxRoughness) leaves it alone and nothing treats it as a dielectric mirror.
        s.metallic = 0.0f;
        s.roughness = 1.0f;
    }
    if ((m.flags & NFMaterialFlagProceduralWindows) != 0u) {
        s.emissive += nf_procedural_windows_filtered(m, uv, uvDx, uvDy, s.albedo, s.roughness);
    }
    return s;
}

// +1 for a transform that keeps handedness, -1 for a mirrored one (negative
// determinant). Multiply bitangent signs and winding-derived normals by it.
inline float nf_handedness(float3x3 m) {
    return determinant(m) < 0.0f ? -1.0f : 1.0f;
}

// Interpolated vertex attributes of one triangle, in world space.
struct NFSurfaceHit {
    float3 position;          // world
    float3 normal;            // world, interpolated, unit
    float3 geometricNormal;   // world, from the triangle winding (front side), unit
    float4 tangent;           // world xyz, w = bitangent sign
    float2 uv;
    float4 color;
    uint materialIndex;
    uint instanceIndex;
};

// Fetches and interpolates triangle `primitive` of geometry `geometry` (submesh)
// of instance `instanceIndex`. `bary` are the barycentrics of vertices 1 and 2.
inline NFSurfaceHit nf_fetch_surface(constant NFSceneResources& scene, uint instanceIndex, uint geometry, uint primitive, float2 bary) {
    NFInstance inst = scene.instances[instanceIndex];
    NFSubmesh sub = scene.submeshes[inst.firstSubmesh + geometry];
    uint base = sub.indexOffset + primitive * 3u;
    NFVertex v0 = scene.vertices[sub.vertexOffset + scene.indices[base + 0]];
    NFVertex v1 = scene.vertices[sub.vertexOffset + scene.indices[base + 1]];
    NFVertex v2 = scene.vertices[sub.vertexOffset + scene.indices[base + 2]];
    float3 w = float3(1.0f - bary.x - bary.y, bary.x, bary.y);

    float3 p = v0.position * w.x + v1.position * w.y + v2.position * w.z;
    float3 n = v0.normal * w.x + v1.normal * w.y + v2.normal * w.z;
    float4 t = v0.tangent * w.x + v1.tangent * w.y + v2.tangent * w.z;
    float3x3 normalMatrix = float3x3(inst.normalMatrix[0].xyz, inst.normalMatrix[1].xyz, inst.normalMatrix[2].xyz);
    float3x3 model3 = float3x3(inst.modelMatrix[0].xyz, inst.modelMatrix[1].xyz, inst.modelMatrix[2].xyz);

    NFSurfaceHit hit;
    hit.position = (inst.modelMatrix * float4(p, 1.0f)).xyz;
    hit.normal = normalize(normalMatrix * n);
    float3 gw0 = (inst.modelMatrix * float4(v0.position, 1.0f)).xyz;
    float3 gw1 = (inst.modelMatrix * float4(v1.position, 1.0f)).xyz;
    float3 gw2 = (inst.modelMatrix * float4(v2.position, 1.0f)).xyz;
    // A mirrored instance (negative determinant) reverses the winding in
    // world space: flip the cross product back to the mesh's front side, and
    // the bitangent sign with it (the G-buffer does the same, GBuffer.metal).
    float mirror = nf_handedness(model3);
    hit.geometricNormal = normalize(cross(gw1 - gw0, gw2 - gw0)) * mirror;
    hit.tangent = float4(normalize(model3 * t.xyz), (t.w >= 0.0f ? 1.0f : -1.0f) * mirror);
    hit.uv = v0.uv0 * w.x + v1.uv0 * w.y + v2.uv0 * w.z;
    hit.color = nf_unpack_rgba8(v0.color) * w.x + nf_unpack_rgba8(v1.color) * w.y + nf_unpack_rgba8(v2.color) * w.z;
    hit.materialIndex = scene.instanceMaterials[inst.materialOffset + geometry];
    hit.instanceIndex = instanceIndex;
    return hit;
}

// Tangent-space normal -> world, given an interpolated normal and tangent.
// A tangent (nearly) parallel to the normal, or zero, has no usable direction
// once orthogonalised: an arbitrary basis around n is used instead of a NaN.
inline float3 nf_apply_normal_map(float3 n, float4 tangent, float3 tangentNormal) {
    float3 t = tangent.xyz - n * dot(n, tangent.xyz);
    float tl = dot(t, t);
    if (!(tl > 1e-10f)) {
        float3 b0;
        nf_basis(n, t, b0);
    } else {
        t *= rsqrt(tl);
    }
    float3 b = cross(n, t) * tangent.w;
    return normalize(t * tangentNormal.x + b * tangentNormal.y + n * tangentNormal.z);
}

#endif // NF_SCENE_ACCESS_H
