// Exact monotone seam by dynamic programming:
// E(s) = Σ_y c(s(y), y),  |s(y) − s(y−1)| ≤ 1,  c = ‖A − B‖²,
// M(y, x) = c(x, y) + min(M(y−1, x−1), M(y−1, x), M(y−1, x+1)).

import Foundation

nonisolated enum DynamicProgrammingSeamFinder {

    /// Cost of a column where the seam is not allowed (left of the previous seam or outside the overlap).
    private static let forbiddenCost = 1e7
    /// Above any color cost (3·255²) but below `forbiddenCost`, so the seam crosses a moving object
    /// only when it cannot go around it.
    static let ghostPenalty = 1e6

    /// `previous` is the seam of the previous pair; the new seam stays right of it so seams never cross.
    static func findSeam(left: FramePlacement, right: FramePlacement,
                         canvasX0: Int, canvasY0: Int, width: Int, height: Int,
                         previous: SeamRegion?, motion: MotionMask? = nil) -> SeamRegion {
        let start = max(Int(ceil(right.minX)) - canvasX0, 0)
        let end = min(Int(floor(left.maxX)) - canvasX0, width - 1)
        let lowerBound = previous.map { $0.firstRight.map { $0 + 1 } }

        func region(_ seam: [Int]) -> SeamRegion {
            var columns = seam
            if let lowerBound {
                for y in 0..<height { columns[y] = min(max(columns[y], lowerBound[y]), width) }
            }
            let result = SeamRegion.fromColumns(columns, canvasWidth: width)
            return previous.map { result.nested(inside: $0) } ?? result
        }

        guard start <= end else {
            // No overlap: cut at the right frame's edge.
            return region([Int](repeating: min(start, width), count: height))
        }

        let cols = end - start + 1
        // Per-cell costs are independent and computed in parallel strips, then accumulated in place
        // row by row. The motion mask is read through a raw pointer: capturing an array-backed struct
        // in the parallel loop would make cores contend on its refcount.
        let motionWidth = motion?.coarse.width ?? 0, motionHeight = motion?.coarse.height ?? 0
        let motionStep = motion?.step ?? 1
        var acc = (motion?.coarse.data ?? []).withUnsafeBufferPointer { motionData in
            FramePlacement.withViews([left, right]) { frames in
            ParallelRows.makeArray(width: cols, height: height, initial: forbiddenCost) { rows, out in
                for y in rows {
                    let canvasY = Float(canvasY0 + y)
                    let bound = lowerBound?[y] ?? 0
                    for c in 0..<cols where start + c >= bound {
                        let canvasX = Float(canvasX0 + start + c)
                        guard let a = frames[0].sample(x: canvasX, y: canvasY),
                              let b = frames[1].sample(x: canvasX, y: canvasY) else { continue }
                        let d = a - b
                        let ghost = !motionData.isEmpty
                            && motionData[min(y / motionStep, motionHeight - 1) * motionWidth
                                          + min(c / motionStep, motionWidth - 1)] != 0
                        out[y * cols + c] = Double((d * d).sum()) + (ghost ? ghostPenalty : 0)
                    }
                }
            }
            }
        }
        var from = [Int8](repeating: 0, count: cols * height)
        for y in 1..<max(height, 1) {
            let row = (y - 1) * cols
            for c in 0..<cols {
                var bestPrevious = acc[row + c]
                var direction: Int8 = 0
                if c > 0 && acc[row + c - 1] < bestPrevious { bestPrevious = acc[row + c - 1]; direction = -1 }
                if c < cols - 1 && acc[row + c + 1] < bestPrevious { bestPrevious = acc[row + c + 1]; direction = 1 }
                acc[y * cols + c] += bestPrevious
                from[y * cols + c] = direction
            }
        }

        var seam = [Int](repeating: start, count: height)
        var c = 0
        var bestValue = Double.infinity
        let last = (height - 1) * cols
        for k in 0..<cols where acc[last + k] < bestValue {
            bestValue = acc[last + k]
            c = k
        }
        for y in stride(from: height - 1, through: 0, by: -1) {
            seam[y] = start + c
            c += Int(from[y * cols + c])
            c = min(max(c, 0), cols - 1)
        }
        return region(seam)
    }
}
