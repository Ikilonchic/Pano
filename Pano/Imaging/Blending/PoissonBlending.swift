// Gradient-domain blending (GIST, Levin et al. 2004; Pérez et al. 2003):
// E(I) = Σ_{(p,q)} (I_p − I_q − v_pq)² + λ Σ_p (I_p − C_p)², C = seam composite,
// v_pq = source-frame differences (averaged over both frames on a seam).
// With I = C + δ this is (L + λ)δ = r, r nonzero only on seams; solved by MultigridSolver.

import Foundation

nonisolated enum PoissonBlending {

    /// Canvas pixel count below which the three channels are solved in parallel (three workspaces);
    /// larger canvases solve channels sequentially in one workspace to save memory.
    private static let parallelSolveLimit = 4_000_000

    /// r is nonzero only on seam pixels, so it is stored sparsely.
    private struct SparseRightHandSide {
        var indices: [Int] = []
        var values: [SIMD3<Float>] = []

        mutating func add(_ index: Int, _ value: SIMD3<Float>) {
            indices.append(index)
            values.append(value)
        }
    }

    /// `composite` is consumed so its pixel buffer becomes the result without a copy.
    static func blend(_ placements: [FramePlacement], composite: consuming SeamComposite, lambda: Float) -> RGBAImage {
        let rhs = rightHandSide(placements, composite: composite)
        let mask = composite.pixels.withUnsafeBufferPointer { p in
            (0..<(composite.width * composite.height)).map { p[$0 * 4 + 3] != 0 ? UInt8(1) : 0 }
        }
        let solver = MultigridSolver(width: composite.width, height: composite.height, mask: mask, lambda: lambda)
        var pixels = composite.pixels
        composite.pixels = []

        func solve(channel: Int, in workspace: MultigridSolver.Workspace) {
            workspace.rightHandSide.withUnsafeMutableBufferPointer { b in
                for i in b.indices { b[i] = 0 }
                for (k, index) in rhs.indices.enumerated() { b[index] += rhs.values[k][channel] }
            }
            solver.solve(workspace)
        }

        if composite.width * composite.height < parallelSolveLimit {
            let workspaces = (0..<3).map { _ in solver.makeWorkspace() }
            DispatchQueue.concurrentPerform(iterations: 3) { c in solve(channel: c, in: workspaces[c]) }
            for c in 0..<3 { write(channel: c, workspaces[c].solution, placements: placements, composite: composite, into: &pixels) }
        } else {
            let workspace = solver.makeWorkspace()
            for c in 0..<3 {
                solve(channel: c, in: workspace)
                write(channel: c, workspace.solution, placements: placements, composite: composite, into: &pixels)
            }
        }
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 255 }
        return RGBAImage(width: composite.width, height: composite.height, pixels: pixels)
    }

    /// I = C + δ. The composite is stored as bytes, so C is re-sampled exactly from the labeled
    /// frame and rounding happens only once.
    private static func write(channel c: Int, _ delta: [Float], placements: [FramePlacement],
                              composite: SeamComposite, into pixels: inout [UInt8]) {
        let width = composite.width
        FramePlacement.withViews(placements) { frames in
            delta.withUnsafeBufferPointer { d in
                composite.labels.withUnsafeBufferPointer { labels in
                    pixels.withUnsafeMutableBufferPointer { out in
                        ParallelRows.forEach(height: composite.height) { rows in
                            for y in rows {
                                let canvasY = Float(composite.y0 + y)
                                for x in 0..<width {
                                    let i = y * width + x
                                    guard labels[i] >= 0 else { continue }
                                    let exact = frames[Int(labels[i])].sample(x: Float(composite.x0 + x), y: canvasY)
                                    let base = exact?[c] ?? Float(out[i * 4 + c])
                                    out[i * 4 + c] = PixelMath.byte(base + d[i])
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// On edges between differently labeled pixels, r replaces the jump in C with the mean gradient
    /// of both frames (or of whichever frame is defined).
    private static func rightHandSide(_ placements: [FramePlacement], composite: SeamComposite) -> SparseRightHandSide {
        let width = composite.width, height = composite.height
        let labels = composite.labels
        var rhs = SparseRightHandSide()

        func addEdge(_ p: Int, _ q: Int, pixelP: SIMD2<Int>, pixelQ: SIMD2<Int>) {
            let first = placements[Int(labels[p])], second = placements[Int(labels[q])]
            let px = Float(composite.x0 + pixelP.x), py = Float(composite.y0 + pixelP.y)
            let qx = Float(composite.x0 + pixelQ.x), qy = Float(composite.y0 + pixelQ.y)
            let ap = first.sample(x: px, y: py), aq = first.sample(x: qx, y: qy)
            let bp = second.sample(x: px, y: py), bq = second.sample(x: qx, y: qy)
            let guide: SIMD3<Float>
            if let ap, let aq, let bp, let bq {
                guide = 0.5 * ((ap - aq) + (bp - bq))
            } else if let ap, let aq {
                guide = ap - aq
            } else if let bp, let bq {
                guide = bp - bq
            } else {
                return
            }
            // Exact C_p, C_q: samples of the frames these pixels were taken from.
            let e = guide - ((ap ?? composite.color(p)) - (bq ?? composite.color(q)))
            rhs.add(p, e)
            rhs.add(q, -e)
        }

        for y in 0..<height {
            for x in 0..<width {
                let p = y * width + x
                guard composite.isDefined(p) else { continue }
                if x + 1 < width, composite.isDefined(p + 1), labels[p + 1] != labels[p] {
                    addEdge(p, p + 1, pixelP: SIMD2(x, y), pixelQ: SIMD2(x + 1, y))
                }
                if y + 1 < height, composite.isDefined(p + width), labels[p + width] != labels[p] {
                    addEdge(p, p + width, pixelP: SIMD2(x, y), pixelQ: SIMD2(x, y + 1))
                }
            }
        }
        return rhs
    }
}
