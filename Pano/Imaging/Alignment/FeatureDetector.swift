// Harris corners, BRIEF binary descriptors and Hamming-distance matching.

import Foundation

nonisolated struct Keypoint: Sendable {
    let x: Int
    let y: Int
    let response: Float
}

nonisolated struct BinaryDescriptor: Sendable {
    let w0: UInt64
    let w1: UInt64
    let w2: UInt64
    let w3: UInt64

    @inline(__always)
    func distance(to o: BinaryDescriptor) -> Int {
        (w0 ^ o.w0).nonzeroBitCount + (w1 ^ o.w1).nonzeroBitCount
            + (w2 ^ o.w2).nonzeroBitCount + (w3 ^ o.w3).nonzeroBitCount
    }
}

/// Query = first (reference) frame, train = second frame.
nonisolated struct FeatureMatch: Sendable {
    let queryIndex: Int
    let trainIndex: Int
    let distance: Int
}

nonisolated enum FeatureDetector {

    static let patchRadius = 15
    static let pairCount = 256

    private enum Tuning {
        static let harrisK: Float = 0.04
        /// Response threshold relative to the maximum response.
        static let relativeThreshold: Float = 0.0005
        static let suppressionRadius = 2
        /// Smoothing σ (pixels) before BRIEF tests.
        static let descriptorSigma: Float = 2
        /// Grid for spreading keypoints evenly.
        static let gridColumns = 4
        static let gridRows = 8
        /// Max Hamming distance and Lowe ratio test.
        static let maxDistance = 64
        static let ratio: Float = 0.8
    }

    /// BRIEF test pairs ~ isotropic N(0, (S/5)²), S = 31 window size (Calonder et al.).
    /// Deterministic RNG so descriptors from different frames are comparable.
    static let pattern: [Int] = {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
        let sigma = Double(2 * patchRadius + 1) / 5
        var out: [Int] = []
        out.reserveCapacity(pairCount * 4)
        while out.count < pairCount * 4 {
            // Box–Muller
            let u1 = max(next(), 1e-12)
            let u2 = next()
            let r = (-2 * log(u1)).squareRoot()
            let a = Int((r * cos(2 * Double.pi * u2) * sigma).rounded())
            let b = Int((r * sin(2 * Double.pi * u2) * sigma).rounded())
            if abs(a) <= patchRadius && abs(b) <= patchRadius {
                out.append(a)
                out.append(b)
            }
        }
        return out
    }()

    /// Harris: R = det M − k·(tr M)², M = Gaussian-smoothed structure tensor. After NMS, points are
    /// spread over a grid so the overlap (only part of the frame) still gets enough of them.
    static func detect(gray: FloatImage, mask: BinaryMask, maxPoints: Int) -> [Keypoint] {
        let w = gray.width, h = gray.height
        let margin = patchRadius + 1
        guard w > 2 * margin + 4, h > 2 * margin + 4 else { return [] }

        let smooth = ImageOps.gaussianBlur(gray, sigma: 1.0)
        let (gx, gy) = ImageOps.gradients(smooth)
        var xx = FloatImage(width: w, height: h)
        var yy = FloatImage(width: w, height: h)
        var xy = FloatImage(width: w, height: h)
        for i in 0..<(w * h) {
            let a = gx.data[i], b = gy.data[i]
            xx.data[i] = a * a
            yy.data[i] = b * b
            xy.data[i] = a * b
        }
        xx = ImageOps.gaussianBlur(xx, sigma: 1.5)
        yy = ImageOps.gaussianBlur(yy, sigma: 1.5)
        xy = ImageOps.gaussianBlur(xy, sigma: 1.5)

        var response = [Float](repeating: 0, count: w * h)
        var maxR: Float = 0
        for i in 0..<(w * h) {
            let a = xx.data[i], b = yy.data[i], c = xy.data[i]
            let r = a * b - c * c - Tuning.harrisK * (a + b) * (a + b)
            response[i] = r
            if r > maxR { maxR = r }
        }
        guard maxR > 0 else { return [] }
        let threshold = maxR * Tuning.relativeThreshold
        // The descriptor window plus blur radius must lie inside the mask, otherwise BRIEF
        // tests would read the black background outside the frame.
        let blurRadius = Int(ceil(3 * Tuning.descriptorSigma))
        let usable = ImageOps.erode(mask, radius: patchRadius + blurRadius)
        let nms = Tuning.suppressionRadius

        var candidates: [Keypoint] = []
        for y in margin..<(h - margin) {
            for x in margin..<(w - margin) {
                let r = response[y * w + x]
                if r <= threshold { continue }
                var isMax = true
                search: for dy in -nms...nms {
                    for dx in -nms...nms where dx != 0 || dy != 0 {
                        let other = response[(y + dy) * w + x + dx]
                        if other > r || (other == r && (dy < 0 || (dy == 0 && dx < 0))) {
                            isMax = false
                            break search
                        }
                    }
                }
                if !isMax || !usable.isSet(x, y) { continue }
                candidates.append(Keypoint(x: x, y: y, response: r))
            }
        }
        candidates.sort { $0.response > $1.response }

        let cellsX = Tuning.gridColumns, cellsY = Tuning.gridRows
        let perCell = max(4, maxPoints / (cellsX * cellsY))
        var used = [Int](repeating: 0, count: cellsX * cellsY)
        var result: [Keypoint] = []
        for kp in candidates {
            let cell = min(kp.y * cellsY / h, cellsY - 1) * cellsX + min(kp.x * cellsX / w, cellsX - 1)
            if used[cell] >= perCell { continue }
            used[cell] += 1
            result.append(kp)
            if result.count >= maxPoints { break }
        }
        return result
    }

    /// Bit i = 1 iff I(p₁ᵢ) < I(p₂ᵢ) on the smoothed image.
    static func describe(gray: FloatImage, keypoints: [Keypoint]) -> [BinaryDescriptor] {
        let s = ImageOps.gaussianBlur(gray, sigma: Tuning.descriptorSigma)
        let w = s.width
        let p = pattern
        return keypoints.map { kp in
            var words: [UInt64] = [0, 0, 0, 0]
            for i in 0..<pairCount {
                let a = s.data[(kp.y + p[4 * i + 1]) * w + kp.x + p[4 * i]]
                let b = s.data[(kp.y + p[4 * i + 3]) * w + kp.x + p[4 * i + 2]]
                if a < b { words[i >> 6] |= UInt64(1) << UInt64(i & 63) }
            }
            return BinaryDescriptor(w0: words[0], w1: words[1], w2: words[2], w3: words[3])
        }
    }

    /// Hamming nearest neighbour with Lowe ratio test. With an expected shift (e.g. from the gyro),
    /// candidates are searched only in `window` around the predicted position. p_train = p_query − t.
    static func match(query: [Keypoint], queryDescriptors: [BinaryDescriptor],
                      train: [Keypoint], trainDescriptors: [BinaryDescriptor],
                      expectedShift: SIMD2<Float>?, window: SIMD2<Float> = .zero) -> [FeatureMatch] {
        var result: [FeatureMatch] = []
        for i in query.indices {
            var best = Int.max, second = Int.max, bestJ = -1
            let ex = Float(query[i].x) - (expectedShift?.x ?? 0)
            let ey = Float(query[i].y) - (expectedShift?.y ?? 0)
            for j in train.indices {
                if expectedShift != nil {
                    if abs(Float(train[j].x) - ex) > window.x || abs(Float(train[j].y) - ey) > window.y { continue }
                }
                let d = queryDescriptors[i].distance(to: trainDescriptors[j])
                if d < best {
                    second = best
                    best = d
                    bestJ = j
                } else if d < second {
                    second = d
                }
            }
            if bestJ >= 0 && best <= Tuning.maxDistance && (second == Int.max || Float(best) < Tuning.ratio * Float(second)) {
                result.append(FeatureMatch(queryIndex: i, trainIndex: bestJ, distance: best))
            }
        }
        return result
    }
}
