import Metal

/// Stage 5 of the article: physically based night sky.
///
/// - Transmittance (256×64) and multiple-scattering (32×32) LUTs after
///   Hillaire 2020, rebuilt only when the atmosphere parameters change.
/// - The city emission map resampled into `cityLightPyramid` (512², full
///   mips, nits), rebuilt only when the map or its scale changes. This is the
///   one light source for the urban sky glow, the haze glow in the fog and
///   the under-lighting of clouds.
/// - The sky-view LUT (192×108, layout in Sky.h) every frame for the camera
///   position: moon (and sun when its illuminance is non-zero) single and
///   multiple scattering, and the urban sky glow, which integrates the city's
///   upward light scattered by the air along each view ray.
/// - The sky pixels of sceneColor: the LUT (cubic B-spline sampled), the moon
///   disc with phase, limb darkening and maria, a star field with a realistic
///   magnitude distribution, and the sun disc in daylight.
///
/// Inputs:  environment, depth, scene texture table (emission map).
/// Outputs: skyTransmittanceLUT, skyMultiScatteringLUT, skyViewLUT,
///          cityLightPyramid, sceneColor at sky pixels (depth 0).
public final class SkyPass: RenderPass {
    public let name = "Sky"
    public var isEnabled = true

    private let transmittanceKernel: ComputeKernel
    private let multiScatteringKernel: ComputeKernel
    private let cityKernel: ComputeKernel
    private let viewKernel: ComputeKernel
    private let backgroundKernel: ComputeKernel

    /// What the LUTs and the pyramid were last built from.
    private var lutKey: [Float] = []
    private var cityKey: [Float] = []

    public init(context: RenderContext) throws {
        transmittanceKernel = try ComputeKernel(context, file: "Sky.metal", function: "sky_transmittance_lut")
        multiScatteringKernel = try ComputeKernel(context, file: "Sky.metal", function: "sky_multiscattering_lut")
        cityKernel = try ComputeKernel(context, file: "Sky.metal", function: "sky_city_resample")
        viewKernel = try ComputeKernel(context, file: "Sky.metal", function: "sky_view_lut")
        backgroundKernel = try ComputeKernel(context, file: "Sky.metal", function: "sky_background")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(.skyTransmittanceLUT, TextureSpec(.rgba16Float, .fixed(width: 256, height: 64), clear: .one))
        try resources.register(.skyMultiScatteringLUT, TextureSpec(.rgba16Float, .fixed(width: 32, height: 32)))
        try resources.register(.skyViewLUT, TextureSpec(.rgba16Float, .fixed(width: 192, height: 108)))
        let n = AtmosphereModel.cityPyramidSize
        try resources.register(.cityLightPyramid, TextureSpec(.rgba16Float, .fixed(width: n, height: n), mips: .full))
        // Textures may have been recreated: rebuild everything next frame.
        lutKey = []
        cityKey = []
    }

    public func execute(frame: FrameContext) throws {
        try updateTables(frame: frame)
        let params = AtmosphereModel.params(frame: frame)
        let color = frame.texture(.sceneColor)
        try backgroundKernel.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y, label: "background") { enc in
            enc.setTextures([frame.texture(.depth), frame.texture(.skyViewLUT), frame.texture(.skyTransmittanceLUT), color], startingAt: 0)
            enc.setAtmosphere(params)
        }
    }

    /// Disabled: other passes still need the LUTs and the pyramid, so build
    /// them, and still draw the sky (a black sky is not a neutral value).
    public func writeNeutral(frame: FrameContext) throws {
        try execute(frame: frame)
    }

    /// LUTs, city pyramid and sky-view LUT.
    private func updateTables(frame: FrameContext) throws {
        let params = AtmosphereModel.params(frame: frame)
        let env = frame.sceneModel.environment

        let newLutKey = [params.rayleigh, params.mie, params.mieExtinction, params.ozone, params.planet, params.cityGlow]
            .flatMap { [$0.x, $0.y, $0.z, $0.w] }
        if newLutKey != lutKey {
            let t = frame.texture(.skyTransmittanceLUT)
            try transmittanceKernel.dispatch(frame, width: t.width, height: t.height, label: "transmittanceLUT") { enc in
                enc.setTexture(t, index: 0)
                enc.setAtmosphere(params)
            }
            let m = frame.texture(.skyMultiScatteringLUT)
            try multiScatteringKernel.dispatch(frame, width: m.width, height: m.height, label: "multiScatteringLUT") { enc in
                enc.setTextures([m, t], startingAt: 0)
                enc.setAtmosphere(params)
            }
            lutKey = newLutKey
        }

        let newCityKey: [Float] = [Float(env.cityEmissionMap?.index ?? -1), env.cityEmissionScale,
                                   Float(frame.scene.uploadID & 0xFF_FFFF)]
        if newCityKey != cityKey {
            let pyramid = frame.texture(.cityLightPyramid)
            try cityKernel.dispatch(frame, width: pyramid.width, height: pyramid.height, label: "cityPyramid") { enc in
                enc.setTexture(pyramid, index: 0)
            }
            let blit = try frame.makeBlitEncoder("cityPyramidMips")
            blit.generateMipmaps(for: pyramid)
            blit.endEncoding()
            cityKey = newCityKey
        }

        let view = frame.texture(.skyViewLUT)
        try viewKernel.dispatch(frame, width: view.width, height: view.height, label: "skyViewLUT") { enc in
            enc.setTextures([view, frame.texture(.skyTransmittanceLUT), frame.texture(.skyMultiScatteringLUT),
                             frame.texture(.cityLightPyramid)], startingAt: 0)
            enc.setAtmosphere(params)
        }
    }
}
