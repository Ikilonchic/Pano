// Global gain compensation (Brown, Lowe, 2007), per RGB channel:
//   E(g) = ½ Σᵢ Σⱼ Nᵢⱼ [ (gᵢ Īᵢⱼ − gⱼ Īⱼᵢ)² / σ_N² + (1 − gᵢ)² / σ_g² ],
// minimized in closed form via the linear system ∂E/∂gᵢ = 0.

import Foundation

nonisolated enum ExposureCompensator {

    private enum Tuning {
        /// σ_N: brightness noise (0…255 units); σ_g: allowed gain deviation from 1.
        static let sigmaN = 10.0
        static let sigmaG = 0.1
        /// Overlap sampling step (pixels) and minimum samples per pair.
        static let sampleStep = 4
        static let minSamples = 20
        static let minOverlapWidth = 4
        static let gainRange: ClosedRange<Double> = 0.5...2.0
    }

    /// Nᵢⱼ = overlap pixel count, Īᵢⱼ = mean of frame i over its overlap with j.
    /// The prior term keeps the solution from collapsing to g = 0.
    static func computeGains(_ placements: [FramePlacement], rows: ClosedRange<Int>) -> [SIMD3<Float>] {
        let n = placements.count
        // Overlap means for all pairs, in parallel (pairs are independent).
        let pairs = (0..<n).flatMap { i in ((i + 1)..<n).map { (i, $0) } }
        let minX = placements.map(\.minX), maxX = placements.map(\.maxX)
        let results = LockedArray<(count: Double, meanI: SIMD3<Double>, meanJ: SIMD3<Double>)>(count: pairs.count)
        FramePlacement.withViews(placements) { frames in
            ParallelRows.forEach(index: pairs.count) { k in
                let (i, j) = pairs[k]
                let x0 = Int(ceil(max(minX[i], minX[j])))
                let x1 = Int(floor(min(maxX[i], maxX[j])))
                guard x1 - x0 >= Tuning.minOverlapWidth else { return }
                var si = SIMD3<Double>.zero, sj = SIMD3<Double>.zero
                var c = 0
                for y in stride(from: rows.lowerBound, through: rows.upperBound, by: Tuning.sampleStep) {
                    for x in stride(from: x0, through: x1, by: Tuning.sampleStep) {
                        guard let a = frames[i].sample(x: Float(x), y: Float(y)),
                              let b = frames[j].sample(x: Float(x), y: Float(y)) else { continue }
                        si += SIMD3<Double>(Double(a.x), Double(a.y), Double(a.z))
                        sj += SIMD3<Double>(Double(b.x), Double(b.y), Double(b.z))
                        c += 1
                    }
                }
                guard c >= Tuning.minSamples else { return }
                results[k] = (Double(c), si / Double(c), sj / Double(c))
            }
        }
        var count = [Double](repeating: 0, count: n * n)
        var mean = [SIMD3<Double>](repeating: .zero, count: n * n)
        for (k, (i, j)) in pairs.enumerated() {
            guard let r = results[k] else { continue }
            count[i * n + j] = r.count
            count[j * n + i] = r.count
            mean[i * n + j] = r.meanI
            mean[j * n + i] = r.meanJ
        }

        let alpha = 1 / (Tuning.sigmaN * Tuning.sigmaN), beta = 1 / (Tuning.sigmaG * Tuning.sigmaG)
        var gains = [SIMD3<Float>](repeating: SIMD3<Float>(1, 1, 1), count: n)
        for ch in 0..<3 {
            var a = [Double](repeating: 0, count: n * n)
            var b = [Double](repeating: 0, count: n)
            for i in 0..<n {
                for j in 0..<n where j != i && count[i * n + j] > 0 {
                    let nij = count[i * n + j]
                    let iij = mean[i * n + j][ch]
                    let iji = mean[j * n + i][ch]
                    a[i * n + i] += nij * (2 * alpha * iij * iij + beta)
                    a[i * n + j] -= nij * 2 * alpha * iij * iji
                    b[i] += nij * beta
                }
                if a[i * n + i] == 0 {
                    a[i * n + i] = 1
                    b[i] = 1
                }
            }
            if let g = LinearAlgebra.solve(a, size: n, rhs: b) {
                for i in 0..<n {
                    gains[i][ch] = Float(min(max(g[i], Tuning.gainRange.lowerBound), Tuning.gainRange.upperBound))
                }
            }
        }
        return gains
    }
}
