// Multiband blending (Burt, Adelson 1983): L_l(out) = Σₖ G_l(mₖ)·L_l(Iₖ) / Σₖ G_l(mₖ),
// with Laplacian pyramids of frames Iₖ and Gaussian pyramids of label masks mₖ, then collapse.
// Grid convention: coarse sample x corresponds to fine sample 2x (in both reduce and expand).

import Foundation

nonisolated enum MultibandBlending {

    private static let defaultLevels = 5

    static func blend(_ placements: [FramePlacement], composite: SeamComposite,
                      levels requested: Int = defaultLevels) -> RGBAImage {
        let width = composite.width, height = composite.height
        let levels = max(1, min(requested, Int(log2(Double(min(width, height)))) - 3))
        let alignment = 1 << levels
        var dims: [(width: Int, height: Int)] = [(width, height)]
        for _ in 0..<levels {
            let last = dims[dims.count - 1]
            dims.append(((last.width + 1) / 2, (last.height + 1) / 2))
        }
        var acc = dims.map { [[Float]](repeating: [Float](repeating: 0, count: $0.width * $0.height), count: 3) }
        var weightSum = dims.map { [Float](repeating: 0, count: $0.width * $0.height) }

        for (k, placement) in placements.enumerated() {
            // Frame bounds aligned to 2^levels so per-frame pyramid levels line up with the global ones.
            let bounds = placement.canvasBounds
            let fx0 = Int(floor(bounds.minX)) - composite.x0, fx1 = Int(ceil(bounds.maxX)) + 1 - composite.x0
            let fy0 = Int(floor(bounds.minY)) - composite.y0, fy1 = Int(ceil(bounds.maxY)) + 1 - composite.y0
            let bx0 = max(0, (fx0 / alignment) * alignment), by0 = max(0, (fy0 / alignment) * alignment)
            let bx1 = min(width, max(bx0 + 1, fx1)), by1 = min(height, max(by0 + 1, fy1))
            let bw = bx1 - bx0, bh = by1 - by0
            guard bw > 0, bh > 0 else { continue }

            var weight = [Float](repeating: 0, count: bw * bh)
            var planes = [[Float]](repeating: [Float](repeating: 0, count: bw * bh), count: 3)
            var hasPixels = false
            for y in 0..<bh {
                let cy = by0 + y
                for x in 0..<bw {
                    let cx = bx0 + x
                    let ci = cy * width + cx
                    let li = y * bw + x
                    if composite.labels[ci] == Int16(k) { weight[li] = 1; hasPixels = true }
                    // Fill undefined pixels from the composite so the pyramid does not bleed in black.
                    let color = placement.sample(x: Float(composite.x0 + cx), y: Float(composite.y0 + cy))
                        ?? composite.color(ci)
                    for c in 0..<3 { planes[c][li] = color[c] }
                }
            }
            guard hasPixels else { continue }

            var weights: [[Float]] = [weight]
            var frameDims: [(width: Int, height: Int)] = [(bw, bh)]
            for _ in 0..<levels {
                let last = frameDims[frameDims.count - 1]
                let (reduced, w2, h2) = reduce(weights[weights.count - 1], width: last.width, height: last.height)
                weights.append(reduced)
                frameDims.append((w2, h2))
            }
            for c in 0..<3 {
                var gaussian = planes[c]
                for l in 0...levels {
                    let (w, h) = frameDims[l]
                    var band = gaussian
                    var nextGaussian: [Float] = []
                    if l < levels {
                        let (reduced, w2, h2) = reduce(gaussian, width: w, height: h)
                        nextGaussian = reduced
                        let up = expand(reduced, width: w2, height: h2, toWidth: w, toHeight: h)
                        for i in 0..<(w * h) { band[i] -= up[i] }
                    }
                    let globalWidth = dims[l].width, globalHeight = dims[l].height
                    let ox = bx0 >> l, oy = by0 >> l
                    let levelWeights = weights[l]
                    for y in 0..<h where oy + y < globalHeight {
                        for x in 0..<w where ox + x < globalWidth {
                            let wv = levelWeights[y * w + x]
                            if wv <= 0 { continue }
                            let gi = (oy + y) * globalWidth + ox + x
                            acc[l][c][gi] += wv * band[y * w + x]
                            if c == 0 { weightSum[l][gi] += wv }
                        }
                    }
                    gaussian = nextGaussian
                }
            }
        }

        var result: [[Float]] = []
        for c in 0..<3 {
            var collapsed: [Float] = []
            for l in stride(from: levels, through: 0, by: -1) {
                let (w, h) = dims[l]
                var band = acc[l][c]
                for i in 0..<(w * h) { band[i] = weightSum[l][i] > 1e-6 ? band[i] / weightSum[l][i] : 0 }
                if l < levels {
                    let up = expand(collapsed, width: dims[l + 1].width, height: dims[l + 1].height, toWidth: w, toHeight: h)
                    for i in 0..<(w * h) { band[i] += up[i] }
                }
                collapsed = band
                acc[l][c] = []
            }
            result.append(collapsed)
        }
        let mask = (0..<(width * height)).map { composite.isDefined($0) ? UInt8(1) : 0 }
        return RGBAImage(planes: result, mask: mask, width: width, height: height)
    }

    /// (1 4 6 4 1)/16 blur and 2× decimation: sample x ← 2x.
    private static func reduce(_ p: [Float], width w: Int, height h: Int) -> ([Float], Int, Int) {
        let k: [Float] = [1, 4, 6, 4, 1].map { $0 / 16 }
        let w2 = (w + 1) / 2, h2 = (h + 1) / 2
        var rows = [Float](repeating: 0, count: w2 * h)
        for y in 0..<h {
            for x in 0..<w2 {
                var acc: Float = 0
                for i in -2...2 { acc += p[y * w + min(max(2 * x + i, 0), w - 1)] * k[i + 2] }
                rows[y * w2 + x] = acc
            }
        }
        var out = [Float](repeating: 0, count: w2 * h2)
        for y in 0..<h2 {
            for x in 0..<w2 {
                var acc: Float = 0
                for i in -2...2 { acc += rows[min(max(2 * y + i, 0), h - 1) * w2 + x] * k[i + 2] }
                out[y * w2 + x] = acc
            }
        }
        return (out, w2, h2)
    }

    /// Bilinear upsampling: fine sample x ← coarse x/2.
    private static func expand(_ p: [Float], width sw: Int, height sh: Int, toWidth w: Int, toHeight h: Int) -> [Float] {
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let fy = min(Float(y) / 2, Float(sh - 1))
            for x in 0..<w {
                let fx = min(Float(x) / 2, Float(sw - 1))
                let tap = BilinearTap(x: fx, y: fy, width: sw, height: sh)
                out[y * w + x] = tap.interpolate(p[tap.i00], p[tap.i10], p[tap.i01], p[tap.i11])
            }
        }
        return out
    }
}
