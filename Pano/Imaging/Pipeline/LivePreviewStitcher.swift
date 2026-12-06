// Low-res live stitching during capture: each ~160 px-tall thumbnail is projected onto the cylinder, placed by the
// gyro prior refined with Gauss–Newton, and the mosaic is re-rendered (seam + feather) in milliseconds.
// Also measures image shift / gyro prior: rotating about the body rather than the lens adds parallax, so the
// gyro-based auto-capture step gives less overlap than requested; this ratio corrects it. Not thread-safe.

import Foundation
import simd

nonisolated final class LivePreviewStitcher {

    private enum Tuning {
        static let pyramidMinSide = 12
        static let startLevel = 1
        /// Without a gyro, refinement is rejected if it strays from the correlation search by more than
        /// this fraction of frame width.
        static let maxJump: Float = 0.15
        /// Overlap assumed when there is neither a gyro reading nor a match.
        static let fallbackOverlap: Float = 0.4
        /// The parallax ratio is sampled only for rotations larger than this fraction of frame width.
        static let minPriorForScale: Float = 0.1
        /// Plausible ratio values; anything else is a mismatch.
        static let scaleRange: ClosedRange<Float> = 0.5...3
        /// Gyro prior multipliers used as refinement starting points.
        static let priorScales: [Float] = [1, 1.3, 1.6, 2]
    }

    private struct Shift {
        let value: SIMD2<Float>
        let gyroPrior: SIMD2<Float>?
        /// Confirmed by the image, not just the prior.
        let measured: Bool
    }

    private let fullFocalLength: Float
    private let fullHeight: Int
    private var frames: [WarpedFrame] = []
    private var pyramids: [ImagePyramid] = []
    private var positions: [SIMD2<Float>] = []
    private var yaws: [Double?] = []
    /// Measured horizontal shift / gyro prior, one per frame pair.
    private var scaleSamples: [Float] = []

    /// `focalLength` and `frameHeight` refer to full-size frames.
    init(focalLength: Float, frameHeight: Int) {
        fullFocalLength = focalLength
        fullHeight = frameHeight
    }

    var frameCount: Int { frames.count }

    /// Median of image shift / gyro prior; nil until measured.
    var parallaxScale: Float? {
        guard !scaleSamples.isEmpty else { return nil }
        let sorted = scaleSamples.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    func add(_ thumbnail: RGBAImage, yaw: Double?) -> RGBAImage? {
        let focal = fullFocalLength * Float(thumbnail.height) / Float(fullHeight)
        let warped = CylindricalProjection.warp(thumbnail, focal: focal)
        let (gray, mask) = ImageOps.grayAndMask(warped.image)
        let pyramid = ImagePyramid(gray: ImageOps.gaussianBlur(gray, sigma: PanoramaStitcher.pyramidSigma), mask: mask,
                                   minSide: Tuning.pyramidMinSide)
        var position = SIMD2<Float>.zero
        if let last = positions.last, let previous = pyramids.last {
            let width = Float(warped.image.width)
            let shift = relativeShift(from: previous, to: pyramid, focal: focal,
                                      yawFrom: yaws.last ?? nil, yawTo: yaw, width: width)
            position = last + shift.value
            if shift.measured, let prior = shift.gyroPrior, abs(prior.x) > Tuning.minPriorForScale * width {
                let scale = shift.value.x / prior.x
                if Tuning.scaleRange.contains(scale) { scaleSamples.append(scale) }
            }
        }
        frames.append(warped)
        pyramids.append(pyramid)
        positions.append(position)
        yaws.append(yaw)
        return mosaic()
    }

    /// Gauss–Newton (shift only; roll is unnecessary for a preview) runs from several starts: the gyro prior ×1…2
    /// (parallax only increases the shift) and the correlation search; the lowest-residual solution wins.
    private func relativeShift(from previous: ImagePyramid, to current: ImagePyramid, focal: Float,
                               yawFrom: Double?, yawTo: Double?, width: Float) -> Shift {
        var gyroPrior: SIMD2<Float>?
        if let yawFrom, let yawTo { gyroPrior = SIMD2(-focal * Float(yawTo - yawFrom), 0) }
        let coarse = DirectAligner.coarseSearch(reference: previous, moving: current)
        var starts = Tuning.priorScales.compactMap { scale in gyroPrior.map { $0 * scale } }
        if let coarse { starts.append(coarse) }
        var best: AlignmentResult?
        for start in starts {
            guard let refined = DirectAligner.refine(reference: previous, moving: current, initialShift: start,
                                                     startLevel: Tuning.startLevel, estimateRoll: false) else { continue }
            if let prior = gyroPrior, abs(prior.x) > 1 {
                guard Tuning.scaleRange.contains(refined.shift.x / prior.x) else { continue }
            } else if simd_length(refined.shift - start) > Tuning.maxJump * width {
                continue
            }
            if refined.rms < best?.rms ?? .infinity { best = refined }
        }
        if let best { return Shift(value: best.shift, gyroPrior: gyroPrior, measured: true) }
        let fallback = gyroPrior ?? coarse ?? SIMD2(width * (1 - Tuning.fallbackOverlap), 0)
        return Shift(value: fallback, gyroPrior: gyroPrior, measured: false)
    }

    private func mosaic() -> RGBAImage? {
        guard !frames.isEmpty else { return nil }
        guard frames.count > 1 else { return frames[0].image }
        let layouts = positions.map { FrameLayout(position: $0, angle: 0) }
        let options = StitchOptions(estimateRoll: false, seam: .dynamicProgramming, blend: .feather,
                                    exposureCompensation: false, straighten: false, removeGhosts: false,
                                    rotationModel: false, seamAlignment: false)
        return try? PanoramaStitcher.render(frames: frames, layouts: layouts, shear: 0,
                                            lambda: PanoramaStitcher.defaultLambda, scale: 1, options: options).image
    }
}
