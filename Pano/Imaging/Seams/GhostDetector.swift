// Motion mask in the overlap of two frames; the seam pays a large penalty there and avoids it.
// d(p) = ‖A(p) − B(p)‖,  d̃ = G_σ ∗ d,  M = dilate(d̃ > max(d_min, k·median d̃)).
// The median tracks ordinary misregistration/noise, so the threshold adapts to the scene.

import Foundation

/// Stored on a grid with stride `step`; queried in full-resolution overlap pixels.
nonisolated struct MotionMask: Sendable {
    /// Overlap size in full-resolution pixels.
    let width: Int
    let height: Int
    let step: Int
    let coarse: BinaryMask

    @inline(__always)
    func isSet(_ x: Int, _ y: Int) -> Bool {
        coarse.isSet(min(x / step, coarse.width - 1), min(y / step, coarse.height - 1))
    }
}

nonisolated enum GhostDetector {

    enum Tuning {
        /// Grid stride in pixels; the mask need not be pixel-exact, and stride 2 is 4× faster.
        static let step = 2
        /// Full-resolution pixels.
        static let blurSigma: Float = 2
        /// Threshold = k · median difference…
        static let medianFactor: Float = 4
        /// …but at least this color difference (0…255 units).
        static let minimumDifference: Float = 30
        /// Full-resolution pixels; merges object fragments that resemble the background.
        static let dilation = 6
    }

    /// Covers canvas columns [start, start + cols) and all rows.
    static func motionMask(left: FramePlacement, right: FramePlacement, canvasX0: Int, canvasY0: Int,
                           start: Int, cols: Int, height: Int) -> MotionMask {
        let step = Tuning.step
        let cw = (cols + step - 1) / step, ch = (height + step - 1) / step
        let difference = FramePlacement.withViews([left, right]) { frames in
            ParallelRows.makeArray(width: cw, height: ch, initial: Float(-1)) { rows, out in
                for y in rows {
                    let canvasY = Float(canvasY0 + y * step)
                    for c in 0..<cw {
                        let canvasX = Float(canvasX0 + start + c * step)
                        guard let a = frames[0].sample(x: canvasX, y: canvasY),
                              let b = frames[1].sample(x: canvasX, y: canvasY) else { continue }
                        let d = a - b
                        out[y * cw + c] = (d * d).sum().squareRoot()
                    }
                }
            }
        }
        // Undefined nodes (−1) blur as zero difference but are never marked.
        let smoothed = ImageOps.gaussianBlur(FloatImage(width: cw, height: ch, data: difference.map { max($0, 0) }),
                                             sigma: Tuning.blurSigma / Float(step)).data
        var values: [Float] = []
        values.reserveCapacity(smoothed.count)
        for i in smoothed.indices where difference[i] >= 0 { values.append(smoothed[i]) }
        var data = [UInt8](repeating: 0, count: cw * ch)
        if !values.isEmpty {
            let threshold = max(Tuning.minimumDifference, Tuning.medianFactor * median(values))
            for i in smoothed.indices where difference[i] >= 0 && smoothed[i] > threshold { data[i] = 1 }
        }
        let coarse = dilate(BinaryMask(width: cw, height: ch, data: data), radius: (Tuning.dilation + step - 1) / step)
        return MotionMask(width: cols, height: height, step: step, coarse: coarse)
    }

    /// O(N) dilation by a (2r+1)×(2r+1) square: separable passes marking pixels within r of a set pixel.
    private static func dilate(_ mask: BinaryMask, radius r: Int) -> BinaryMask {
        let w = mask.width, h = mask.height
        var rows = mask.data
        for y in 0..<h { dilateLine(&rows, start: y * w, count: w, stride: 1, radius: r) }
        for x in 0..<w { dilateLine(&rows, start: x, count: h, stride: w, radius: r) }
        return BinaryMask(width: w, height: h, data: rows)
    }

    private static func dilateLine(_ data: inout [UInt8], start: Int, count: Int, stride: Int, radius r: Int) {
        let original = (0..<count).map { data[start + $0 * stride] }
        var last = Int.min / 2
        for i in 0..<count {
            if original[i] != 0 { last = i }
            if i - last <= r { data[start + i * stride] = 1 }
        }
        last = Int.max / 2
        for i in Swift.stride(from: count - 1, through: 0, by: -1) {
            if original[i] != 0 { last = i }
            if last - i <= r { data[start + i * stride] = 1 }
        }
    }

    /// Histogram median; RGB differences lie in 0…442 (255·√3).
    private static func median(_ values: [Float]) -> Float {
        var histogram = [Int](repeating: 0, count: 444)
        for v in values { histogram[min(Int(v), 443)] += 1 }
        var accumulated = 0
        for (bin, count) in histogram.enumerated() {
            accumulated += count
            if accumulated * 2 >= values.count { return Float(bin) + 0.5 }
        }
        return 0
    }
}
