// Maximum flow on a sparse graph with float capacities (Dinic, 1970); used by the graph-cut seam.

import Foundation

/// Dinic's max flow with iterative (non-recursive) DFS.
nonisolated struct MaxFlow {
    let nodeCount: Int
    private var head: [Int32]
    private var next: [Int32] = []
    private var to: [Int32] = []
    private var cap: [Float] = []

    init(nodes: Int) {
        nodeCount = nodes
        head = [Int32](repeating: -1, count: nodes)
    }

    /// Edges are stored in pairs: edge e and its reverse e ^ 1.
    mutating func addEdge(from u: Int, to v: Int, capacity: Float, reverseCapacity: Float) {
        to.append(Int32(v)); cap.append(capacity); next.append(head[u]); head[u] = Int32(to.count - 1)
        to.append(Int32(u)); cap.append(reverseCapacity); next.append(head[v]); head[v] = Int32(to.count - 1)
    }

    /// Leaves the residual network in place for `reachable(from:)`.
    @discardableResult
    mutating func run(source s: Int, sink t: Int) -> Float {
        var flow: Float = 0
        var level = [Int32](repeating: -1, count: nodeCount)
        var queue = [Int32](repeating: 0, count: nodeCount)
        while true {
            // BFS level graph on the residual network.
            for i in 0..<nodeCount { level[i] = -1 }
            level[s] = 0
            var qh = 0, qt = 0
            queue[qt] = Int32(s); qt += 1
            while qh < qt {
                let u = Int(queue[qh]); qh += 1
                var e = head[u]
                while e >= 0 {
                    let v = Int(to[Int(e)])
                    if cap[Int(e)] > 1e-6 && level[v] < 0 {
                        level[v] = level[u] + 1
                        queue[qt] = Int32(v); qt += 1
                    }
                    e = next[Int(e)]
                }
            }
            if level[t] < 0 { break }
            // Blocking flow: iterative DFS with current-edge pointers.
            var it = head
            var path: [Int32] = []
            var u = s
            while true {
                if u == t {
                    var f = Float.greatestFiniteMagnitude
                    for e in path { f = min(f, cap[Int(e)]) }
                    for e in path {
                        cap[Int(e)] -= f
                        cap[Int(e) ^ 1] += f
                    }
                    flow += f
                    path.removeAll(keepingCapacity: true)
                    u = s
                    continue
                }
                var advanced = false
                while it[u] >= 0 {
                    let e = Int(it[u])
                    let v = Int(to[e])
                    if cap[e] > 1e-6 && level[v] == level[u] + 1 {
                        path.append(Int32(e))
                        u = v
                        advanced = true
                        break
                    }
                    it[u] = next[e]
                }
                if advanced { continue }
                // Dead end: prune the vertex and backtrack one step.
                level[u] = -1
                guard let last = path.popLast() else { break }
                u = Int(to[Int(last) ^ 1])
                it[u] = next[Int(it[u])]
            }
        }
        return flow
    }

    /// Source side of the min cut.
    func reachable(from s: Int) -> [Bool] {
        var seen = [Bool](repeating: false, count: nodeCount)
        var stack = [s]
        seen[s] = true
        while let u = stack.popLast() {
            var e = head[u]
            while e >= 0 {
                let v = Int(to[Int(e)])
                if cap[Int(e)] > 1e-6 && !seen[v] {
                    seen[v] = true
                    stack.append(v)
                }
                e = next[Int(e)]
            }
        }
        return seen
    }
}
