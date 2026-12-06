// ECC alignment (Evangelidis, Psarakis, 2008): maximize ρ(p) = ⟨ī₀, ī₁(p)⟩ / (‖ī₀‖·‖ī₁(p)‖)
// over p = (tx, ty, φ); ī = zero-mean overlap intensities. Coarse-to-fine, forward additive.

import Foundation

nonisolated extension DirectAligner {

    /// ρ is invariant to affine brightness changes, so α, β are not estimated.
    /// Step: Δp = (GᵀG)⁻¹Gᵀ(λ·ī₀ − ī₁), G = Jacobian of ī₁ w.r.t. p,
    ///   λ = (‖ī₁‖² − ī₁ᵀP ī₁) / (ī₀ᵀī₁ − ī₀ᵀP ī₁),   P = G(GᵀG)⁻¹Gᵀ.
    static func refineECC(reference: ImagePyramid, moving: ImagePyramid,
                          initialShift: SIMD2<Float>, initialAngle: Float = 0, startLevel: Int,
                          estimateRoll: Bool = true) -> AlignmentResult? {
        var shift = initialShift
        var phi = initialAngle
        let top = min(startLevel, reference.levels.count - 1, moving.levels.count - 1)
        let base = reference.levels[0].gray
        let c0x = Float(base.width - 1) / 2, c0y = Float(base.height - 1) / 2
        let np = estimateRoll ? 3 : 2

        for level in stride(from: top, through: 0, by: -1) {
            let scale = Float(1 << level)
            var lx = shift.x / scale, ly = shift.y / scale
            let cx = c0x / scale, cy = c0y / scale
            let ref = reference.levels[level]
            let mov = moving.levels[level]
            let w = ref.gray.width, h = ref.gray.height
            let step = w * h > Tuning.subsamplingArea ? 2 : 1
            let capacity = w * h / (step * step)

            for _ in 0..<Tuning.eccIterations {
                let cs = cos(phi), sn = sin(phi)
                var i0: [Float] = [], i1: [Float] = [], jacobian: [Float] = []
                i0.reserveCapacity(capacity)
                i1.reserveCapacity(capacity)
                jacobian.reserveCapacity(np * capacity)
                for y in stride(from: 0, to: h, by: step) {
                    let uy = Float(y) - cy - ly
                    for x in stride(from: 0, to: w, by: step) {
                        if !ref.mask.isSet(x, y) { continue }
                        let ux = Float(x) - cx - lx
                        let qx = cs * ux + sn * uy + cx
                        let qy = -sn * ux + cs * uy + cy
                        if !mov.mask.coversBilinear(qx, qy) { continue }
                        let (value, dx, dy) = mov.sampleWithGradient(qx, qy)
                        i0.append(ref.gray.at(x, y))
                        i1.append(value)
                        jacobian.append(-cs * dx + sn * dy)
                        jacobian.append(-sn * dx - cs * dy)
                        if estimateRoll { jacobian.append(dx * (-sn * ux + cs * uy) + dy * (-cs * ux - sn * uy)) }
                    }
                }
                let n = i0.count
                guard n >= Tuning.minSamples else { return nil }
                // Zero-mean the intensity vectors and Jacobian columns.
                let m0 = i0.reduce(0, +) / Float(n), m1 = i1.reduce(0, +) / Float(n)
                var columnMean = [Float](repeating: 0, count: np)
                for k in 0..<n { for a in 0..<np { columnMean[a] += jacobian[k * np + a] } }
                for a in 0..<np { columnMean[a] /= Float(n) }
                var hessian = [Double](repeating: 0, count: np * np)
                var g0 = [Double](repeating: 0, count: np), g1 = [Double](repeating: 0, count: np)
                var n00 = 0.0, n11 = 0.0, n01 = 0.0
                for k in 0..<n {
                    let a0 = Double(i0[k] - m0), a1 = Double(i1[k] - m1)
                    n00 += a0 * a0; n11 += a1 * a1; n01 += a0 * a1
                    for a in 0..<np {
                        let ga = Double(jacobian[k * np + a] - columnMean[a])
                        g0[a] += ga * a0
                        g1[a] += ga * a1
                        for b in a..<np { hessian[a * np + b] += ga * Double(jacobian[k * np + b] - columnMean[b]) }
                    }
                }
                for a in 0..<np {
                    for b in 0..<a { hessian[a * np + b] = hessian[b * np + a] }
                    hessian[a * np + a] = hessian[a * np + a] * Tuning.damping + 1e-12
                }
                guard let h1 = LinearAlgebra.solve(hessian, size: np, rhs: g1),
                      let h0 = LinearAlgebra.solve(hessian, size: np, rhs: g0) else { break }
                var proj11 = 0.0, proj01 = 0.0, proj00 = 0.0
                for a in 0..<np { proj11 += g1[a] * h1[a]; proj01 += g0[a] * h1[a]; proj00 += g0[a] * h0[a] }
                let num = n11 - proj11, den = n01 - proj01
                let lambda = den > 1e-12 ? num / den : ((n11 - proj11) / max(n00 - proj00, 1e-12)).squareRoot()
                // Δp = λ·(GᵀG)⁻¹Gᵀī₀ − (GᵀG)⁻¹Gᵀī₁
                let delta = (0..<np).map { lambda * h0[$0] - h1[$0] }
                lx += Float(delta[0])
                ly += Float(delta[1])
                if estimateRoll { phi += Float(delta[2]) }
                if abs(delta[0]) < Tuning.shiftTolerance && abs(delta[1]) < Tuning.shiftTolerance
                    && (!estimateRoll || abs(delta[2]) < Tuning.angleTolerance) { break }
            }
            shift = SIMD2(lx * scale, ly * scale)
        }
        guard shift.x.isFinite, shift.y.isFinite, phi.isFinite, abs(phi) < Tuning.maxAngle,
              let rms = residualRMS(reference: reference, moving: moving, shift: shift, angle: phi) else { return nil }
        return AlignmentResult(shift: shift, angle: phi, rms: rms)
    }
}
