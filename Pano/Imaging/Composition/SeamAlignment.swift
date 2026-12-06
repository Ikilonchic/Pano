// Local alignment along seams: the global rotation model is exact only for rotation about the lens, so handheld
// parallax misaligns lines crossing a seam. Per seam, NCC block matching gives d_y with L(x) ≈ R(x + d_y); the field
// D minimizes E(D) = Σ_y w_y‖D_y − d_y‖² + λ Σ_y ‖D_{y+1} − D_y‖² (Thomas algorithm, Huber reweighting), and within
// ±b of the seam the left/right frames are shifted by ∓a·D/2, with a = 1 on the seam falling smoothly to 0.

import Foundation
import simd

nonisolated enum SeamAlignment {

    private enum Tuning {
        /// Match block half-size, max shift, measurement row step and band half-width, in full-size pixels
        /// (scaled with the render).
        static let block: Float = 16
        static let search: Float = 24
        static let rowStep: Float = 8
        static let band: Float = 200
        /// Smoothness along the seam (λ) and Huber threshold (pixels).
        static let smoothness: Float = 8
        static let huber: Float = 3
        /// A measurement needs NCC above the threshold and a textured block (luma variance, 0–255 scale).
        static let minCorrelation: Float = 0.8
        static let minVariance: Float = 25
        static let reweightings = 3
    }

    private struct Field {
        let seam: [Int]
        /// One shift per result row.
        let shift: [SIMD2<Float>]
    }

    /// `placements` are sorted by x (with exposure gains), `seams` lie between neighbours; coordinates are result
    /// pixels with origin (x0, y0) on the canvas; `scale` is the render scale relative to full size.
    static func apply(_ placements: [FramePlacement], seams: [SeamRegion], x0: Int, y0: Int,
                      width: Int, height: Int, scale: Float) -> [FramePlacement] {
        guard placements.count > 1, seams.count == placements.count - 1 else { return placements }
        let fields = LockedArray<Field>(count: seams.count)
        ParallelRows.forEach(index: seams.count) { j in
            fields[j] = field(left: placements[j], right: placements[j + 1], seam: seams[j].firstRight,
                              x0: x0, y0: y0, width: width, height: height, scale: scale)
        }
        let all = (0..<seams.count).map { fields[$0] }
        guard all.contains(where: { $0 != nil }) else { return placements }

        let frames = LockedArray<WarpedFrame>(count: placements.count)
        let band = Tuning.band * scale
        ParallelRows.forEach(index: placements.count) { k in
            let asRight = k > 0 ? all[k - 1] : nil
            let asLeft = k < all.count ? all[k] : nil
            frames[k] = deform(placements[k], asRight: asRight, asLeft: asLeft, x0: x0, y0: y0,
                               height: height, band: band)
        }
        return placements.indices.map { k in frames[k].map { placements[k].replacingFrame($0) } ?? placements[k] }
    }

    // MARK: - Shift field along the seam

    private static func field(left: FramePlacement, right: FramePlacement, seam: [Int], x0: Int, y0: Int,
                              width: Int, height: Int, scale: Float) -> Field? {
        let block = max(4, Int((Tuning.block * scale).rounded()))
        let search = max(4, Int((Tuning.search * scale).rounded()))
        let rowStep = max(2, Int((Tuning.rowStep * scale).rounded()))
        guard let lo = seam.min(), let hi = seam.max(), height > 2 * (block + search) + 2 else { return nil }
        let margin = block + search + 2
        let sx0 = max(0, lo - margin), sx1 = min(width - 1, hi + margin)
        guard sx1 - sx0 > 2 * margin else { return nil }

        // Luma strip around the seam in both frames (0–255; NaN where the frame doesn't cover).
        let stripWidth = sx1 - sx0 + 1
        let (l, r) = strips(left, right, x0: x0 + sx0, y0: y0, width: stripWidth, height: height)
        let lh = halve(l, stripWidth, height), rh = halve(r, stripWidth, height)
        let halfWidth = stripWidth / 2

        let rows = Array(stride(from: margin, to: height - margin, by: rowStep))
        guard rows.count >= 3 else { return nil }
        var measured = [SIMD2<Float>](repeating: .zero, count: rows.count)
        var weights = [Float](repeating: 0, count: rows.count)
        for (k, y) in rows.enumerated() {
            let cx = seam[y] - sx0
            guard cx >= margin, cx < stripWidth - margin else { continue }
            guard let coarse = bestShift(lh, rh, width: halfWidth, height: height / 2, cx: cx / 2, cy: y / 2,
                                         block: max(2, block / 2), around: .zero, radius: search / 2) else { continue }
            guard let fine = bestShift(l, r, width: stripWidth, height: height, cx: cx, cy: y, block: block,
                                       around: coarse.shift &* 2, radius: 2),
                  fine.correlation > Tuning.minCorrelation else { continue }
            measured[k] = SIMD2(Float(fine.shift.x), Float(fine.shift.y))
            weights[k] = 1
        }
        guard weights.contains(1) else { return nil }

        // Smooth field: (W + λL)·D = W·d separately for x and y, with Huber reweighting.
        var robust = weights
        var dx = [Float](), dy = [Float]()
        let huber = Tuning.huber * scale
        for iteration in 0...Tuning.reweightings {
            dx = solveTridiagonal(robust, measured.map(\.x), Tuning.smoothness)
            dy = solveTridiagonal(robust, measured.map(\.y), Tuning.smoothness)
            guard iteration < Tuning.reweightings else { break }
            robust = (0..<rows.count).map { k in
                guard weights[k] > 0 else { return 0 }
                let e = simd_length(measured[k] - SIMD2(dx[k], dy[k]))
                return e <= huber ? 1 : huber / e
            }
        }
        let limit = Float(search)
        var shift = [SIMD2<Float>](repeating: .zero, count: height)
        for y in 0..<height {
            let t = min(max(Float(y - rows[0]) / Float(rowStep), 0), Float(rows.count - 1))
            let k = Int(t), k1 = min(k + 1, rows.count - 1), f = t - Float(k)
            var d = SIMD2(dx[k] * (1 - f) + dx[k1] * f, dy[k] * (1 - f) + dy[k1] * f)
            let length = simd_length(d)
            if length > limit { d *= limit / length }
            shift[y] = d
        }
        return Field(seam: seam, shift: shift)
    }

    private static func strips(_ left: FramePlacement, _ right: FramePlacement, x0: Int, y0: Int,
                               width: Int, height: Int) -> ([Float], [Float]) {
        FramePlacement.withViews([left, right]) { views in
            let count = width * height
            func strip(_ view: PlacementView) -> [Float] {
                ParallelRows.makeArray(width: width, height: height, initial: Float.nan) { rows, out in
                    for y in rows {
                        for x in 0..<width {
                            if let c = view.sample(x: Float(x0 + x), y: Float(y0 + y)) {
                                out[y * width + x] = PixelMath.luma(red: c.x, green: c.y, blue: c.z)
                            }
                        }
                    }
                }
            }
            let l = strip(views[0]), r = strip(views[1])
            precondition(l.count == count && r.count == count)
            return (l, r)
        }
    }

    /// 2×2 box downsample; NaN if any of the four samples is undefined.
    private static func halve(_ values: [Float], _ width: Int, _ height: Int) -> [Float] {
        let w = width / 2, h = height / 2
        var out = [Float](repeating: .nan, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = 2 * y * width + 2 * x
                out[y * w + x] = (values[i] + values[i + 1] + values[i + width] + values[i + width + 1]) / 4
            }
        }
        return out
    }

    /// NCC-maximizing shift of the left block centred at (cx, cy) within ±radius of `around`;
    /// nil if the block is untextured or not covered.
    private static func bestShift(_ l: [Float], _ r: [Float], width: Int, height: Int, cx: Int, cy: Int, block: Int,
                                  around: SIMD2<Int>, radius: Int) -> (shift: SIMD2<Int>, correlation: Float)? {
        guard cx - block >= 0, cx + block < width, cy - block >= 0, cy + block < height else { return nil }
        let side = 2 * block + 1
        var a = [Float](repeating: 0, count: side * side)
        var mean: Float = 0
        for dy in 0..<side {
            for dx in 0..<side {
                let v = l[(cy - block + dy) * width + cx - block + dx]
                guard !v.isNaN else { return nil }
                a[dy * side + dx] = v
                mean += v
            }
        }
        mean /= Float(a.count)
        var variance: Float = 0
        for i in a.indices { a[i] -= mean; variance += a[i] * a[i] }
        guard variance / Float(a.count) > Tuning.minVariance else { return nil }

        var best: (shift: SIMD2<Int>, correlation: Float)?
        for sy in (around.y - radius)...(around.y + radius) {
            for sx in (around.x - radius)...(around.x + radius) {
                let bx = cx - block + sx, by = cy - block + sy
                guard bx >= 0, by >= 0, bx + side <= width, by + side <= height else { continue }
                var s: Float = 0, sb: Float = 0, sbb: Float = 0
                var valid = true
                for dy in 0..<side {
                    let row = (by + dy) * width + bx
                    for dx in 0..<side {
                        let b = r[row + dx]
                        if b.isNaN { valid = false; break }
                        s += a[dy * side + dx] * b
                        sb += b
                        sbb += b * b
                    }
                    if !valid { break }
                }
                guard valid else { continue }
                let vb = sbb - sb * sb / Float(a.count)
                guard vb > 1e-3 else { continue }
                let correlation = s / (variance * vb).squareRoot()
                if correlation > best?.correlation ?? -.infinity { best = (SIMD2(sx, sy), correlation) }
            }
        }
        return best
    }

    /// Thomas algorithm for (W + λL)x = W·d, L the discrete −d²/dy² with free ends.
    private static func solveTridiagonal(_ w: [Float], _ d: [Float], _ lambda: Float) -> [Float] {
        let n = d.count
        var a = [Float](repeating: 0, count: n), b = a, c = a, rhs = a
        for i in 0..<n {
            b[i] = w[i] + (i > 0 ? lambda : 0) + (i < n - 1 ? lambda : 0) + 1e-4
            if i > 0 { a[i] = -lambda }
            if i < n - 1 { c[i] = -lambda }
            rhs[i] = w[i] * d[i]
        }
        for i in 1..<n {
            let m = a[i] / b[i - 1]
            b[i] -= m * c[i - 1]
            rhs[i] -= m * rhs[i - 1]
        }
        var x = [Float](repeating: 0, count: n)
        x[n - 1] = rhs[n - 1] / b[n - 1]
        for i in stride(from: n - 2, through: 0, by: -1) { x[i] = (rhs[i] - c[i] * x[i + 1]) / b[i] }
        return x
    }

    // MARK: - Frame warping

    /// Pixel p takes frame(X + D(X)), X = canvas(p), where D sums +a·D/2 from the seam on its left and −a·D/2
    /// from the seam on its right. Source points outside the frame are skipped, so coverage is unchanged.
    private static func deform(_ placement: FramePlacement, asRight: Field?, asLeft: Field?, x0: Int, y0: Int,
                               height: Int, band: Float) -> WarpedFrame? {
        guard asRight != nil || asLeft != nil else { return nil }
        let image = placement.frame.image
        let w = image.width, h = image.height
        var out = image.pixels
        func weight(_ x: Float, _ seamX: Float) -> Float {
            PixelMath.smoothstep(0, 1, 1 - abs(x - seamX) / band)
        }
        image.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                ParallelRows.forEach(height: h) { rows in
                    for ly in rows {
                        for lx in 0..<w {
                            let i = (ly * w + lx) * 4
                            guard src[i + 3] == 255 else { continue }
                            let q = placement.canvasPoint(local: SIMD2(Float(lx), Float(ly)))
                            let cx = q.x - Float(x0)
                            let cy = min(max(Int(q.y.rounded()) - y0, 0), height - 1)
                            var d = SIMD2<Float>.zero
                            if let field = asRight {
                                let a = weight(cx, Float(field.seam[cy]))
                                if a > 0 { d += a * field.shift[cy] / 2 }
                            }
                            if let field = asLeft {
                                let a = weight(cx, Float(field.seam[cy]))
                                if a > 0 { d -= a * field.shift[cy] / 2 }
                            }
                            guard d != .zero else { continue }
                            let p = placement.localPoint(canvas: q + d)
                            let sx = min(max(p.x, 0), Float(w - 1)), sy = min(max(p.y, 0), Float(h - 1))
                            let tap = BilinearTap(x: sx, y: sy, width: w, height: h)
                            guard tap.isOpaque(src) else { continue }
                            let color = tap.sampleRGB(src)
                            dst[i] = PixelMath.byte(color.x)
                            dst[i + 1] = PixelMath.byte(color.y)
                            dst[i + 2] = PixelMath.byte(color.z)
                        }
                    }
                }
            }
        }
        return WarpedFrame(image: RGBAImage(width: w, height: h, pixels: out), fullRows: placement.frame.fullRows)
    }
}
