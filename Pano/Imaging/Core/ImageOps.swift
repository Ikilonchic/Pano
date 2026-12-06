import Foundation

nonisolated enum ImageOps {

    /// Rec.601 luma in [0, 1] plus the mask of opaque pixels.
    static func grayAndMask(_ image: RGBAImage) -> (FloatImage, BinaryMask) {
        let count = image.width * image.height
        var gray = [Float](repeating: 0, count: count)
        var mask = [UInt8](repeating: 0, count: count)
        image.pixels.withUnsafeBufferPointer { p in
            for i in 0..<count {
                gray[i] = PixelMath.luma(red: Float(p[i * 4]), green: Float(p[i * 4 + 1]), blue: Float(p[i * 4 + 2])) / 255
                mask[i] = p[i * 4 + 3] == 255 ? 1 : 0
            }
        }
        return (FloatImage(width: image.width, height: image.height, data: gray),
                BinaryMask(width: image.width, height: image.height, data: mask))
    }

    /// Normalized kernel, radius 3σ.
    static func gaussianKernel(sigma: Float) -> [Float] {
        let radius = max(1, Int(ceil(3 * sigma)))
        var kernel = [Float](repeating: 0, count: 2 * radius + 1)
        var sum: Float = 0
        for i in -radius...radius {
            let v = exp(-Float(i * i) / (2 * sigma * sigma))
            kernel[i + radius] = v
            sum += v
        }
        return kernel.map { $0 / sum }
    }

    /// Separable blur with clamp-to-edge borders.
    static func gaussianBlur(_ image: FloatImage, sigma: Float) -> FloatImage {
        let kernel = gaussianKernel(sigma: sigma)
        let r = kernel.count / 2
        let w = image.width, h = image.height
        var tmp = [Float](repeating: 0, count: w * h)
        var out = [Float](repeating: 0, count: w * h)

        image.data.withUnsafeBufferPointer { src in
            kernel.withUnsafeBufferPointer { k in
                tmp.withUnsafeMutableBufferPointer { t in
                    for y in 0..<h {
                        let row = y * w
                        for x in 0..<w {
                            var acc: Float = 0
                            for i in -r...r {
                                let xx = min(max(x + i, 0), w - 1)
                                acc += src[row + xx] * k[i + r]
                            }
                            t[row + x] = acc
                        }
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            kernel.withUnsafeBufferPointer { k in
                out.withUnsafeMutableBufferPointer { o in
                    for y in 0..<h {
                        for x in 0..<w {
                            var acc: Float = 0
                            for i in -r...r {
                                let yy = min(max(y + i, 0), h - 1)
                                acc += t[yy * w + x] * k[i + r]
                            }
                            o[y * w + x] = acc
                        }
                    }
                }
            }
        }
        return FloatImage(width: w, height: h, data: out)
    }

    /// Gaussian pyramid step: σ = 1 blur, then 2× decimation. The blur is evaluated only at the kept even samples.
    static func downsample(_ image: FloatImage) -> FloatImage {
        let kernel = gaussianKernel(sigma: 1.0)
        let r = kernel.count / 2
        let w = image.width, h = image.height
        let w2 = max(1, w / 2), h2 = max(1, h / 2)
        var rows = [Float](repeating: 0, count: w2 * h)
        var out = [Float](repeating: 0, count: w2 * h2)
        image.data.withUnsafeBufferPointer { src in
            for y in 0..<h {
                for x in 0..<w2 {
                    var acc: Float = 0
                    for i in -r...r { acc += src[y * w + min(max(2 * x + i, 0), w - 1)] * kernel[i + r] }
                    rows[y * w2 + x] = acc
                }
            }
        }
        for y in 0..<h2 {
            for x in 0..<w2 {
                var acc: Float = 0
                for i in -r...r { acc += rows[min(max(2 * y + i, 0), h - 1) * w2 + x] * kernel[i + r] }
                out[y * w2 + x] = acc
            }
        }
        return FloatImage(width: w2, height: h2, data: out)
    }

    /// A coarse pixel is set only if all four children are set.
    static func downsample(_ mask: BinaryMask) -> BinaryMask {
        let w2 = max(1, mask.width / 2)
        let h2 = max(1, mask.height / 2)
        var out = [UInt8](repeating: 0, count: w2 * h2)
        for y in 0..<h2 {
            for x in 0..<w2 {
                let x0 = 2 * x, y0 = 2 * y
                let x1 = min(x0 + 1, mask.width - 1), y1 = min(y0 + 1, mask.height - 1)
                let all = mask.isSet(x0, y0) && mask.isSet(x1, y0) && mask.isSet(x0, y1) && mask.isSet(x1, y1)
                out[y * w2 + x] = all ? 1 : 0
            }
        }
        return BinaryMask(width: w2, height: h2, data: out)
    }

    /// Erosion by a (2r+1)×(2r+1) square; drops the border band where a convolution would see empty pixels.
    static func erode(_ mask: BinaryMask, radius: Int) -> BinaryMask {
        guard radius > 0 else { return mask }
        let w = mask.width, h = mask.height
        var tmp = [UInt8](repeating: 0, count: w * h)
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var ok: UInt8 = 1
                for i in -radius...radius {
                    let xx = x + i
                    if xx < 0 || xx >= w || mask.data[y * w + xx] == 0 { ok = 0; break }
                }
                tmp[y * w + x] = ok
            }
        }
        for y in 0..<h {
            for x in 0..<w {
                var ok: UInt8 = 1
                for i in -radius...radius {
                    let yy = y + i
                    if yy < 0 || yy >= h || tmp[yy * w + x] == 0 { ok = 0; break }
                }
                out[y * w + x] = ok
            }
        }
        return BinaryMask(width: w, height: h, data: out)
    }

    /// Central differences for ∂I/∂x, ∂I/∂y; one-sided at the borders.
    static func gradients(_ image: FloatImage) -> (FloatImage, FloatImage) {
        let w = image.width, h = image.height
        var gx = [Float](repeating: 0, count: w * h)
        var gy = [Float](repeating: 0, count: w * h)
        image.data.withUnsafeBufferPointer { p in
            for y in 0..<h {
                let ym = max(y - 1, 0), yp = min(y + 1, h - 1)
                for x in 0..<w {
                    let xm = max(x - 1, 0), xp = min(x + 1, w - 1)
                    let dx = Float(max(xp - xm, 1))
                    let dy = Float(max(yp - ym, 1))
                    gx[y * w + x] = (p[y * w + xp] - p[y * w + xm]) / dx
                    gy[y * w + x] = (p[yp * w + x] - p[ym * w + x]) / dy
                }
            }
        }
        return (FloatImage(width: w, height: h, data: gx), FloatImage(width: w, height: h, data: gy))
    }

    /// Repeated halving (anti-aliasing), then bilinear resampling to the exact size.
    /// An output pixel is opaque only if all four bilinear taps are opaque.
    static func resized(_ image: RGBAImage, height target: Int) -> RGBAImage {
        guard target > 0, image.height > target else { return image }
        var img = image
        while img.height / 2 >= target && img.width >= 4 {
            img = halfSize(img)
        }
        let outH = target
        let outW = max(1, Int((Double(img.width) * Double(outH) / Double(img.height)).rounded()))
        var out = [UInt8](repeating: 0, count: outW * outH * 4)
        let sx = Float(img.width) / Float(outW), sy = Float(img.height) / Float(outH)
        img.pixels.withUnsafeBufferPointer { p in
            for y in 0..<outH {
                let fy = min(max((Float(y) + 0.5) * sy - 0.5, 0), Float(img.height - 1))
                for x in 0..<outW {
                    let fx = min(max((Float(x) + 0.5) * sx - 0.5, 0), Float(img.width - 1))
                    let tap = BilinearTap(x: fx, y: fy, width: img.width, height: img.height)
                    let color = tap.sampleRGB(p)
                    let o = (y * outW + x) * 4
                    out[o] = PixelMath.byte(color.x)
                    out[o + 1] = PixelMath.byte(color.y)
                    out[o + 2] = PixelMath.byte(color.z)
                    out[o + 3] = tap.isOpaque(p) ? 255 : 0
                }
            }
        }
        return RGBAImage(width: outW, height: outH, pixels: out)
    }

    /// 2×2 box average; the result is opaque only if all four source pixels are.
    static func halfSize(_ image: RGBAImage) -> RGBAImage {
        let w2 = image.width / 2, h2 = image.height / 2
        var out = [UInt8](repeating: 0, count: w2 * h2 * 4)
        image.pixels.withUnsafeBufferPointer { p in
            for y in 0..<h2 {
                for x in 0..<w2 {
                    var acc = (0, 0, 0)
                    var valid = true
                    for dy in 0...1 {
                        for dx in 0...1 {
                            let i = ((2 * y + dy) * image.width + 2 * x + dx) * 4
                            if p[i + 3] != 255 { valid = false }
                            acc.0 += Int(p[i]); acc.1 += Int(p[i + 1]); acc.2 += Int(p[i + 2])
                        }
                    }
                    let o = (y * w2 + x) * 4
                    out[o] = UInt8(acc.0 / 4)
                    out[o + 1] = UInt8(acc.1 / 4)
                    out[o + 2] = UInt8(acc.2 / 4)
                    out[o + 3] = valid ? 255 : 0
                }
            }
        }
        return RGBAImage(width: w2, height: h2, pixels: out)
    }
}
