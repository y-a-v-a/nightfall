import XCTest
import Metal
@testable import Nightfall

/// The city lights' own image from the last finished frame: `distantLights.lit` (the picture with
/// the lights drawn on it) minus the temporal resolve's clean picture (after the frame, the history
/// pair has swapped, so that is `sceneColorHistory`). Alpha is the aureole luminance. Call after
/// `renderer.waitUntilIdle()`.
func distantLightsImage(_ renderer: Renderer, context: RenderContext) throws -> (width: Int, height: Int, pixels: [SIMD4<Float>]) {
    let lit = renderer.resources.texture(DistantLightsPass.litKey)
    let clean = renderer.resources.texture(.sceneColorHistory)
    let a = try readRGBA16Float(lit, context: context)
    let b = try readRGBA16Float(clean, context: context)
    var pixels = [SIMD4<Float>](repeating: .zero, count: a.count)
    for i in 0..<a.count {
        pixels[i] = SIMD4(a[i].x - b[i].x, a[i].y - b[i].y, a[i].z - b[i].z, a[i].w)
    }
    return (lit.width, lit.height, pixels)
}

/// Reads an rgba16Float texture back to the CPU.
func readRGBA16Float(_ texture: MTLTexture, context: RenderContext) throws -> [SIMD4<Float>] {
    let w = texture.width, h = texture.height, rowBytes = w * 8
    let buffer = try context.makeBuffer(length: rowBytes * h, label: "readback")
    let cb = try context.makeCommandBuffer(label: "readback")
    let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
    blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
              to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
    blit.endEncoding()
    cb.commit()
    cb.waitUntilCompleted()
    let p = buffer.contents().bindMemory(to: Float16.self, capacity: w * h * 4)
    return (0..<(w * h)).map { SIMD4(Float(p[$0 * 4]), Float(p[$0 * 4 + 1]), Float(p[$0 * 4 + 2]), Float(p[$0 * 4 + 3])) }
}
