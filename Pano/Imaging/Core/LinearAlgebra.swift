import Foundation

nonisolated enum LinearAlgebra {

    /// Ax = b by Gaussian elimination with partial pivoting. `matrix` is n×n, row-major.
    static func solve(_ matrix: [Double], size n: Int, rhs: [Double]) -> [Double]? {
        var a = matrix
        var b = rhs
        for col in 0..<n {
            var pivot = col
            var maxValue = abs(a[col * n + col])
            for r in (col + 1)..<n where abs(a[r * n + col]) > maxValue {
                maxValue = abs(a[r * n + col])
                pivot = r
            }
            if maxValue < 1e-12 { return nil }
            if pivot != col {
                for k in 0..<n { a.swapAt(col * n + k, pivot * n + k) }
                b.swapAt(col, pivot)
            }
            let diag = a[col * n + col]
            for r in (col + 1)..<n {
                let f = a[r * n + col] / diag
                if f == 0 { continue }
                for k in col..<n { a[r * n + k] -= f * a[col * n + k] }
                b[r] -= f * b[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = b[r]
            for k in (r + 1)..<n { s -= a[r * n + k] * x[k] }
            x[r] = s / a[r * n + r]
        }
        return x
    }

    /// Least-squares line y = kx + c.
    static func fitLine(x: [Double], y: [Double]) -> (slope: Double, intercept: Double) {
        let n = Double(x.count)
        guard n >= 2 else { return (0, y.first ?? 0) }
        let mx = x.reduce(0, +) / n
        let my = y.reduce(0, +) / n
        var sxx = 0.0, sxy = 0.0
        for i in 0..<x.count {
            sxx += (x[i] - mx) * (x[i] - mx)
            sxy += (x[i] - mx) * (y[i] - my)
        }
        guard sxx > 1e-9 else { return (0, my) }
        let k = sxy / sxx
        return (k, my - k * mx)
    }
}
