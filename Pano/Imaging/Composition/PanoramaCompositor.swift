import Foundation

/// Seam-cut composite stored as RGBA8 (alpha 255 = defined): 4 bytes per pixel instead of 12 for float planes.
/// It is the largest render buffer, and byte precision suffices since blending only adds a smooth correction.
nonisolated struct SeamComposite: Sendable {
    var pixels: [UInt8]
    /// Frame index per pixel (−1 = undefined).
    let labels: [Int16]
    let x0: Int
    let y0: Int
    let width: Int
    let height: Int

    @inline(__always)
    func isDefined(_ index: Int) -> Bool { pixels[index * 4 + 3] != 0 }

    @inline(__always)
    func color(_ index: Int) -> SIMD3<Float> {
        SIMD3(Float(pixels[index * 4]), Float(pixels[index * 4 + 1]), Float(pixels[index * 4 + 2]))
    }

    /// Undefined pixels become black; alpha is 255 everywhere.
    var image: RGBAImage {
        var out = pixels
        for i in stride(from: 3, to: out.count, by: 4) { out[i] = 255 }
        return RGBAImage(width: width, height: height, pixels: out)
    }
}

nonisolated enum PanoramaCompositor {

    /// Seam labelling → composite C → chosen blending. `placements` must be sorted by increasing ox;
    /// `motion` is the canvas moving-object mask.
    static func compose(_ placements: [FramePlacement], seams: [SeamRegion],
                        x0: Int, y0: Int, width: Int, height: Int,
                        lambda: Float, blend: BlendMethod = .poisson, motion: [UInt8]? = nil) -> RGBAImage {
        let composite = compositeBySeams(placements, seams: seams, x0: x0, y0: y0, width: width, height: height)
        switch blend {
        case .none: return composite.image
        case .multiband: return MultibandBlending.blend(placements, composite: composite)
        case .feather: return FeatherBlending.blend(placements, composite: composite, motion: motion)
        case .poisson: return PoissonBlending.blend(placements, composite: consume composite, lambda: lambda)
        }
    }

    /// A pixel's label is the number of seams it lies to the right of; if that frame doesn't cover it,
    /// the nearest frame index that does is used.
    static func compositeBySeams(_ placements: [FramePlacement], seams: [SeamRegion],
                                 x0: Int, y0: Int, width: Int, height: Int) -> SeamComposite {
        var labels = [Int16](repeating: -1, count: width * height)
        let pixels = FramePlacement.withViews(placements) { frames in
            SeamRegion.withViews(seams) { seamRegions in
                labels.withUnsafeMutableBufferPointer { labelBuffer in
                    ParallelRows.makeArray(width: width, height: height, channels: 4, initial: UInt8(0)) { rows, out in
                        for y in rows {
                            let canvasY = Float(y0 + y)
                            for x in 0..<width {
                                var label = 0
                                for k in seamRegions.indices where seamRegions[k].isRight(x, y) { label += 1 }
                                label = min(label, frames.count - 1)
                                guard let (chosen, value) = sample(frames, preferred: label, x: Float(x0 + x), y: canvasY)
                                else { continue }
                                let i = y * width + x
                                labelBuffer[i] = Int16(chosen)
                                out[i * 4] = PixelMath.byte(value.x)
                                out[i * 4 + 1] = PixelMath.byte(value.y)
                                out[i * 4 + 2] = PixelMath.byte(value.z)
                                out[i * 4 + 3] = 255
                            }
                        }
                    }
                }
            }
        }
        return SeamComposite(pixels: pixels, labels: labels, x0: x0, y0: y0, width: width, height: height)
    }

    @inline(__always)
    private static func sample(_ frames: UnsafeBufferPointer<PlacementView>, preferred: Int,
                               x: Float, y: Float) -> (Int, SIMD3<Float>)? {
        if let value = frames[preferred].sample(x: x, y: y) { return (preferred, value) }
        for distance in 1..<max(frames.count, 1) {
            let lower = preferred - distance, upper = preferred + distance
            if lower >= 0, let value = frames[lower].sample(x: x, y: y) { return (lower, value) }
            if upper < frames.count, let value = frames[upper].sample(x: x, y: y) { return (upper, value) }
        }
        return nil
    }
}
