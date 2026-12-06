// Direct photometric alignment of two frames over p = (tx, ty, α, β, φ):
//   E(p) = Σₓ ρ(α·I₁(q) + β − I₀(x)),   q = R(−φ)·(x − c − t) + c,
// ρ = Huber, α/β = exposure gain/bias, φ = roll, c = frame center.
// Solver: Gauss–Newton + IRLS, coarse-to-fine on a Gaussian pyramid.

import Foundation

nonisolated struct AlignmentResult: Sendable {
    var shift: SIMD2<Float>
    /// Roll, radians.
    var angle: Float
    /// Residual RMS after least-squares fit of α, β (see `DirectAligner.residualRMS`).
    var rms: Float
}

nonisolated enum DirectAligner {

    enum Tuning {
        /// Huber threshold in [0, 1] brightness units.
        static let huberThreshold: Float = 0.04
        /// Levels larger than this (pixels) are sampled every other pixel.
        static let subsamplingArea = 120_000
        static let gaussNewtonIterations = 20
        static let eccIterations = 30
        static let minSamples = 64
        /// Stopping criteria: shift change (level pixels) and angle change (radians).
        static let shiftTolerance = 0.005
        static let angleTolerance = 1e-5
        /// Plausible gain and roll (radians) between neighbouring frames.
        static let gainRange: ClosedRange<Float> = 0.4...2.5
        static let maxAngle: Float = 0.1
        /// Weak Levenberg damping on the diagonal.
        static let damping = 1.0001
    }

    /// Shift and angle are in level-0 pixel coordinates. Reference pixel x maps to
    /// q = R(−φ)·(x − c − t) + c in the moving frame (q = x − t for φ = 0).
    /// `estimateRoll: false` keeps φ fixed (pure translation).
    static func refine(reference: ImagePyramid, moving: ImagePyramid,
                       initialShift: SIMD2<Float>, initialAngle: Float = 0, startLevel: Int,
                       estimateRoll: Bool = true) -> AlignmentResult? {
        var shift = initialShift
        var phi = initialAngle
        var gain: Float = 1, bias: Float = 0
        let top = min(startLevel, reference.levels.count - 1, moving.levels.count - 1)
        let huber = Tuning.huberThreshold
        let base = reference.levels[0].gray
        let center0 = SIMD2<Float>(Float(base.width - 1) / 2, Float(base.height - 1) / 2)
        let parameterCount = 5

        for level in stride(from: top, through: 0, by: -1) {
            let scale = Float(1 << level)
            var lx = shift.x / scale, ly = shift.y / scale
            let cx = center0.x / scale, cy = center0.y / scale
            let ref = reference.levels[level]
            let mov = moving.levels[level]
            let w = ref.gray.width, h = ref.gray.height
            let step = w * h > Tuning.subsamplingArea ? 2 : 1

            for _ in 0..<Tuning.gaussNewtonIterations {
                // Rows of JᵀWJ and JᵀWr; only the first 5 lanes are used.
                var rows = [SIMD8<Double>](repeating: .zero, count: parameterCount)
                var gradient = SIMD8<Double>.zero
                var n = 0
                let cs = cos(phi), sn = sin(phi)

                for y in stride(from: 0, to: h, by: step) {
                    let uy = Float(y) - cy - ly
                    for x in stride(from: 0, to: w, by: step) {
                        if !ref.mask.isSet(x, y) { continue }
                        let ux = Float(x) - cx - lx
                        let qx = cs * ux + sn * uy + cx
                        let qy = -sn * ux + cs * uy + cy
                        if !mov.mask.coversBilinear(qx, qy) { continue }
                        let (i1, dx, dy) = mov.sampleWithGradient(qx, qy)
                        let r = gain * i1 + bias - ref.gray.at(x, y)
                        let ar = abs(r)
                        let weight = Double(ar <= huber ? 1 : huber / ar)
                        // Residual Jacobian w.r.t. (tx, ty, α, β, φ):
                        //   ∂q/∂t = −R(−φ),   ∂q/∂φ = (−sinφ·ux + cosφ·uy, −cosφ·ux − sinφ·uy)
                        let jtx = gain * (-cs * dx + sn * dy)
                        let jty = gain * (-sn * dx - cs * dy)
                        let jphi = estimateRoll ? gain * (dx * (-sn * ux + cs * uy) + dy * (-cs * ux - sn * uy)) : 0
                        let j = SIMD8<Double>(Double(jtx), Double(jty), Double(i1), 1, Double(jphi), 0, 0, 0)
                        let wj = weight * j
                        gradient += wj * Double(r)
                        rows[0] += wj[0] * j
                        rows[1] += wj[1] * j
                        rows[2] += wj[2] * j
                        rows[3] += wj[3] * j
                        rows[4] += wj[4] * j
                        n += 1
                    }
                }
                guard n >= Tuning.minSamples else { return nil }
                var hessian = [Double](repeating: 0, count: parameterCount * parameterCount)
                for a in 0..<parameterCount {
                    for b in 0..<parameterCount { hessian[a * parameterCount + b] = rows[a][b] }
                    hessian[a * parameterCount + a] = hessian[a * parameterCount + a] * Tuning.damping + 1e-9
                }
                if !estimateRoll { hessian[parameterCount * parameterCount - 1] = 1 }
                let rhs = (0..<parameterCount).map { -gradient[$0] }
                guard let delta = LinearAlgebra.solve(hessian, size: parameterCount, rhs: rhs) else { break }
                lx += Float(delta[0])
                ly += Float(delta[1])
                gain += Float(delta[2])
                bias += Float(delta[3])
                phi += Float(delta[4])
                if abs(delta[0]) < Tuning.shiftTolerance && abs(delta[1]) < Tuning.shiftTolerance
                    && abs(delta[4]) < Tuning.angleTolerance { break }
            }
            shift = SIMD2(lx * scale, ly * scale)
        }
        guard Tuning.gainRange.contains(gain), shift.x.isFinite, shift.y.isFinite, phi.isFinite,
              abs(phi) < Tuning.maxAngle,
              let rms = residualRMS(reference: reference, moving: moving, shift: shift, angle: phi) else { return nil }
        return AlignmentResult(shift: shift, angle: phi, rms: rms)
    }

    /// Level-0 photometric residual RMS after a least-squares fit of α, β; the common quality
    /// measure for comparing alignment methods. nil if the overlap is too small.
    static func residualRMS(reference: ImagePyramid, moving: ImagePyramid, shift: SIMD2<Float>, angle: Float) -> Float? {
        let ref = reference.levels[0], mov = moving.levels[0]
        let cx = Float(ref.gray.width - 1) / 2, cy = Float(ref.gray.height - 1) / 2
        let cs = cos(angle), sn = sin(angle)
        var a: [Float] = [], b: [Float] = []
        for y in stride(from: 0, to: ref.gray.height, by: 2) {
            let uy = Float(y) - cy - shift.y
            for x in stride(from: 0, to: ref.gray.width, by: 2) where ref.mask.isSet(x, y) {
                let ux = Float(x) - cx - shift.x
                let qx = cs * ux + sn * uy + cx, qy = -sn * ux + cs * uy + cy
                if !mov.mask.coversBilinear(qx, qy) { continue }
                a.append(ref.gray.at(x, y))
                b.append(mov.gray.sample(qx, qy))
            }
        }
        guard a.count > 10 else { return nil }
        let n = Float(a.count)
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var sab: Float = 0, sbb: Float = 0
        for k in a.indices { sab += (a[k] - ma) * (b[k] - mb); sbb += (b[k] - mb) * (b[k] - mb) }
        let alpha = sbb > 0 ? sab / sbb : 1
        var sse: Float = 0
        for k in a.indices { let r = alpha * (b[k] - mb) + ma - a[k]; sse += r * r }
        return (sse / n).squareRoot()
    }

    /// Fallback: exhaustive shift search on the coarsest level maximizing NCC over the overlap.
    static func coarseSearch(reference: ImagePyramid, moving: ImagePyramid) -> SIMD2<Float>? {
        let level = min(reference.levels.count, moving.levels.count) - 1
        let ref = reference.levels[level]
        let mov = moving.levels[level]
        let w = min(ref.gray.width, mov.gray.width)
        let h = min(ref.gray.height, mov.gray.height)
        // Vertical shift up to 1/5 of height, horizontal up to 5/6 of width; overlap ≥ 15 %.
        let maxTy = max(1, h / 5)
        let maxTx = w - w / 6
        let minArea = Int(0.15 * Float(w * h))
        let minCorrelation: Float = 0.5

        var bestScore: Float = -1
        var best = (0, 0)
        for ty in -maxTy...maxTy {
            for tx in -maxTx...maxTx {
                let x0 = max(0, tx), x1 = min(w, w + tx)
                let y0 = max(0, ty), y1 = min(h, h + ty)
                if (x1 - x0) * (y1 - y0) < minArea { continue }
                var sa: Float = 0, sb: Float = 0, saa: Float = 0, sbb: Float = 0, sab: Float = 0
                var n = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let xm = x - tx, ym = y - ty
                        if !ref.mask.isSet(x, y) || !mov.mask.isSet(xm, ym) { continue }
                        let a = ref.gray.at(x, y), b = mov.gray.at(xm, ym)
                        sa += a; sb += b; saa += a * a; sbb += b * b; sab += a * b
                        n += 1
                    }
                }
                if n < minArea / 2 { continue }
                let fn = Float(n)
                let va = saa - sa * sa / fn, vb = sbb - sb * sb / fn
                if va <= 1e-6 || vb <= 1e-6 { continue }
                let ncc = (sab - sa * sb / fn) / (va * vb).squareRoot()
                if ncc > bestScore {
                    bestScore = ncc
                    best = (tx, ty)
                }
            }
        }
        guard bestScore > minCorrelation else { return nil }
        let scale = Float(1 << level)
        return SIMD2(Float(best.0) * scale, Float(best.1) * scale)
    }
}
