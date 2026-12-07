// Quality measures of a rendered panorama: against a reference panorama (synthetic scenes) and without
// one (real photos).

import Foundation
#if canImport(Pano)
@testable import Pano
#endif

enum Metrics {

    /// PSNR after a per-channel linear brightness fit O ≈ a·G + b, and the seam jump J: the mean absolute
    /// difference of the residual R = O − (a·G + b) between the two sides of a seam,
    ///   R⁺ = (R(s+1) + R(s+2)) / 2,   R⁻ = (R(s−3) + R(s−2)) / 2.
    /// PSNR is averaged over the whole image and barely reacts to a narrow seam band; J measures the seam itself.
    static func againstReference(_ out: RGBAImage, _ reference: RGBAImage, seams: [[Int]]) -> (psnr: Double, seamJump: Double) {
        let w = out.width, h = out.height
        var residual = [[Double]](repeating: [Double](repeating: 0, count: w * h), count: 3)
        var squares = 0.0, count = 0.0
        for c in 0..<3 {
            var sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0, n = 0.0
            for i in 0..<(w * h) {
                let o = Double(out.pixels[i * 4 + c]), g = Double(reference.pixels[i * 4 + c])
                if o == 0 { continue }
                sx += g; sy += o; sxx += g * g; sxy += g * o; n += 1
            }
            let a = (n * sxy - sx * sy) / max(n * sxx - sx * sx, 1e-9), b = (sy - a * sx) / n
            for i in 0..<(w * h) {
                let o = Double(out.pixels[i * 4 + c]), g = Double(reference.pixels[i * 4 + c])
                if o == 0 { continue }
                let r = o - (a * g + b)
                residual[c][i] = r
                squares += r * r; count += 1
            }
        }
        let psnr = 10 * log10(255 * 255 / (squares / count))
        var jump = 0.0, samples = 0.0
        for seam in seams {
            for y in stride(from: 0, to: min(h, seam.count), by: 2) {
                let x = seam[y]
                guard x >= 3, x < w - 3 else { continue }
                for c in 0..<3 {
                    let left = (residual[c][y * w + x - 3] + residual[c][y * w + x - 2]) / 2
                    let right = (residual[c][y * w + x + 1] + residual[c][y * w + x + 2]) / 2
                    jump += abs(right - left); samples += 1
                }
            }
        }
        return (psnr, jump / max(samples, 1))
    }

    /// Excess seam gradient X: |O(x+1) − O(x−1)| minus the mean of the same gradient in the source frames
    /// at that point (≈ 0 for an invisible seam). Needs no reference panorama.
    static func seamExcess(_ result: RenderResult) -> Double {
        let out = result.image, w = out.width
        var total = 0.0, count = 0.0
        for (j, seam) in result.seamColumns.enumerated() where j + 1 < result.placements.count {
            let a = result.placements[j], b = result.placements[j + 1]
            for y in stride(from: 0, to: min(out.height, seam.count), by: 2) {
                let x = seam[y]
                guard x >= 2, x < w - 2 else { continue }
                let canvasX = Float(result.originX + x), canvasY = Float(result.originY + y)
                guard let a0 = a.sample(x: canvasX - 1, y: canvasY), let a1 = a.sample(x: canvasX + 1, y: canvasY),
                      let b0 = b.sample(x: canvasX - 1, y: canvasY), let b1 = b.sample(x: canvasX + 1, y: canvasY) else { continue }
                for c in 0..<3 {
                    let o = abs(Double(out.pixels[(y * w + x + 1) * 4 + c]) - Double(out.pixels[(y * w + x - 1) * 4 + c]))
                    let source = (abs(Double(a1[c] - a0[c])) + abs(Double(b1[c] - b0[c]))) / 2
                    total += max(0, o - source); count += 1
                }
            }
        }
        return total / max(count, 1)
    }

    /// What is seen where the moving object stood, percent of its pixels: the object itself (colour within 40
    /// of red), the background (within 30 of the reference) or a ghost (anything else); and the share of the
    /// object's rows that show both the object and the background, i.e. the object is cut.
    static func movingObject(_ result: RenderResult, reference: RGBAImage, mask: RGBAImage, position: SIMD2<Float>,
                             shear: Float) -> (object: Double, background: Double, ghost: Double, cutRows: Double) {
        let out = result.image, w = out.width
        var object = 0, background = 0, ghost = 0, cutRows = 0, rows = 0
        for y in 0..<out.height {
            var rowObject = 0, rowBackground = 0, rowAny = 0
            for x in 0..<w {
                let canvasX = Float(result.originX + x), canvasY = Float(result.originY + y)
                let mx = Int((canvasX - position.x).rounded()), my = Int((canvasY + shear * canvasX - position.y).rounded())
                guard mx >= 0, my >= 0, mx < mask.width, my < mask.height, mask.pixels[(my * mask.width + mx) * 4] > 128 else { continue }
                rowAny += 1
                let i = (y * w + x) * 4
                var toObject: Float = 0, toBackground: Float = 0
                for c in 0..<3 {
                    toObject = max(toObject, abs(Float(out.pixels[i + c]) - MovingObject.red[c]))
                    toBackground = max(toBackground, abs(Float(out.pixels[i + c]) - Float(reference.pixels[i + c])))
                }
                if toObject < 40 { object += 1; rowObject += 1 } else if toBackground < 30 { background += 1; rowBackground += 1 } else { ghost += 1 }
            }
            if rowAny > 10 {
                rows += 1
                if rowObject >= 5 && rowBackground >= 5 { cutRows += 1 }
            }
        }
        let total = Double(max(object + background + ghost, 1))
        return (Double(object) / total * 100, Double(background) / total * 100, Double(ghost) / total * 100,
                Double(cutRows) / Double(max(rows, 1)) * 100)
    }
}

extension Metrics {

    /// Misalignment of two adjacent frames along their seam, pixels: block matching at every 16th seam row
    /// finds the displacement d with L(X) ≈ R(X + d); the mean and the 90th percentile of |d| over textured
    /// blocks with a confident match. `placements` may be deformed copies of the result's own.
    static func seamMisalignment(_ placements: [FramePlacement], result: RenderResult) -> (mean: Float, p90: Float, blocks: Int) {
        let block = 16, search = 24
        let width = result.image.width, height = result.image.height
        func gray(_ p: FramePlacement, _ x: Int, _ y: Int) -> Float? {
            p.sample(x: Float(x), y: Float(y)).map { $0.x * 0.299 + $0.y * 0.587 + $0.z * 0.114 }
        }
        func match(_ left: FramePlacement, _ right: FramePlacement, _ cx: Int, _ cy: Int) -> SIMD2<Float>? {
            var a: [Float] = []
            for y in stride(from: cy - block, through: cy + block, by: 2) {
                for x in stride(from: cx - block, through: cx + block, by: 2) {
                    guard let g = gray(left, x, y) else { return nil }
                    a.append(g)
                }
            }
            let mean = a.reduce(0, +) / Float(a.count)
            let variance = a.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
            guard variance / Float(a.count) > 25 else { return nil }
            func correlation(_ dx: Int, _ dy: Int) -> Float? {
                var s: Float = 0, sb: Float = 0, sbb: Float = 0, n = 0
                for y in stride(from: cy - block, through: cy + block, by: 2) {
                    for x in stride(from: cx - block, through: cx + block, by: 2) {
                        guard let g = gray(right, x + dx, y + dy) else { return nil }
                        s += (a[n] - mean) * g; sb += g; sbb += g * g; n += 1
                    }
                }
                let other = sbb - sb * sb / Float(n)
                guard other > 1e-3 else { return nil }
                return s / (variance * other).squareRoot()
            }
            var best: Float = -2, at = (0, 0)
            for dy in stride(from: -search, through: search, by: 2) {
                for dx in stride(from: -search, through: search, by: 2) {
                    if let c = correlation(dx, dy), c > best { best = c; at = (dx, dy) }
                }
            }
            for dy in (at.1 - 1)...(at.1 + 1) {
                for dx in (at.0 - 1)...(at.0 + 1) {
                    if let c = correlation(dx, dy), c > best { best = c; at = (dx, dy) }
                }
            }
            return best > 0.8 ? SIMD2(Float(at.0), Float(at.1)) : nil
        }
        var lengths: [Float] = []
        for (j, seam) in result.seamColumns.enumerated() where j + 1 < placements.count {
            for y in stride(from: block + search + 4, to: height - block - search - 4, by: 16) {
                let x = seam[y]
                guard x > block + search, x < width - block - search,
                      let d = match(placements[j], placements[j + 1], x + result.originX, y + result.originY) else { continue }
                lengths.append((d * d).sum().squareRoot())
            }
        }
        lengths.sort()
        guard !lengths.isEmpty else { return (0, 0, 0) }
        return (lengths.reduce(0, +) / Float(lengths.count), lengths[lengths.count * 9 / 10], lengths.count)
    }

    /// The same placements after the seam alignment of the pipeline.
    static func seamAligned(_ result: RenderResult) -> [FramePlacement] {
        var regions: [SeamRegion] = []
        for columns in result.seamColumns {
            let region = SeamRegion.fromColumns(columns, canvasWidth: result.image.width)
            regions.append(regions.last.map { region.nested(inside: $0) } ?? region)
        }
        return SeamAlignment.apply(result.placements, seams: regions, x0: result.originX, y0: result.originY,
                                   width: result.image.width, height: result.image.height, scale: 1)
    }
}
