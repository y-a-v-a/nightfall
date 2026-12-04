// Shadow.metal — ShadowPass. Stage 2 of the article.
//
// Draws shadow casters into depth maps (moon cascades and the local-light
// atlas, reverse-Z, compare `greater`) and translucent casters into the tint
// maps. Sampling (PCSS) lives in Shadows.h.
//
//   shadow_position_vertex                    opaque casters, depth only (packed positions)
//   shadow_depth_vertex                       same from the full vertex (kept for other users)
//   shadow_caster_vertex + shadow_alpha_fragment   alpha-tested casters
//   shadow_caster_vertex + shadow_tint_fragment    translucent casters: their
//       transmission tint, multiplied into the tint map (blend: src * dst)

#include "SceneAccess.h"

struct ShadowDepthParams {
    float4x4 viewProj;
};

vertex float4 shadow_depth_vertex(uint vid [[vertex_id]],
                                  constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                  constant NFDrawData& draw [[buffer(NFBufferIndexPass)]],
                                  constant ShadowDepthParams& params [[buffer(NFBufferIndexPass + 1)]]) {
    NFVertex v = scene.vertices[vid];
    NFInstance inst = scene.instances[draw.instanceIndex];
    return params.viewProj * (inst.modelMatrix * float4(v.position, 1.0f));
}

// Cheapest depth-only path: packed float3 positions (ShadowGeometry, same
// vertex numbering as the scene's vertex buffer) and one combined
// view-projection * model matrix per draw. No scene or instance fetch.
vertex float4 shadow_position_vertex(uint vid [[vertex_id]],
                                     constant float4x4& mvp [[buffer(NFBufferIndexPass)]],
                                     const device packed_float3* positions [[buffer(NFBufferIndexPass + 2)]]) {
    return mvp * float4(float3(positions[vid]), 1.0f);
}

// Clears the current viewport (one atlas tile): a full-viewport triangle at
// depth 0 (reverse-Z "nothing"), drawn with depth compare `always`.
vertex float4 shadow_clear_vertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    return float4(p * 2.0f - 1.0f, 0.0f, 1.0f);
}

// Clears a tint tile to white (lets all light through).
fragment float4 shadow_clear_tint_fragment(float4 position [[position]]) {
    return float4(1.0f);
}

struct ShadowVaryings {
    float4 position [[position]];
    float2 uv;
    float4 color;
    uint material [[flat]];
};

vertex ShadowVaryings shadow_caster_vertex(uint vid [[vertex_id]],
                                           constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                           constant NFDrawData& draw [[buffer(NFBufferIndexPass)]],
                                           constant ShadowDepthParams& params [[buffer(NFBufferIndexPass + 1)]]) {
    NFVertex v = scene.vertices[vid];
    NFInstance inst = scene.instances[draw.instanceIndex];
    ShadowVaryings out;
    out.position = params.viewProj * (inst.modelMatrix * float4(v.position, 1.0f));
    out.uv = v.uv0;
    out.color = nf_unpack_rgba8(v.color);
    out.material = draw.materialIndex;
    return out;
}

fragment void shadow_alpha_fragment(ShadowVaryings in [[stage_in]],
                                    constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    NFMaterial m = scene.materials[in.material];
    float alpha = m.baseColor.a * in.color.a * nf_sample_scene_texture(scene, m.baseColorTexture, in.uv, float4(1.0f)).a;
    if (alpha < m.alphaCutoff) discard_fragment();
}

// Fraction of light a translucent surface lets through, per channel: the
// transmission tint where the material transmits, otherwise 1 - opacity.
fragment float4 shadow_tint_fragment(ShadowVaryings in [[stage_in]],
                                     constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    NFMaterial m = scene.materials[in.material];
    float4 base = m.baseColor * in.color * nf_sample_scene_texture(scene, m.baseColorTexture, in.uv, float4(1.0f));
    float3 opaqueTransmission = float3(1.0f - saturate(base.a));
    float3 tint = mix(opaqueTransmission, saturate(m.transmission.rgb), saturate(m.transmission.a));
    return float4(tint, 1.0f);
}
