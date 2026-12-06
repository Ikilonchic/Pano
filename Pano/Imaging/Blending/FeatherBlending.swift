// Feathering: I(p) = Σₖ wₖ(p)·Iₖ(p) / Σₖ wₖ(p), wₖ = distance to the frame's nearest side edge.
// Inside the motion mask the seam-selected frame is used instead, so moving objects don't ghost.

import Foundation

nonisolated enum FeatherBlending {

    static func blend(_ placements: [FramePlacement], composite: SeamComposite, motion: [UInt8]? = nil) -> RGBAImage {
        let width = composite.width, height = composite.height
        let pixels = FramePlacement.withViews(placements) { frames in
            composite.pixels.withUnsafeBufferPointer { source in
            (motion ?? []).withUnsafeBufferPointer { motionMask in
                ParallelRows.makeArray(width: width, height: height, channels: 4, initial: UInt8(0)) { rows, out in
                    for y in rows {
                        let canvasY = Float(composite.y0 + y)
                        for x in 0..<width {
                            let i = y * width + x
                            out[i * 4 + 3] = 255
                            guard source[i * 4 + 3] != 0 else { continue }
                            if !motionMask.isEmpty && motionMask[i] != 0 {
                                for c in 0..<3 { out[i * 4 + c] = source[i * 4 + c] }
                                continue
                            }
                            let canvasX = Float(composite.x0 + x)
                            var sum = SIMD3<Float>.zero, weightSum: Float = 0
                            for k in frames.indices {
                                let frame = frames[k]
                                guard canvasX >= frame.ox, canvasX <= frame.rightEdge,
                                      let color = frame.sample(x: canvasX, y: canvasY) else { continue }
                                let weight = max(1, min(canvasX - frame.ox, frame.rightEdge - canvasX))
                                sum += color * weight
                                weightSum += weight
                            }
                            guard weightSum > 0 else { continue }
                            let color = sum / weightSum
                            out[i * 4] = PixelMath.byte(color.x)
                            out[i * 4 + 1] = PixelMath.byte(color.y)
                            out[i * 4 + 2] = PixelMath.byte(color.z)
                        }
                    }
                }
            }
            }
        }
        return RGBAImage(width: width, height: height, pixels: pixels)
    }
}
