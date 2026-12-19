import Foundation
import Nightfall

// Headless options for the presentation chain. parseOptions collects the flags
// below and calls `applyPostOptions` once; everything else lives here.
//
//   --ev <EV100>          manual exposure: sets the camera's compensation so its EV100 is this value
//   --focus <metres>      camera focus distance (also turns depth of field on)
//   --aperture <f-number> camera aperture (exposure is kept: the shutter compensates)
//   --set name=value      any setting below, e.g. --set bloom=0 --set upscaler=metalfx
//
// Setting names: upscaler (native|taa|metalfx), renderScale, dynres (dynamic resolution 1/0), dynresTarget (ms),
// dynresMin, dynresMax (render scale bounds), sharpness, taaMinBlend, taaAntiFlicker,
// autoExposure, exposureCompensation, dof, blades, bladeRotation, roundness, catsEye, maxBokeh,
// bloom, bloomStrength, bloomTail, bloomThreshold, firefly, diffraction (aperture diffraction in the glare, 1/0),
// halation, halationRadius (mm on the film), lens, lensThreshold, star, starLength, starMin (shortest star, px),
// ghosts, halo, anamorphic, ca, distortion, tonemap (agx|aces|clamp), contrast, shoulder, hueRestore,
// inset, whiteBalance, tint, farExposure (extra stops for the far field: Shulman's double exposure),
// farExposureStart, farExposureEnd (metres), grade (neutral|nightFilm|none), gradeIntensity, vignette, grain, dither,
// edr, headroom, passTiming (0 = one command buffer per frame, for honest totals).
// Feature switches of the other groups (1/0): shadows, pcss, contactShadows, halfResShadows, narrowShadowFilter,
// fitCascadeHeight, cascadeResolution (texels, a number), gi, ignoreFlicker, reflections, fog, fogGrid (WxHxD), farFog, fogHalfRate, fogRTShadows,
// clouds, distantLights, dlHalo (distant-light halo strength, a number), dlDensity (lights per output pixel),
// dlFootprint (smallest light width, output px), dlAureole (haze glow multiplier), panorama, dlMirrors (mirrored city lights in flat glass), dlMirrorDensity (their density relative to the view), water, glass, skin,
// waterRT, caustics (1/0) and waterSSR (screen-space reflection steps, a number).
// freeze (1/0): stop the content's own animation (the fire's flicker, the flame, aircraft) and the twinkle
// of city lights and stars, so that any flicker left in a still camera comes from the renderer
// (Scripts/stability.sh). The water's waves and the clouds still move with the renderer's clock.

/// Names of the flags parseOptions should collect (each takes one value).
let postOptionFlags: Set<String> = ["--ev", "--focus", "--aperture", "--set"]

func applyPostOptions(_ options: [(flag: String, value: String)], settings: inout RenderSettings, camera: inout Camera) {
    for (flag, value) in options {
        switch flag {
        case "--ev":
            guard let ev = Float(value) else { fail("--ev expects a number") }
            camera.exposureCompensation = camera.ev100FromSettings - ev
        case "--focus":
            guard let d = Float(value), d > 0 else { fail("--focus expects metres") }
            camera.focusDistance = d
            settings.post.depthOfField = true
        case "--aperture":
            guard let n = Float(value), n > 0 else { fail("--aperture expects an f-number") }
            let ev = camera.ev100
            camera.aperture = n
            camera.exposureCompensation = camera.ev100FromSettings - ev
        case "--set":
            let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { fail("--set expects name=value") }
            applySetting(parts[0], parts[1], &settings)
        default: break
        }
    }
}

private func applySetting(_ name: String, _ v: String, _ s: inout RenderSettings) {
    func f() -> Float { guard let x = Float(v) else { fail("--set \(name) expects a number") }; return x }
    func b() -> Bool { ["1", "true", "on", "yes"].contains(v.lowercased()) }
    switch name {
    case "upscaler":
        switch v.lowercased() {
        case "native": s.upscaling.mode = .native
        case "taa": s.upscaling.mode = .taa
        case "metalfx": s.upscaling.mode = .metalFX
        default: fail("upscaler: native|taa|metalfx")
        }
    case "renderScale": s.upscaling.renderScale = f()
    case "dynres": s.dynamicResolution.enabled = b()
    case "dynresTarget": s.dynamicResolution.targetFrameMilliseconds = f()
    case "dynresMin": s.dynamicResolution.minScale = f()
    case "dynresMax": s.dynamicResolution.maxScale = f()
    case "sharpness": s.upscaling.sharpness = f()
    case "taaMinBlend": s.upscaling.taaMinBlend = f()
    case "taaAntiFlicker": s.upscaling.taaAntiFlicker = f()
    case "autoExposure": s.post.autoExposure = b()
    case "exposureCompensation": s.post.exposureCompensation = f()
    case "dof": s.post.depthOfField = b()
    case "blades": s.post.apertureBlades = Int(f())
    case "bladeRotation": s.post.apertureRotation = f()
    case "roundness": s.post.apertureRoundness = f()
    case "catsEye": s.post.bokehCatsEye = f()
    case "maxBokeh": s.post.maxBokehRadius = f()
    case "bloom": s.post.bloom = b()
    case "bloomStrength": s.post.bloomStrength = f()
    case "bloomTail": s.post.bloomTail = f()
    case "bloomThreshold": s.post.bloomThreshold = f()
    case "firefly": s.post.bloomFireflyReduction = f()
    case "lens": s.post.lens = b()
    case "lensThreshold": s.post.lensThreshold = f()
    case "star": s.post.starIntensity = f()
    case "starLength": s.post.starLength = f()
    case "starMin": s.post.starMinimumLength = f()
    case "diffraction": s.post.diffractionGlare = b()
    case "halation": s.post.halation = f()
    case "halationRadius": s.post.halationRadius = f()
    case "ghosts": s.post.ghostIntensity = f()
    case "halo": s.post.haloIntensity = f()
    case "anamorphic": s.post.anamorphicStreak = f()
    case "ca": s.post.chromaticAberration = f()
    case "distortion": s.post.distortion = f()
    case "tonemap":
        guard let t = RenderSettings.Post.ToneMapper(rawValue: v.lowercased()) else { fail("tonemap: agx|aces|clamp") }
        s.post.toneMapper = t
    case "contrast": s.post.toneContrast = f()
    case "shoulder": s.post.toneShoulder = f()
    case "hueRestore": s.post.hueRestore = f()
    case "inset": s.post.toneInset = f()
    case "whiteBalance": s.post.whiteBalance = f()
    case "tint": s.post.whiteBalanceTint = f()
    case "farExposure": s.post.farExposureOffset = f()
    case "farExposureStart": s.post.farExposureStart = f()
    case "farExposureEnd": s.post.farExposureEnd = f()
    case "grade":
        if v == "none" { s.post.gradeIntensity = 0; break }
        guard let g = RenderSettings.Post.ColorGrade(rawValue: v) else { fail("grade: neutral|nightFilm|none") }
        s.post.colorGrade = g
    case "gradeIntensity": s.post.gradeIntensity = f()
    case "vignette": s.post.vignette = f()
    case "grain": s.post.grain = f()
    case "dither": s.post.dither = b()
    case "edr": s.post.edr = b()
    case "headroom": s.post.edrHeadroom = f()
    case "passTiming": s.debug.perPassTiming = b()
    case "shadows": s.shadows.enabled = b()
    case "pcss": s.shadows.pcss = b()
    case "contactShadows": s.shadows.contactShadows = b()
    case "halfResShadows": s.shadows.halfResolutionVisibility = b()
    case "narrowShadowFilter": s.shadows.narrowFilterWithoutBlockers = b()
    case "fitCascadeHeight": s.shadows.fitCascadeHeight = b()
    case "cascadeResolution": s.shadows.cascadeResolution = Int(f())
    case "gi": s.gi.enabled = b()
    case "ignoreFlicker": s.gi.ignoreLightFlicker = b()
    case "reflections": s.reflections.enabled = b()
    case "fog": s.volumetrics.enabled = b()
    case "farFog": s.volumetrics.farRaymarch = b()
    case "fogHalfRate": s.volumetrics.halfRateLighting = b()
    case "fogGrid":
        let d = v.split(separator: "x").compactMap { Int($0) }
        guard d.count == 3 else { fail("fogGrid expects WxHxD") }
        s.volumetrics.froxelGrid = SIMD3(d[0], d[1], d[2])
    case "fogRTShadows": s.volumetrics.rayTracedShadowFallback = b()
    case "clouds": s.clouds.enabled = b()
    case "distantLights": s.distantLights.enabled = b()
    case "dlHalo": s.distantLights.haloStrength = f()
    case "panorama": s.distantLights.panorama = b()
    case "dlMirrors": s.distantLights.mirrors = b()
    case "dlMirrorDensity": s.distantLights.mirrorDensity = f()
    case "dlDensity": s.distantLights.maxLightsPerPixel = f()
    case "dlFootprint": s.distantLights.minFootprintPixels = f()
    case "dlAureole": s.distantLights.aureole = f()
    case "water": s.water.enabled = b()
    case "waterRT": s.water.rayTracedReflections = b()
    case "waterSSR": s.water.reflectionSteps = Int(f())
    case "caustics": s.water.caustics = b()
    case "glass": s.transparents.enabled = b()
    case "skin": s.skin.enabled = b()
    case "freeze":
        contentAnimationFrozen = b()
        if contentAnimationFrozen {
            s.distantLights.twinkle = 0
            s.distantLights.flickerFraction = 0
        }
    default: fail("unknown setting '\(name)' (see PostOptions.swift)")
    }
}
