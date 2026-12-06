// RANSAC (Fischler, Bolles, 1981) for a pure translation between matched keypoints.

import Foundation

nonisolated enum RobustEstimator {

    private static let maxHypotheses = 300
    /// Passes of "mean of inliers → recompute inliers".
    private static let refinementPasses = 2

    /// Model p_train = p_query − t. One match defines t, so hypotheses are enumerated
    /// deterministically; the final estimate is the inlier mean.
    static func translation(query: [Keypoint], train: [Keypoint], matches: [FeatureMatch],
                            threshold: Float, minInliers: Int) -> (shift: SIMD2<Float>, inliers: Int)? {
        guard matches.count >= minInliers else { return nil }
        let shifts = matches.map {
            SIMD2<Float>(Float(query[$0.queryIndex].x - train[$0.trainIndex].x),
                         Float(query[$0.queryIndex].y - train[$0.trainIndex].y))
        }
        let threshold2 = threshold * threshold

        func inliers(of center: SIMD2<Float>) -> [Int] {
            shifts.indices.filter {
                let d = shifts[$0] - center
                return (d * d).sum() <= threshold2
            }
        }

        var bestCount = 0
        var bestHypothesis = 0
        let step = max(1, matches.count / maxHypotheses)
        for h in stride(from: 0, to: matches.count, by: step) {
            let count = inliers(of: shifts[h]).count
            if count > bestCount {
                bestCount = count
                bestHypothesis = h
            }
        }
        guard bestCount >= minInliers else { return nil }

        var center = shifts[bestHypothesis]
        var set = inliers(of: center)
        for _ in 0..<refinementPasses {
            center = set.reduce(SIMD2<Float>.zero) { $0 + shifts[$1] } / Float(set.count)
            let next = inliers(of: center)
            if next.count < minInliers { break }
            set = next
        }
        return (center, set.count)
    }
}
