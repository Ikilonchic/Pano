// Order: white balance → tone LUT → saturation → vignette → unsharp mask → local contrast.
// Local contrast is variational: min_I Σ(I_p − I_q − s·(C_p − C_q))² + λ Σ(I_p − C_p)²,
// i.e. gradients scaled by s while frequencies below 1/√λ are preserved; solved by MultigridSolver.

import Foundation

nonisolated enum ImageAdjuster {

    private static let sharpenSigma: Float = 1.2
    /// Local-contrast decay length as a fraction of the longer image side.
    private static let localContrastScale: Float = 0.04

    static func apply(_ image: RGBAImage, _ adj: Adjustments, allowSpatial: Bool = true) -> RGBAImage {
        guard !adj.isIdentity else { return image }
        let w = image.width, h = image.height, n = w * h
        let v = { (t: AdjustmentTool) -> Float in adj[t] / 100 }

        let warmth = v(.warmth), tint = v(.tint)
        let wb = SIMD3<Float>(1 + 0.15 * warmth + 0.06 * tint, 1 - 0.12 * tint, 1 - 0.15 * warmth + 0.06 * tint)

        // Tone curve as a 1024-entry LUT over [0, 1].
        var lo: Float = 0, hi: Float = 1
        let autoK = allowSpatial ? max(0, v(.auto)) : 0
        if autoK > 0 { (lo, hi) = percentiles(image) }
        let exposure = v(.exposure), brightness = v(.brightness), contrast = v(.contrast)
        let highlights = v(.highlights), shadows = v(.shadows)
        var lut = [Float](repeating: 0, count: 1024)
        for i in 0..<1024 {
            var y = Float(i) / 1023
            if autoK > 0 && hi - lo > 0.05 {
                y += autoK * ((y - lo) / (hi - lo) - y)
                y = min(max(y, 0), 1)
            }
            if exposure != 0 {
                let lin = srgbToLinear(y) * pow(2, 2 * exposure)
                y = linearToSrgb(min(lin, 1))
            }
            if brightness != 0 { y = pow(max(y, 0), pow(2, -brightness)) }
            if contrast != 0 { y = 0.5 + (y - 0.5) * (1 + 0.8 * contrast) }
            if highlights != 0 { y += 0.25 * highlights * PixelMath.smoothstep(0.45, 1, y) }
            if shadows != 0 { y += 0.25 * shadows * (1 - PixelMath.smoothstep(0, 0.55, y)) }
            lut[i] = min(max(y, 0), 1) * 255
        }

        let saturation = v(.saturation)
        let vignette = allowSpatial ? v(.vignette) : 0
        var r = [Float](repeating: 0, count: n), g = r, b = r
        let cx = Float(w - 1) / 2, cy = Float(h - 1) / 2
        image.pixels.withUnsafeBufferPointer { p in
            for y in 0..<h {
                let dy = (Float(y) - cy) / max(cy, 1)
                for x in 0..<w {
                    let i = y * w + x
                    var c = SIMD3<Float>(Float(p[i * 4]), Float(p[i * 4 + 1]), Float(p[i * 4 + 2])) * wb
                    c = SIMD3<Float>(lookup(lut, c.x), lookup(lut, c.y), lookup(lut, c.z))
                    if saturation != 0 {
                        let lum = SIMD3<Float>(repeating: PixelMath.luma(c))
                        c = lum + (c - lum) * (1 + saturation)
                    }
                    if vignette != 0 {
                        let dx = (Float(x) - cx) / max(cx, 1)
                        let r2 = (dx * dx + dy * dy) / 2
                        c *= max(0, 1 - 0.6 * vignette * r2)
                    }
                    r[i] = c.x; g[i] = c.y; b[i] = c.z
                }
            }
        }

        let sharpness = v(.sharpness)
        if sharpness != 0 {
            let amount = sharpness > 0 ? 1.2 * sharpness : sharpness
            r = sharpened(r, image: image, amount: amount)
            g = sharpened(g, image: image, amount: amount)
            b = sharpened(b, image: image, amount: amount)
        }

        let local = allowSpatial ? v(.localContrast) : 0
        if local != 0 {
            var lum = [Float](repeating: 0, count: n)
            for i in 0..<n { lum[i] = PixelMath.luma(red: r[i], green: g[i], blue: b[i]) }
            let delta = localContrastCorrection(lum, width: w, height: h, gain: local > 0 ? 1.5 * local : 0.7 * local)
            for i in 0..<n {
                r[i] += delta[i]; g[i] += delta[i]; b[i] += delta[i]
            }
        }

        var out = [UInt8](repeating: 255, count: n * 4)
        for i in 0..<n {
            out[i * 4] = PixelMath.byte(r[i])
            out[i * 4 + 1] = PixelMath.byte(g[i])
            out[i * 4 + 2] = PixelMath.byte(b[i])
            out[i * 4 + 3] = image.pixels[i * 4 + 3]
        }
        return RGBAImage(width: w, height: h, pixels: out)
    }

    /// Unsharp mask I + k·(I − Ĩ), Ĩ = G∗(I·m) / G∗m with m the alpha mask, so empty cylinder corners
    /// don't produce a bright halo. Undefined pixels are left unchanged.
    private static func sharpened(_ plane: [Float], image: RGBAImage, amount: Float) -> [Float] {
        let w = image.width, h = image.height, n = w * h
        var weights = [Float](repeating: 0, count: n)
        var masked = [Float](repeating: 0, count: n)
        for i in 0..<n where image.pixels[i * 4 + 3] == 255 {
            weights[i] = 1
            masked[i] = plane[i]
        }
        let blurred = ImageOps.gaussianBlur(FloatImage(width: w, height: h, data: masked), sigma: sharpenSigma).data
        let coverage = ImageOps.gaussianBlur(FloatImage(width: w, height: h, data: weights), sigma: sharpenSigma).data
        var out = plane
        for i in 0..<n where weights[i] > 0 && coverage[i] > 1e-3 {
            out[i] += amount * (plane[i] - blurred[i] / coverage[i])
        }
        return out
    }

    /// δ = I − C solves (L + λ)δ = (s − 1)·L·C, L = graph Laplacian.
    /// ℓ = 1/√λ scales with image size so preview and full resolution look the same.
    static func localContrastCorrection(_ lum: [Float], width w: Int, height h: Int, gain: Float) -> [Float] {
        let ell = max(8, localContrastScale * Float(max(w, h)))
        let lambda = 1 / (ell * ell)
        var rhs = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                var s: Float = 0
                if x > 0 { s += lum[i] - lum[i - 1] }
                if x < w - 1 { s += lum[i] - lum[i + 1] }
                if y > 0 { s += lum[i] - lum[i - w] }
                if y < h - 1 { s += lum[i] - lum[i + w] }
                rhs[i] = gain * s
            }
        }
        let solver = MultigridSolver(width: w, height: h, mask: [UInt8](repeating: 1, count: w * h), lambda: lambda)
        return solver.solve(rhs: rhs, maxCycles: 8, tolerance: 2e-3)
    }

    /// 0.5 % and 99.5 % luma percentiles (every third pixel) for auto levels.
    private static func percentiles(_ image: RGBAImage) -> (Float, Float) {
        var hist = [Int](repeating: 0, count: 256)
        var total = 0
        image.pixels.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: image.width * image.height, by: 3) where p[i * 4 + 3] == 255 {
                let l = (299 * Int(p[i * 4]) + 587 * Int(p[i * 4 + 1]) + 114 * Int(p[i * 4 + 2])) / 1000
                hist[l] += 1
                total += 1
            }
        }
        guard total > 0 else { return (0, 1) }
        var acc = 0, lo = 0, hi = 255
        for i in 0..<256 {
            acc += hist[i]
            if acc >= total / 200 { lo = i; break }
        }
        acc = 0
        for i in stride(from: 255, through: 0, by: -1) {
            acc += hist[i]
            if acc >= total / 200 { hi = i; break }
        }
        return (Float(lo) / 255, Float(hi) / 255)
    }

    @inline(__always)
    private static func lookup(_ lut: [Float], _ value: Float) -> Float {
        let x = min(max(value, 0), 255) / 255 * 1023
        let i0 = Int(x), i1 = min(i0 + 1, 1023)
        let f = x - Float(i0)
        return lut[i0] + (lut[i1] - lut[i0]) * f
    }

    private static func srgbToLinear(_ c: Float) -> Float {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func linearToSrgb(_ c: Float) -> Float {
        c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }
}
