// Seam as a minimum s–t cut (Kwatra et al. 2003; Boykov, Veksler, Zabih 2001):
// E(L) = Σ_{(p,q): Lₚ≠L_q} c(p, q),  c(p, q) = ‖A(p) − B(p)‖ + ‖A(q) − B(q)‖ + ε.
// Unlike the DP seam (cost ‖A − B‖² per seam pixel) the cut may turn back and cross a row more than once.
// Max flow via Dinic (MaxFlow.swift).

import Foundation

nonisolated enum GraphCutSeamFinder {

    /// Node budget that keeps the cut well under a second; larger overlaps are binned into cells.
    private static let maxNodes = 40_000.0
    /// Effectively infinite capacity for hard-constrained cells.
    private static let terminalCapacity: Float = 1e9
    /// ε in the edge cost: with identical frames the seam prefers to be shorter.
    private static let edgeEpsilon: Float = 1
    /// Added to the color difference in moving cells, making a cut through the object very expensive.
    private static let ghostPenalty: Float = 5_000

    private enum Terminal { case free, source, sink }

    /// `previous` is the seam of the previous pair; pixels left of it stay on the left.
    static func findSeam(left: FramePlacement, right: FramePlacement,
                         canvasX0: Int, canvasY0: Int, width: Int, height: Int,
                         previous: SeamRegion?, motion: MotionMask? = nil) -> SeamRegion {
        let start = max(Int(ceil(right.minX)) - canvasX0, 0)
        let end = min(Int(floor(left.maxX)) - canvasX0, width - 1)
        guard start < end else {
            let region = SeamRegion.fromColumns([Int](repeating: min(start, width), count: height), canvasWidth: width)
            return previous.map { region.nested(inside: $0) } ?? region
        }
        let overlapWidth = end - start + 1
        let cell = max(1, Int(ceil((Double(overlapWidth * height) / maxNodes).squareRoot())))
        let gw = (overlapWidth + cell - 1) / cell, gh = (height + cell - 1) / cell
        let n = gw * gh
        let source = n, sink = n + 1

        // ‖A − B‖ at cell centers. Hard constraints, highest priority first: previous seam →
        // frame coverage (only A → source, only B → sink) → overlap edges (left → source, right → sink).
        var diff = [Float](repeating: 0, count: n)
        var terminal = [Terminal](repeating: .free, count: n)
        for gy in 0..<gh {
            let y = min(gy * cell + cell / 2, height - 1)
            let canvasY = Float(canvasY0 + y)
            for gx in 0..<gw {
                let x = start + min(gx * cell + cell / 2, overlapWidth - 1)
                let canvasX = Float(canvasX0 + x)
                let i = gy * gw + gx
                let a = left.sample(x: canvasX, y: canvasY), b = right.sample(x: canvasX, y: canvasY)
                switch (a, b) {
                case let (a?, b?):
                    let d = a - b
                    diff[i] = (d * d).sum().squareRoot()
                    if let motion, motion.isSet(x - start, y) { diff[i] += ghostPenalty }
                    if gx == 0 { terminal[i] = .source } else if gx == gw - 1 { terminal[i] = .sink }
                case (nil, _?):
                    terminal[i] = .sink
                default:
                    terminal[i] = .source
                }
                if let previous, !previous.isRight(x, y) { terminal[i] = .source }
            }
        }

        var graph = MaxFlow(nodes: n + 2)
        for gy in 0..<gh {
            for gx in 0..<gw {
                let i = gy * gw + gx
                switch terminal[i] {
                case .source: graph.addEdge(from: source, to: i, capacity: terminalCapacity, reverseCapacity: 0)
                case .sink: graph.addEdge(from: i, to: sink, capacity: terminalCapacity, reverseCapacity: 0)
                case .free: break
                }
                if gx + 1 < gw {
                    let c = diff[i] + diff[i + 1] + edgeEpsilon
                    graph.addEdge(from: i, to: i + 1, capacity: c, reverseCapacity: c)
                }
                if gy + 1 < gh {
                    let c = diff[i] + diff[i + gw] + edgeEpsilon
                    graph.addEdge(from: i, to: i + gw, capacity: c, reverseCapacity: c)
                }
            }
        }
        graph.run(source: source, sink: sink)
        let leftSide = graph.reachable(from: source)

        var mask = [UInt8](repeating: 0, count: overlapWidth * height)
        for y in 0..<height {
            let gy = min(y / cell, gh - 1)
            for x in 0..<overlapWidth {
                let gx = min(x / cell, gw - 1)
                if !leftSide[gy * gw + gx] { mask[y * overlapWidth + x] = 1 }
            }
        }
        let region = SeamRegion(start: start, width: overlapWidth, height: height, mask: mask)
        // A cell straddling the previous seam may have assigned some of its pixels to the wrong frame.
        return previous.map { region.nested(inside: $0) } ?? region
    }
}
