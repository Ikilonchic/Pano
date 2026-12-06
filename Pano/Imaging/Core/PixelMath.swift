// Pixel-center convention shared by all modules: pixel (x, y) is a point sample at integer
// coordinates, not a unit square.

import Foundation

nonisolated enum PixelMath {

    /// Rec.601.
    static let lumaWeights = SIMD3<Float>(0.299, 0.587, 0.114)

    @inline(__always)
    static func luma(_ color: SIMD3<Float>) -> Float {
        (color * lumaWeights).sum()
    }

    @inline(__always)
    static func luma(red: Float, green: Float, blue: Float) -> Float {
        lumaWeights.x * red + lumaWeights.y * green + lumaWeights.z * blue
    }

    /// Cubic Hermite step: 0 for x ≤ a, 1 for x ≥ b, smooth in between. A degenerate interval
    /// (b ≤ a) is a hard step at b.
    @inline(__always)
    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        guard b > a else { return x >= b ? 1 : 0 }
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Round to nearest, clamped to 0…255.
    @inline(__always)
    static func byte(_ value: Float) -> UInt8 {
        UInt8(min(max(value + 0.5, 0), 255))
    }
}

/// Four bilinear taps and weights at (x, y), clamped to the image so it is safe at the edges.
nonisolated struct BilinearTap {
    /// Linear indices of (x0, y0), (x1, y0), (x0, y1), (x1, y1).
    let i00: Int
    let i10: Int
    let i01: Int
    let i11: Int
    let fx: Float
    let fy: Float

    @inline(__always)
    init(x: Float, y: Float, width: Int, height: Int) {
        let x0 = min(max(Int(x), 0), width - 1)
        let y0 = min(max(Int(y), 0), height - 1)
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        i00 = y0 * width + x0
        i10 = y0 * width + x1
        i01 = y1 * width + x0
        i11 = y1 * width + x1
        fx = x - Float(x0)
        fy = y - Float(y0)
    }

    @inline(__always)
    func interpolate(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float {
        let top = a + (b - a) * fx
        let bottom = c + (d - c) * fx
        return top + (bottom - top) * fy
    }

    @inline(__always)
    func interpolate(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) -> SIMD3<Float> {
        let top = a + (b - a) * fx
        let bottom = c + (d - c) * fx
        return top + (bottom - top) * fy
    }

    @inline(__always)
    func sample(_ data: UnsafeBufferPointer<Float>) -> Float {
        interpolate(data[i00], data[i10], data[i01], data[i11])
    }

    /// RGB only; alpha is ignored.
    @inline(__always)
    func sampleRGB(_ pixels: UnsafeBufferPointer<UInt8>) -> SIMD3<Float> {
        interpolate(Self.rgb(pixels, i00), Self.rgb(pixels, i10), Self.rgb(pixels, i01), Self.rgb(pixels, i11))
    }

    /// True if all four taps have alpha 255.
    @inline(__always)
    func isOpaque(_ pixels: UnsafeBufferPointer<UInt8>) -> Bool {
        pixels[i00 * 4 + 3] == 255 && pixels[i10 * 4 + 3] == 255
            && pixels[i01 * 4 + 3] == 255 && pixels[i11 * 4 + 3] == 255
    }

    /// RGB only; alpha is ignored.
    @inline(__always)
    func sampleRGB(_ pixels: [UInt8]) -> SIMD3<Float> {
        interpolate(Self.rgb(pixels, i00), Self.rgb(pixels, i10), Self.rgb(pixels, i01), Self.rgb(pixels, i11))
    }

    @inline(__always)
    func isOpaque(_ pixels: [UInt8]) -> Bool {
        pixels[i00 * 4 + 3] == 255 && pixels[i10 * 4 + 3] == 255
            && pixels[i01 * 4 + 3] == 255 && pixels[i11 * 4 + 3] == 255
    }

    @inline(__always)
    private static func rgb(_ pixels: [UInt8], _ index: Int) -> SIMD3<Float> {
        SIMD3<Float>(Float(pixels[index * 4]), Float(pixels[index * 4 + 1]), Float(pixels[index * 4 + 2]))
    }

    @inline(__always)
    private static func rgb(_ pixels: UnsafeBufferPointer<UInt8>, _ index: Int) -> SIMD3<Float> {
        SIMD3<Float>(Float(pixels[index * 4]), Float(pixels[index * 4 + 1]), Float(pixels[index * 4 + 2]))
    }
}
