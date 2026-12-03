import simd

/// A body of water drawn by WaterPass (pool, ocean). Not part of the G-buffer.
public struct WaterSurface: Sendable {
    public enum Geometry: Sendable {
        /// Horizontal rectangle centred at `center`, `size` along world X and Z.
        case plane(center: SIMD3<Float>, size: SIMD2<Float>)
        /// Arbitrary mesh (top surface), placed with `transform`.
        case mesh(MeshID, transform: simd_float4x4)
    }

    public struct Waves: Sendable {
        /// Significant amplitude (m).
        public var amplitude: Float = 0.02
        /// Dominant wavelength (m).
        public var wavelength: Float = 1.5
        public var choppiness: Float = 0.5
        public var speed: Float = 1
        /// Direction in world XZ.
        public var direction: SIMD2<Float> = SIMD2(1, 0.3)
        /// 0 = all waves along `direction`, 1 = isotropic.
        public var spread: Float = 0.5
        public init() {}
    }

    public var geometry: Geometry
    public var waves = Waves()
    /// Absorption coefficient (1/m) per channel. Pool water ≈ (0.45, 0.06, 0.03).
    public var absorption: SIMD3<Float> = SIMD3(0.45, 0.06, 0.03)
    /// Scattering coefficient (1/m).
    public var scattering: SIMD3<Float> = SIMD3(0.01, 0.02, 0.02)
    public var roughness: Float = 0.02
    public var ior: Float = 1.333

    public init(geometry: Geometry) {
        self.geometry = geometry
    }

    var gpu: NFWaterSurface {
        var g = NFWaterSurface()
        switch geometry {
        case .plane(let c, let s):
            g.transform = simd_float4x4(translation: c)
            g.extent = SIMD4(s.x * 0.5, s.y * 0.5, 0, -1)
        case .mesh(let id, let t):
            g.transform = t
            g.extent = SIMD4(0, 0, 1, Float(id.index))
        }
        let d = simd_length(waves.direction) > 0 ? simd_normalize(waves.direction) : SIMD2(1, 0)
        g.waves = SIMD4(waves.amplitude, waves.wavelength, waves.choppiness, waves.speed)
        g.waveDirection = SIMD4(d.x, d.y, waves.spread, 0)
        g.absorption = SIMD4(absorption, roughness)
        g.scattering = SIMD4(scattering, ior)
        return g
    }
}
