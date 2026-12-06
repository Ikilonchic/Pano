// Per-fragment adjustments and manual exposure, applied to the blended panorama rather than to the source
// frames: seams and the Poisson equation would otherwise see an artificial brightness step.

import Foundation

nonisolated enum FragmentCorrections {

    /// Minimum half-width of the fragment-correction falloff, as a fraction of frame width.
    private static let falloff: Float = 0.15

    /// Per-fragment adjustments and manual exposure gain, applied as a layer over the finished panorama:
    ///
    ///     I'(x) = I(x) + w(X)·(g·A(I(x)) − I(x)),
    ///
    /// w = 1 inside the fragment, falling smoothly to 0 around the middle of each overlap. The half-width is half
    /// the overlap but at least `falloff` of frame width, so with a narrow overlap the correction spills
    /// softly onto the neighbour instead of leaving a visible edge. `placements` are sorted by x; `layouts` match;
    /// `originX` is the canvas column of the image's left edge.
    static func apply(_ image: RGBAImage, placements: [FramePlacement], layouts: [FrameLayout],
                      originX: Int) -> RGBAImage {
        var pixels = image.pixels
        let width = image.width, height = image.height
        for k in placements.indices {
            let layout = layouts[k]
            guard !layout.adjustments.isIdentity || layout.exposureGain != 1 else { continue }
            let p = placements[k]
            let minimumHalf = falloff * Float(p.frame.image.width)
            // (overlap center, half-width) of the transitions to the left and right neighbours.
            let left: (center: Float, half: Float)? = k > 0
                ? ((p.minX + placements[k - 1].maxX) / 2, max((placements[k - 1].maxX - p.minX) / 2, minimumHalf)) : nil
            let right: (center: Float, half: Float)? = k + 1 < placements.count
                ? ((placements[k + 1].minX + p.maxX) / 2, max((p.maxX - placements[k + 1].minX) / 2, minimumHalf)) : nil
            let start = left.map { $0.center - $0.half } ?? p.minX
            let end = right.map { $0.center + $0.half } ?? p.maxX
            let c0 = max(0, Int(floor(start)) - originX), c1 = min(width - 1, Int(ceil(end)) - originX)
            guard c1 >= c0 else { continue }
            let weights: [Float] = (c0...c1).map { c in
                let x = Float(originX + c)
                let fromLeft = left.map { PixelMath.smoothstep($0.center - $0.half, $0.center + $0.half, x) } ?? 1
                let fromRight = right.map { 1 - PixelMath.smoothstep($0.center - $0.half, $0.center + $0.half, x) } ?? 1
                return fromLeft * fromRight
            }
            let stripWidth = c1 - c0 + 1
            var strip = [UInt8](repeating: 255, count: stripWidth * height * 4)
            for y in 0..<height {
                let source = (y * width + c0) * 4
                strip.replaceSubrange((y * stripWidth * 4)..<((y + 1) * stripWidth * 4),
                                      with: pixels[source..<(source + stripWidth * 4)])
            }
            let corrected = ImageAdjuster.apply(RGBAImage(width: stripWidth, height: height, pixels: strip),
                                                layout.adjustments, allowSpatial: false)
            let gain = layout.exposureGain
            corrected.pixels.withUnsafeBufferPointer { a in
                pixels.withUnsafeMutableBufferPointer { out in
                    for y in 0..<height {
                        for c in 0..<stripWidth where weights[c] > 0 {
                            let i = (y * width + c0 + c) * 4, j = (y * stripWidth + c) * 4
                            for ch in 0..<3 {
                                let original = Float(out[i + ch])
                                out[i + ch] = PixelMath.byte(original + weights[c] * (gain * Float(a[j + ch]) - original))
                            }
                        }
                    }
                }
            }
        }
        return RGBAImage(width: width, height: height, pixels: pixels)
    }
}
