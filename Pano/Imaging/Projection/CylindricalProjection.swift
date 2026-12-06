// Projection onto a cylinder of radius f about the camera's rotation axis, so that yaw
// becomes a pure x shift and pairwise alignment reduces to finding a translation.

import Foundation

nonisolated struct WarpedFrame: Sendable {
    /// Alpha = 0 where the cylinder falls outside the source frame.
    let image: RGBAImage
    /// Rows with every pixel defined (for rectangular cropping of the panorama).
    let fullRows: ClosedRange<Int>
}

nonisolated enum CylindricalProjection {

    /// Cylinder point (θ, h) ↦ image x = f·tan θ + cx, y = f·h / cos θ + cy,
    /// with θ = (u − u₀)/f, h = (v − v₀)/f; bilinear sampling.
    static func warp(_ src: RGBAImage, focal f: Float) -> WarpedFrame {
        let w = src.width, h = src.height
        let cx = Float(w - 1) / 2
        let cy = Float(h - 1) / 2
        let halfWidth = Int(floor(f * atan((cx - 0.5) / f)))
        let outW = 2 * halfWidth + 1
        let ucenter = Float(halfWidth)

        var colX = [Float](repeating: 0, count: outW)
        var colInvCos = [Float](repeating: 0, count: outW)
        for u in 0..<outW {
            let theta = (Float(u) - ucenter) / f
            colX[u] = f * tan(theta) + cx
            colInvCos[u] = 1 / cos(theta)
        }

        var out = [UInt8](repeating: 0, count: outW * h * 4)
        src.pixels.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
                for v in 0..<h {
                    let dy = Float(v) - cy
                    for u in 0..<outW {
                        let xs = colX[u]
                        let ys = dy * colInvCos[u] + cy
                        if xs < 0 || ys < 0 || xs > Float(w - 1) || ys > Float(h - 1) { continue }
                        let color = BilinearTap(x: xs, y: ys, width: w, height: h).sampleRGB(p)
                        let oi = (v * outW + u) * 4
                        o[oi] = PixelMath.byte(color.x)
                        o[oi + 1] = PixelMath.byte(color.y)
                        o[oi + 2] = PixelMath.byte(color.z)
                        o[oi + 3] = 255
                    }
                }
            }
        }

        var top = h, bottom = -1
        for v in 0..<h {
            var full = true
            for u in 0..<outW where out[(v * outW + u) * 4 + 3] != 255 {
                full = false
                break
            }
            if full {
                top = min(top, v)
                bottom = max(bottom, v)
            }
        }
        if bottom < top { top = 0; bottom = h - 1 }

        return WarpedFrame(image: RGBAImage(width: outW, height: h, pixels: out), fullRows: top...bottom)
    }
}
