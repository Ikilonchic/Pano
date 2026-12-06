import Foundation
import CoreGraphics
import CoreVideo

/// RGBA8, tightly packed rows. Alpha is a mask: 255 = valid pixel, 0 = empty.
nonisolated struct RGBAImage: Sendable {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4, "Buffer size does not match image dimensions")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init(width: Int, height: Int) {
        self.init(width: width, height: height, pixels: [UInt8](repeating: 0, count: width * height * 4))
    }

    /// BGRA → RGBA. Landscape sensor frames are rotated 90° clockwise to portrait.
    static func fromCameraBuffer(_ buffer: CVPixelBuffer) -> RGBAImage? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }

        let srcW = CVPixelBufferGetWidth(buffer)
        let srcH = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let src = base.assumingMemoryBound(to: UInt8.self)
        let rotate = srcW > srcH
        let outW = rotate ? srcH : srcW
        let outH = rotate ? srcW : srcH

        var out = [UInt8](repeating: 255, count: outW * outH * 4)
        out.withUnsafeMutableBufferPointer { dst in
            for y in 0..<outH {
                for x in 0..<outW {
                    // dst(x, y) = src(y, H - 1 - x)
                    let sx = rotate ? y : x
                    let sy = rotate ? srcH - 1 - x : y
                    let s = sy * rowBytes + sx * 4
                    let d = (y * outW + x) * 4
                    dst[d] = src[s + 2]
                    dst[d + 1] = src[s + 1]
                    dst[d + 2] = src[s]
                    dst[d + 3] = 255
                }
            }
        }
        return RGBAImage(width: outW, height: outH, pixels: out)
    }

    /// Pixels outside the mask become opaque black.
    init(planes: [[Float]], mask: [UInt8], width: Int, height: Int) {
        let count = width * height
        var out = [UInt8](repeating: 0, count: count * 4)
        planes[0].withUnsafeBufferPointer { r in
            planes[1].withUnsafeBufferPointer { g in
                planes[2].withUnsafeBufferPointer { b in
                    for i in 0..<count {
                        out[i * 4 + 3] = 255
                        if mask[i] == 0 { continue }
                        out[i * 4] = PixelMath.byte(r[i])
                        out[i * 4 + 1] = PixelMath.byte(g[i])
                        out[i * 4 + 2] = PixelMath.byte(b[i])
                    }
                }
            }
        }
        self.init(width: width, height: height, pixels: out)
    }

    func makeCGImage() -> CGImage? {
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

nonisolated struct FloatImage: Sendable {
    let width: Int
    let height: Int
    var data: [Float]

    init(width: Int, height: Int, repeating value: Float = 0) {
        self.width = width
        self.height = height
        self.data = [Float](repeating: value, count: width * height)
    }

    init(width: Int, height: Int, data: [Float]) {
        precondition(data.count == width * height)
        self.width = width
        self.height = height
        self.data = data
    }

    @inline(__always)
    func at(_ x: Int, _ y: Int) -> Float {
        data[y * width + x]
    }

    /// Bilinear; requires (x, y) ∈ [0, w-1] × [0, h-1].
    @inline(__always)
    func sample(_ x: Float, _ y: Float) -> Float {
        let tap = BilinearTap(x: x, y: y, width: width, height: height)
        return tap.interpolate(data[tap.i00], data[tap.i10], data[tap.i01], data[tap.i11])
    }
}

nonisolated struct BinaryMask: Sendable {
    let width: Int
    let height: Int
    var data: [UInt8]

    init(width: Int, height: Int, data: [UInt8]) {
        precondition(data.count == width * height)
        self.width = width
        self.height = height
        self.data = data
    }

    @inline(__always)
    func isSet(_ x: Int, _ y: Int) -> Bool {
        data[y * width + x] != 0
    }

    /// True if all four bilinear taps at (x, y) are set.
    @inline(__always)
    func coversBilinear(_ x: Float, _ y: Float) -> Bool {
        guard x >= 0, y >= 0, x <= Float(width - 1), y <= Float(height - 1) else { return false }
        let x0 = Int(x)
        let y0 = Int(y)
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        return data[y0 * width + x0] != 0 && data[y0 * width + x1] != 0
            && data[y1 * width + x0] != 0 && data[y1 * width + x1] != 0
    }
}
