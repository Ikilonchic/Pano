// Full 3-DOF camera rotation per frame (handles a camera tilted up/down, which shift + roll cannot):
//   E(R₁, …, Rₙ) = Σ_pairs Σ_points ρ_δ(‖Rᵢ·a − Rⱼ·b‖),  a, b = unit camera rays, ρ_δ = Huber.
// Solver: Gauss–Newton + IRLS with update R ← R·exp([δ]×), first frame fixed. World vertical is the
// direction most perpendicular to all frames' x axes; frames are then reprojected onto a common cylinder.

import Foundation
import simd

nonisolated enum RotationModel {

    private enum Tuning {
        /// Each frame is paired with this many following frames.
        static let neighbours = 2
        /// Match search window around the current placement (alignment-level pixels).
        static let matchWindow = SIMD2<Float>(40, 40)
        /// RANSAC inlier threshold (alignment-level pixels); looser than in pairwise alignment
        /// because these deviations (frame tilt) are exactly what the model must explain.
        static let inlierThreshold: Float = 12
        /// Fewer matches means an unreliable pair (blank wall, narrow overlap).
        static let minMatches = 15
        /// Weight of placement-derived prior points: weak when real matches exist, full otherwise.
        static let priorWeightWithMatches = 0.05
        static let priorWeightAlone = 1.0
        /// Huber threshold, radians (≈ 5 px at f ≈ 1260).
        static let huber = 0.004
        static let iterations = 20
        /// Weak Levenberg damping on the diagonal, as in pairwise alignment.
        static let damping = 1.0001
        /// Reject the solution (fall back to shift + roll) beyond this tilt or mean ray misfit in pixels.
        static let maxTilt = 25 * Double.pi / 180
        static let maxMisfitPixels = 15.0
        /// Border sampling step when computing a frame's footprint on the cylinder.
        static let footprintStep = 8
    }

    typealias Rotation = simd_double3x3

    private struct Pair {
        let i: Int
        let j: Int
        var a: [SIMD3<Double>]
        var b: [SIMD3<Double>]
        let weight: Double
        /// Real keypoint matches rather than points derived from the current placement.
        var measured = false
    }

    // MARK: - Rotation estimation

    /// Camera-to-world rotations (world y points down, z is the mean shooting direction), or nil
    /// if the model cannot be estimated reliably. `positions`, `angles` come from pairwise alignment
    /// (full-size cylindrical frames); keypoints are on frames downscaled by `scale`.
    static func estimate(warped: [WarpedFrame], keypoints: [[Keypoint]], descriptors: [[BinaryDescriptor]],
                         positions: [SIMD2<Float>], angles: [Float], focal: Float, scale: Float) -> [Rotation]? {
        let n = warped.count
        guard n >= 2 else { return nil }
        let f = Double(focal)

        /// Full-size cylindrical frame point → unit camera ray.
        func ray(_ u: Double, _ v: Double, _ frame: WarpedFrame) -> SIMD3<Double> {
            let theta = (u - Double(frame.image.width - 1) / 2) / f
            let h = (v - Double(frame.image.height - 1) / 2) / f
            return simd_normalize(SIMD3(sin(theta), h, cos(theta)))
        }

        var pairs: [Pair] = []
        for i in 0..<n {
            for j in (i + 1)..<min(n, i + 1 + Tuning.neighbours) {
                // The offset between the frames is known on the canvas; keypoints live in frame i's own
                // coordinates, which are turned by its accumulated roll.
                let offset = (positions[j] - positions[i]) / scale
                let ca = cos(angles[i]), sa = sin(angles[i])
                let shift = SIMD2<Float>(ca * offset.x + sa * offset.y, -sa * offset.x + ca * offset.y)
                guard abs(shift.x) < Float(warped[i].image.width) / scale - 20 else { continue }
                let matches = FeatureDetector.match(query: keypoints[i], queryDescriptors: descriptors[i],
                                                    train: keypoints[j], trainDescriptors: descriptors[j],
                                                    expectedShift: shift, window: Tuning.matchWindow)
                guard let t = RobustEstimator.translation(query: keypoints[i], train: keypoints[j], matches: matches,
                                                          threshold: Tuning.inlierThreshold,
                                                          minInliers: Tuning.minMatches) else { continue }
                var pair = Pair(i: i, j: j, a: [], b: [], weight: 1, measured: true)
                for m in matches {
                    let q = keypoints[i][m.queryIndex], r = keypoints[j][m.trainIndex]
                    let d = SIMD2<Float>(Float(q.x - r.x), Float(q.y - r.y)) - t.shift
                    guard simd_length(d) < Tuning.inlierThreshold else { continue }
                    let s = Double(scale)
                    pair.a.append(ray(Double(q.x) * s + 0.5, Double(q.y) * s + 0.5, warped[i]))
                    pair.b.append(ray(Double(r.x) * s + 0.5, Double(r.y) * s + 0.5, warped[j]))
                }
                if pair.a.count >= Tuning.minMatches { pairs.append(pair) }
            }
        }
        // Neighbours are always linked by placement-derived points so the chain doesn't break on a
        // blank wall and ill-conditioned angles (few clustered matches) don't diverge.
        for i in 0..<(n - 1) {
            let matched = pairs.contains { $0.i == i && $0.j == i + 1 }
            let prior = priorPair(i, warped: warped, positions: positions, angles: angles, ray: ray,
                                  weight: matched ? Tuning.priorWeightWithMatches : Tuning.priorWeightAlone)
            if let prior { pairs.append(prior) } else if !matched { return nil }
        }

        // Initial guess from pairwise alignment: yaw from x position, pitch from y, roll from angle.
        let c0 = Double(warped[0].image.width - 1) / 2
        var rotations: [Rotation] = (0..<n).map { k in
            let theta = (Double(positions[k].x) + Double(warped[k].image.width - 1) / 2 - c0) / f
            return rotationY(theta) * rotationX(-atan(Double(positions[k].y) / f)) * rotationZ(Double(angles[k]))
        }
        optimize(&rotations, pairs: pairs)

        // Misfit over real matches only: without them the model adds nothing.
        var sum = 0.0, count = 0
        for p in pairs where p.measured {
            for (a, b) in zip(p.a, p.b) { sum += simd_length_squared(rotations[p.i] * a - rotations[p.j] * b); count += 1 }
        }
        guard count > 0, (sum / Double(count)).squareRoot() * f < Tuning.maxMisfitPixels else { return nil }

        let leveled = level(rotations)
        for r in leveled {
            let pitch = asin(min(max(r.columns.2.y, -1), 1))
            let roll = atan2(r.columns.0.y, r.columns.1.y)
            guard abs(pitch) < Tuning.maxTilt, abs(roll) < Tuning.maxTilt else { return nil }
        }
        return leveled
    }

    /// Correspondences implied by the current placement: a grid of points in the neighbours' overlap.
    private static func priorPair(_ i: Int, warped: [WarpedFrame], positions: [SIMD2<Float>], angles: [Float],
                                  ray: (Double, Double, WarpedFrame) -> SIMD3<Double>, weight: Double) -> Pair? {
        let j = i + 1
        // No margin for roll: with large accumulated roll it would eat the whole overlap.
        let x0 = positions[j].x + 60, x1 = positions[i].x + Float(warped[i].image.width) - 60
        guard x1 > x0 else { return nil }
        func local(_ q: SIMD2<Float>, _ k: Int) -> SIMD2<Float> {
            let c = SIMD2<Float>(Float(warped[k].image.width - 1) / 2, Float(warped[k].image.height - 1) / 2)
            let u = q - positions[k] - c
            let ca = cos(angles[k]), sa = sin(angles[k])
            return SIMD2(ca * u.x + sa * u.y, -sa * u.x + ca * u.y) + c
        }
        var pair = Pair(i: i, j: j, a: [], b: [], weight: weight)
        let height = Float(warped[i].image.height)
        for x in stride(from: x0, through: x1, by: max(1, (x1 - x0) / 4)) {
            for y in stride(from: positions[i].y + 100, through: positions[i].y + height - 100, by: 200) {
                let la = local(SIMD2(x, y), i), lb = local(SIMD2(x, y), j)
                pair.a.append(ray(Double(la.x), Double(la.y), warped[i]))
                pair.b.append(ray(Double(lb.x), Double(lb.y), warped[j]))
            }
        }
        return pair.a.isEmpty ? nil : pair
    }

    /// Gauss–Newton with Huber weights; unknowns are rotation increments of all frames but the first.
    private static func optimize(_ rotations: inout [Rotation], pairs: [Pair]) {
        let n = rotations.count, m = 3 * (n - 1)
        for _ in 0..<Tuning.iterations {
            var normal = [Double](repeating: 0, count: m * m), gradient = [Double](repeating: 0, count: m)
            for p in pairs {
                for (a, b) in zip(p.a, p.b) {
                    let r = rotations[p.i] * a - rotations[p.j] * b
                    let length = simd_length(r)
                    let w = p.weight * (length <= Tuning.huber ? 1 : Tuning.huber / length)
                    // ∂r/∂δ_i = −R_i·[a]×,   ∂r/∂δ_j = R_j·[b]×
                    let blocks = [(p.i, -1 * (rotations[p.i] * skew(a))), (p.j, rotations[p.j] * skew(b))]
                        .filter { $0.0 > 0 }
                    for (ki, A) in blocks {
                        let oi = 3 * (ki - 1)
                        for c in 0..<3 { gradient[oi + c] += w * simd_dot(A[c], r) }
                        for (kj, B) in blocks {
                            let oj = 3 * (kj - 1)
                            for c1 in 0..<3 { for c2 in 0..<3 { normal[(oi + c1) * m + oj + c2] += w * simd_dot(A[c1], B[c2]) } }
                        }
                    }
                }
            }
            for k in 0..<m { normal[k * m + k] = normal[k * m + k] * Tuning.damping + 1e-9 }
            guard let step = LinearAlgebra.solve(normal, size: m, rhs: gradient.map { -$0 }) else { return }
            for k in 1..<n {
                let o = 3 * (k - 1)
                rotations[k] = rotations[k] * exponential(SIMD3(step[o], step[o + 1], step[o + 2]))
            }
            if step.map(abs).max() ?? 0 < 1e-7 { break }
        }
    }

    /// World frame: y = vertical (smallest eigenvector of Σ xₖxₖᵀ, xₖ = frame k's x axis),
    /// z = mean shooting direction projected onto the horizontal plane.
    private static func level(_ rotations: [Rotation]) -> [Rotation] {
        var scatter = Rotation()
        for r in rotations {
            let x = r.columns.0
            scatter += Rotation(rows: [x * x.x, x * x.y, x * x.z])
        }
        var down = smallestEigenvector(scatter)
        if rotations.map({ simd_dot($0.columns.1, down) }).reduce(0, +) < 0 { down = -down }
        // For a near-360° panorama the mean degenerates (directions cancel); use the first frame then.
        var forward = rotations.map(\.columns.2).reduce(SIMD3<Double>(), +)
        if simd_length(forward) < 0.5 * Double(rotations.count) { forward = rotations[0].columns.2 }
        forward = simd_normalize(forward - simd_dot(forward, down) * down)
        let right = simd_cross(down, forward)
        let world = Rotation(rows: [right, down, forward])
        return rotations.map { world * $0 }
    }

    // MARK: - Reprojection

    /// Cylinder point (θ, h) is world ray d = (sin θ, h, cos θ); in the camera c = Rᵀ·d, in the image
    /// x = f·c_x/c_z + cx, y = f·c_y/c_z + cy. Width is the θ range covered by every row (side edges
    /// curve on the cylinder), height the full h range. `origin` is in cylinder pixels. `azimuth` is
    /// the unwrapped frame direction; footprint angles are taken near it so a frame at ±180° isn't split.
    static func reproject(_ image: RGBAImage, rotation: Rotation, focal: Float,
                          azimuth: Double) -> (frame: WarpedFrame, origin: SIMD2<Float>)? {
        let f = Double(focal)
        let w = image.width, h = image.height
        let cx = Double(w - 1) / 2, cy = Double(h - 1) / 2
        func cylinder(_ x: Double, _ y: Double) -> (theta: Double, h: Double) {
            let d = rotation * SIMD3((x - cx) / f, (y - cy) / f, 1)
            let theta = azimuth + remainder(atan2(d.x, d.z) - azimuth, 2 * .pi)
            return (theta, d.y / (d.x * d.x + d.z * d.z).squareRoot())
        }
        var theta = (-Double.infinity, Double.infinity), height = (Double.infinity, -Double.infinity)
        let step = Tuning.footprintStep
        let rows = Array(stride(from: 0, to: h - 1, by: step)) + [h - 1]
        let columns = Array(stride(from: 0, to: w - 1, by: step)) + [w - 1]
        for y in rows {
            theta.0 = max(theta.0, cylinder(0, Double(y)).theta)
            theta.1 = min(theta.1, cylinder(Double(w - 1), Double(y)).theta)
            for x in [0, w - 1] { let p = cylinder(Double(x), Double(y)); height = (min(height.0, p.h), max(height.1, p.h)) }
        }
        for x in columns {
            for y in [0, h - 1] { let p = cylinder(Double(x), Double(y)); height = (min(height.0, p.h), max(height.1, p.h)) }
        }
        let u0 = Int(ceil(theta.0 * f)), u1 = Int(floor(theta.1 * f))
        let v0 = Int(ceil(height.0 * f)), v1 = Int(floor(height.1 * f))
        guard u1 > u0, v1 > v0 else { return nil }
        let outW = u1 - u0 + 1, outH = v1 - v0 + 1

        var colSin = [Double](repeating: 0, count: outW), colCos = colSin
        for u in 0..<outW {
            let t = Double(u + u0) / f
            colSin[u] = sin(t)
            colCos[u] = cos(t)
        }
        let rt = rotation.transpose
        var out = [UInt8](repeating: 0, count: outW * outH * 4)
        image.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for v in 0..<outH {
                    let hv = Double(v + v0) / f
                    for u in 0..<outW {
                        let c = rt * SIMD3(colSin[u], hv, colCos[u])
                        guard c.z > 1e-3 else { continue }
                        let x = f * c.x / c.z + cx, y = f * c.y / c.z + cy
                        guard x >= 0, y >= 0, x <= Double(w - 1), y <= Double(h - 1) else { continue }
                        let color = BilinearTap(x: Float(x), y: Float(y), width: w, height: h).sampleRGB(src)
                        let i = (v * outW + u) * 4
                        dst[i] = PixelMath.byte(color.x)
                        dst[i + 1] = PixelMath.byte(color.y)
                        dst[i + 2] = PixelMath.byte(color.z)
                        dst[i + 3] = 255
                    }
                }
            }
        }
        // Fully filled rows, for rectangular cropping of the panorama.
        var top = outH, bottom = -1
        for v in 0..<outH where (0..<outW).allSatisfy({ out[(v * outW + $0) * 4 + 3] == 255 }) {
            top = min(top, v)
            bottom = max(bottom, v)
        }
        if bottom < top { top = 0; bottom = outH - 1 }
        return (WarpedFrame(image: RGBAImage(width: outW, height: outH, pixels: out), fullRows: top...bottom),
                SIMD2(Float(u0), Float(v0)))
    }

    /// Positions are relative to the top-left of the union of footprints.
    static func reprojectAll(_ images: [RGBAImage], rotations: [Rotation],
                             focal: Float) -> (frames: [WarpedFrame], positions: [SIMD2<Float>])? {
        // Azimuths unwrapped in shooting order (neighbours differ by less than 180°).
        var azimuths: [Double] = []
        for r in rotations {
            let raw = atan2(r.columns.2.x, r.columns.2.z)
            azimuths.append(azimuths.last.map { $0 + remainder(raw - $0, 2 * .pi) } ?? raw)
        }
        let results = LockedArray<(frame: WarpedFrame, origin: SIMD2<Float>)>(count: images.count)
        DispatchQueue.concurrentPerform(iterations: images.count) { k in
            results[k] = reproject(images[k], rotation: rotations[k], focal: focal, azimuth: azimuths[k])
        }
        guard let all = results.completeValues else { return nil }
        let minimum = all.map(\.origin).reduce(SIMD2<Float>(.infinity, .infinity)) { simd_min($0, $1) }
        return (all.map(\.frame), all.map { $0.origin - minimum })
    }

    // MARK: - Storage

    /// Row-major 9 values (project.json).
    static func encode(_ r: Rotation) -> [Double] {
        (0..<3).flatMap { row in (0..<3).map { r[$0][row] } }
    }

    static func decode(_ values: [Double]) -> Rotation? {
        guard values.count == 9 else { return nil }
        return Rotation(rows: [SIMD3(values[0], values[1], values[2]), SIMD3(values[3], values[4], values[5]),
                               SIMD3(values[6], values[7], values[8])])
    }

    // MARK: - Rotations

    private static func skew(_ v: SIMD3<Double>) -> Rotation {
        Rotation(rows: [SIMD3(0, -v.z, v.y), SIMD3(v.z, 0, -v.x), SIMD3(-v.y, v.x, 0)])
    }

    /// Rodrigues' formula: exp([ω]×).
    private static func exponential(_ w: SIMD3<Double>) -> Rotation {
        let angle = simd_length(w)
        guard angle > 1e-12 else { return matrix_identity_double3x3 + skew(w) }
        let k = skew(w / angle)
        return matrix_identity_double3x3 + sin(angle) * k + (1 - cos(angle)) * (k * k)
    }

    private static func rotationX(_ a: Double) -> Rotation {
        Rotation(rows: [SIMD3(1, 0, 0), SIMD3(0, cos(a), -sin(a)), SIMD3(0, sin(a), cos(a))])
    }

    private static func rotationY(_ a: Double) -> Rotation {
        Rotation(rows: [SIMD3(cos(a), 0, sin(a)), SIMD3(0, 1, 0), SIMD3(-sin(a), 0, cos(a))])
    }

    private static func rotationZ(_ a: Double) -> Rotation {
        Rotation(rows: [SIMD3(cos(a), -sin(a), 0), SIMD3(sin(a), cos(a), 0), SIMD3(0, 0, 1)])
    }

    /// Eigenvector of a symmetric 3×3 with the smallest eigenvalue (Jacobi rotations).
    private static func smallestEigenvector(_ m: Rotation) -> SIMD3<Double> {
        var a = (0..<3).map { r in (0..<3).map { c in m[c][r] } }
        var v: [[Double]] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        for _ in 0..<50 {
            for (p, q) in [(0, 1), (0, 2), (1, 2)] where abs(a[p][q]) > 1e-15 {
                let angle = 0.5 * atan2(2 * a[p][q], a[q][q] - a[p][p])
                let c = cos(angle), s = sin(angle)
                for k in 0..<3 {
                    let kp = a[k][p], kq = a[k][q]
                    a[k][p] = c * kp - s * kq
                    a[k][q] = s * kp + c * kq
                }
                for k in 0..<3 {
                    let pk = a[p][k], qk = a[q][k]
                    a[p][k] = c * pk - s * qk
                    a[q][k] = s * pk + c * qk
                }
                for k in 0..<3 {
                    let kp = v[k][p], kq = v[k][q]
                    v[k][p] = c * kp - s * kq
                    v[k][q] = s * kp + c * kq
                }
            }
        }
        let i = (0..<3).min { a[$0][$0] < a[$1][$1] }!
        return simd_normalize(SIMD3(v[0][i], v[1][i], v[2][i]))
    }
}
