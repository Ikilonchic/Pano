// Geometric multigrid for the screened Poisson equation (s·L + λ)·x = b on an arbitrary mask,
// where L is the graph Laplacian of the 4-connected masked pixels and s = 1/4^level.
// V-cycle with red-black Gauss–Seidel smoothing.

import Foundation

nonisolated struct MultigridSolver: Sendable {

    nonisolated struct Level: Sendable {
        let width: Int
        let height: Int
        let mask: [UInt8]
        /// Number of masked 4-neighbors per pixel (diagonal of L).
        let neighbors: [UInt8]
        /// 1 / (number of masked child pixels), used to average the residual during restriction.
        let inverseChildCount: [Float]
        /// Laplacian scale on this level: 1 / 4^level.
        let scale: Float
    }

    private static let maxLevels = 14
    private static let coarsestSide = 12
    private static let preSmoothingSweeps = 3
    private static let postSmoothingSweeps = 3
    private static let coarsestSweeps = 80

    let levels: [Level]
    let lambda: Float

    init(width: Int, height: Int, mask: [UInt8], lambda: Float) {
        self.lambda = lambda
        var result: [Level] = []
        var w = width, h = height, m = mask
        var scale: Float = 1
        var childInverse = [Float]()
        while true {
            let neighbors = Self.neighborCounts(width: w, height: h, mask: m)
            let isCoarsest = min(w, h) <= Self.coarsestSide || result.count + 1 >= Self.maxLevels
            var coarseMask: [UInt8] = []
            var coarseCount: [Float] = []
            let cw = (w + 1) / 2, ch = (h + 1) / 2
            if !isCoarsest {
                coarseMask = [UInt8](repeating: 0, count: cw * ch)
                coarseCount = [Float](repeating: 0, count: cw * ch)
                for y in 0..<h {
                    for x in 0..<w where m[y * w + x] != 0 {
                        let ci = (y / 2) * cw + x / 2
                        coarseMask[ci] = 1
                        coarseCount[ci] += 1
                    }
                }
            }
            result.append(Level(width: w, height: h, mask: m, neighbors: neighbors,
                                inverseChildCount: childInverse, scale: scale))
            if isCoarsest { break }
            childInverse = coarseCount.map { $0 > 0 ? 1 / $0 : 0 }
            w = cw; h = ch; m = coarseMask
            scale /= 4
        }
        levels = result
    }

    private static func neighborCounts(width w: Int, height h: Int, mask m: [UInt8]) -> [UInt8] {
        var counts = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w where m[y * w + x] != 0 {
                var c: UInt8 = 0
                if x > 0 && m[y * w + x - 1] != 0 { c += 1 }
                if x < w - 1 && m[y * w + x + 1] != 0 { c += 1 }
                if y > 0 && m[(y - 1) * w + x] != 0 { c += 1 }
                if y < h - 1 && m[(y + 1) * w + x] != 0 { c += 1 }
                counts[y * w + x] = c
            }
        }
        return counts
    }

    /// Per-level buffers, allocated once and reused across V-cycles and solves (e.g. the three color channels).
    /// The residual is never stored: it is restricted, or its norm taken, as it is computed, which on a large
    /// canvas saves a third of the solver's memory.
    final class Workspace: @unchecked Sendable {
        fileprivate var solutions: [[Float]]
        fileprivate var rightSides: [[Float]]

        fileprivate init(levels: [Level]) {
            solutions = levels.map { [Float](repeating: 0, count: $0.width * $0.height) }
            rightSides = solutions
        }

        var rightHandSide: [Float] {
            get { rightSides[0] }
            _modify { yield &rightSides[0] }
        }

        var solution: [Float] { solutions[0] }
    }

    func makeWorkspace() -> Workspace { Workspace(levels: levels) }

    /// Stops when ‖r‖ < tolerance·‖b‖ or after `maxCycles` V-cycles.
    func solve(_ workspace: Workspace, maxCycles: Int = 12, tolerance: Float = 1e-3) {
        let top = levels[0]
        for i in workspace.solutions[0].indices { workspace.solutions[0][i] = 0 }
        let bNorm = Self.norm(workspace.rightSides[0], mask: top.mask)
        guard bNorm > 0 else { return }
        for _ in 0..<maxCycles {
            vCycle(0, solutions: &workspace.solutions, rightSides: &workspace.rightSides)
            if residualNorm(top, workspace.solutions[0], workspace.rightSides[0]) < tolerance * bNorm { break }
        }
    }

    func solve(rhs: [Float], maxCycles: Int = 12, tolerance: Float = 1e-3) -> [Float] {
        let workspace = makeWorkspace()
        workspace.rightHandSide = rhs
        solve(workspace, maxCycles: maxCycles, tolerance: tolerance)
        return workspace.solution
    }

    private func vCycle(_ l: Int, solutions: inout [[Float]], rightSides: inout [[Float]]) {
        let level = levels[l]
        if l == levels.count - 1 {
            smooth(level, &solutions[l], rightSides[l], sweeps: Self.coarsestSweeps)
            return
        }
        smooth(level, &solutions[l], rightSides[l], sweeps: Self.preSmoothingSweeps)
        let coarse = levels[l + 1]
        var coarseRightSide = rightSides[l + 1]
        rightSides[l + 1] = []
        restrictResidual(level, solutions[l], rightSides[l], coarse: coarse, into: &coarseRightSide)
        rightSides[l + 1] = coarseRightSide
        for i in solutions[l + 1].indices { solutions[l + 1][i] = 0 }
        vCycle(l + 1, solutions: &solutions, rightSides: &rightSides)
        prolongAdd(solutions[l + 1], coarse: coarse, fine: level, into: &solutions[l])
        smooth(level, &solutions[l], rightSides[l], sweeps: Self.postSmoothingSweeps)
    }

    /// Red-black Gauss–Seidel: xᵢ = (bᵢ + s·Σⱼ xⱼ) / (s·nᵢ + λ).
    private func smooth(_ level: Level, _ x: inout [Float], _ b: [Float], sweeps: Int) {
        let w = level.width, h = level.height, s = level.scale, lam = lambda
        level.mask.withUnsafeBufferPointer { m in
            level.neighbors.withUnsafeBufferPointer { nb in
                b.withUnsafeBufferPointer { bb in
                    x.withUnsafeMutableBufferPointer { xx in
                        for _ in 0..<sweeps {
                            for color in 0...1 {
                                for y in 0..<h {
                                    var xPos = (y + color) & 1
                                    while xPos < w {
                                        let i = y * w + xPos
                                        if m[i] != 0 {
                                            var sum: Float = 0
                                            if xPos > 0 && m[i - 1] != 0 { sum += xx[i - 1] }
                                            if xPos < w - 1 && m[i + 1] != 0 { sum += xx[i + 1] }
                                            if y > 0 && m[i - w] != 0 { sum += xx[i - w] }
                                            if y < h - 1 && m[i + w] != 0 { sum += xx[i + w] }
                                            xx[i] = (bb[i] + s * sum) / (s * Float(nb[i]) + lam)
                                        }
                                        xPos += 2
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Residual r = b − (s·L + λ)·x at each masked pixel, passed to `body` in row order.
    @inline(__always)
    private func forEachResidual(_ level: Level, _ x: [Float], _ b: [Float], _ body: (_ index: Int, _ x: Int, _ y: Int, Float) -> Void) {
        let w = level.width, h = level.height, s = level.scale, lam = lambda
        level.mask.withUnsafeBufferPointer { m in
            level.neighbors.withUnsafeBufferPointer { nb in
                x.withUnsafeBufferPointer { xx in
                    b.withUnsafeBufferPointer { bb in
                        for y in 0..<h {
                            for xPos in 0..<w {
                                let i = y * w + xPos
                                if m[i] == 0 { continue }
                                var sum: Float = 0
                                if xPos > 0 && m[i - 1] != 0 { sum += xx[i - 1] }
                                if xPos < w - 1 && m[i + 1] != 0 { sum += xx[i + 1] }
                                if y > 0 && m[i - w] != 0 { sum += xx[i - w] }
                                if y < h - 1 && m[i + w] != 0 { sum += xx[i + w] }
                                body(i, xPos, y, bb[i] - (s * (Float(nb[i]) * xx[i] - sum) + lam * xx[i]))
                            }
                        }
                    }
                }
            }
        }
    }

    private func residualNorm(_ level: Level, _ x: [Float], _ b: [Float]) -> Float {
        var sum: Double = 0
        forEachResidual(level, x, b) { _, _, _, r in sum += Double(r) * Double(r) }
        return Float(sum.squareRoot())
    }

    /// Restriction of the residual: average over the masked child pixels.
    private func restrictResidual(_ fine: Level, _ x: [Float], _ b: [Float], coarse: Level, into out: inout [Float]) {
        let coarseWidth = coarse.width
        out.withUnsafeMutableBufferPointer { o in
            for i in o.indices { o[i] = 0 }
            forEachResidual(fine, x, b) { _, xPos, y, r in o[(y / 2) * coarseWidth + xPos / 2] += r }
            coarse.inverseChildCount.withUnsafeBufferPointer { inverse in
                for i in o.indices { o[i] *= inverse[i] }
            }
        }
    }

    /// Bilinear prolongation with weights renormalized at mask borders.
    /// Coarse pixel center (X, Y) lies at (2X + 0.5, 2Y + 0.5) on the fine grid.
    private func prolongAdd(_ e: [Float], coarse: Level, fine: Level, into x: inout [Float]) {
        let cw = coarse.width, ch = coarse.height
        for y in 0..<fine.height {
            let cy = (Float(y) + 0.5) / 2 - 0.5
            let y0 = Int(floor(cy))
            let fy = cy - Float(y0)
            for xPos in 0..<fine.width {
                let i = y * fine.width + xPos
                if fine.mask[i] == 0 { continue }
                let cx = (Float(xPos) + 0.5) / 2 - 0.5
                let x0 = Int(floor(cx))
                let fx = cx - Float(x0)
                var acc: Float = 0, weightSum: Float = 0
                for dy in 0...1 {
                    let yy = y0 + dy
                    if yy < 0 || yy >= ch { continue }
                    let wy = dy == 0 ? 1 - fy : fy
                    for dx in 0...1 {
                        let xx = x0 + dx
                        if xx < 0 || xx >= cw { continue }
                        let ci = yy * cw + xx
                        if coarse.mask[ci] == 0 { continue }
                        let weight = wy * (dx == 0 ? 1 - fx : fx)
                        acc += weight * e[ci]
                        weightSum += weight
                    }
                }
                if weightSum > 0 { x[i] += acc / weightSum }
            }
        }
    }

    private static func norm(_ v: [Float], mask: [UInt8]) -> Float {
        var s: Double = 0
        for i in v.indices where mask[i] != 0 { s += Double(v[i]) * Double(v[i]) }
        return Float(s.squareRoot())
    }
}
