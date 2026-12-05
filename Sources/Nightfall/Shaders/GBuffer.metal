// GBuffer.metal — GBufferPass: opaque and alpha-tested scene geometry into the
// contract G-buffer, plus motion vectors. Stage 1 of the article.
//
// Vertex pulling from the shared vertex buffer; per-draw NFDrawData at
// NFBufferIndexPass. Motion vectors are un-jittered, in uv units,
// current - previous; sky pixels get camera-rotation motion from a fullscreen
// pass that only touches pixels still at depth 0.

#include "SceneAccess.h"
#include "Fullscreen.h"

struct GBufferVaryings {
    float4 position [[position]];
    float3 normal;
    float4 tangent;
    float2 uv;
    float4 color;
    float4 clipCurrent;    // un-jittered
    float4 clipPrevious;   // un-jittered, previous frame
};

vertex GBufferVaryings gbuffer_vertex(uint vid [[vertex_id]],
                                      constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                      constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                      constant NFDrawData& draw [[buffer(NFBufferIndexPass)]]) {
    // vid already includes the submesh's base vertex.
    NFVertex v = scene.vertices[vid];
    NFInstance inst = scene.instances[draw.instanceIndex];
    float4 world = inst.modelMatrix * float4(v.position, 1.0f);
    float4 prevWorld = inst.prevModelMatrix * float4(v.position, 1.0f);
    float3x3 nm = float3x3(inst.normalMatrix[0].xyz, inst.normalMatrix[1].xyz, inst.normalMatrix[2].xyz);
    float3x3 m3 = float3x3(inst.modelMatrix[0].xyz, inst.modelMatrix[1].xyz, inst.modelMatrix[2].xyz);

    GBufferVaryings out;
    out.position = frame.viewProj * world;
    out.clipCurrent = frame.viewProjNoJitter * world;
    out.clipPrevious = frame.prevViewProjNoJitter * prevWorld;
    out.normal = nm * v.normal;
    // A mirrored instance flips the bitangent (cross(n, t) changes sign under
    // a negative-determinant transform; the tangent-space normal must not).
    out.tangent = float4(m3 * v.tangent.xyz, v.tangent.w * nf_handedness(m3));
    out.uv = v.uv0;
    out.color = nf_unpack_rgba8(v.color);
    return out;
}

struct GBufferOut {
    float4 albedo   [[color(0)]];
    float4 normal   [[color(1)]];
    float4 material [[color(2)]];
    float4 emissive [[color(3)]];
    float4 velocity [[color(4)]];
};

fragment GBufferOut gbuffer_fragment(GBufferVaryings in [[stage_in]],
                                     bool frontFacing [[front_facing]],
                                     constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                     constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                     constant NFDrawData& draw [[buffer(NFBufferIndexPass)]]) {
    NFMaterial m = scene.materials[draw.materialIndex];
    NFSurface s = nf_eval_material(scene, m, in.uv, in.color, -1.0f, dfdx(in.uv), dfdy(in.uv));
    if (m.alphaMode == NFAlphaModeMask && s.opacity < m.alphaCutoff) discard_fragment();

    float3 n = normalize(in.normal);
    float4 t = in.tangent;
    if (!frontFacing) { n = -n; }   // double-sided materials
    n = nf_apply_normal_map(n, t, s.tangentNormal);

    float2 uvCurrent = nf_ndc_to_uv(in.clipCurrent.xy / in.clipCurrent.w);
    float2 uvPrevious = nf_ndc_to_uv(in.clipPrevious.xy / in.clipPrevious.w);

    GBufferOut out;
    out.albedo = float4(s.albedo, float(s.shadingModel) / 255.0f);
    out.normal = float4(nf_oct_encode(n), 0.0f, 0.0f);
    uint flags = draw.flags;
    if ((m.flags & NFMaterialFlagPlanarMirror) != 0u) flags |= NFGBufferFlagPlanarMirror;
    out.material = float4(s.roughness, s.metallic, s.occlusion, float(flags) / 255.0f);
    out.emissive = float4(s.emissive, 0.0f);
    out.velocity = float4(uvCurrent - uvPrevious, 0.0f, 0.0f);
    return out;
}

// Motion of sky pixels (depth still 0): reproject the view direction at
// infinity with last frame's un-jittered matrix. Drawn with depth test
// `equal` against the cleared value 0, writing only the velocity attachment.
struct SkyVelocityOut {
    float4 velocity [[color(4)]];
};

fragment SkyVelocityOut gbuffer_sky_velocity(NFFullscreenVaryings in [[stage_in]],
                                             constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]]) {
    float2 ndc = nf_uv_to_ndc(in.uv) - frame.jitter;           // un-jittered position of this pixel
    float4 dir = frame.invViewProjNoJitter * float4(ndc, 0.0f, 1.0f);   // homogeneous point at infinity
    float4 prev = frame.prevViewProjNoJitter * dir;
    float2 prevNdc = prev.xy / prev.w;
    SkyVelocityOut out;
    out.velocity = float4(nf_ndc_to_uv(ndc) - nf_ndc_to_uv(prevNdc), 0.0f, 0.0f);
    return out;
}
