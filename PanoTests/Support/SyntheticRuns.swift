// Synthetic scenarios measured against their known geometry. The tests assert on these numbers and the
// bench prints them.

import Foundation
import simd
#if canImport(Pano)
@testable import Pano
#endif

/// One pair of a synthetic sequence aligned with one method.
struct SyntheticPair {
    let measure: PairMeasure
    /// Distance between the estimated and the true offset, pixels. For a pure turn the true offset is f·Δψ.
    let shiftError: Double
    /// Error of the initial estimate, pixels.
    let initialShiftError: Double
    /// True and estimated roll between the frames, degrees.
    let trueRoll: Double
    var estimatedRoll: Double { Double(measure.angle) * 180 / .pi }
    var rollError: Double { abs(estimatedRoll - trueRoll) }
}

/// One render of a synthetic sequence compared with the reference panorama.
struct SyntheticRender {
    let seam: SeamMethod
    let blend: BlendMethod
    let psnr: Double
    /// Jump of the residual across the seams (needs the reference).
    let seamJump: Double
    /// Excess seam gradient (needs no reference).
    let seamExcess: Double
    let seconds: Double
    let result: RenderResult
}

/// One render of the moving-object scenario.
struct MovingObjectRender {
    let seam: SeamMethod
    let blend: BlendMethod
    let mask: Bool
    /// Percent of the object's pixels showing the object, the background and neither (a ghost).
    let object: Double, background: Double, ghost: Double
    /// Percent of the object's rows that show both the object and the background.
    let cutRows: Double
    let result: RenderResult
}

enum SyntheticRuns {

    static func alignment(_ scenario: Scenario, methods: [AlignmentMethod] = AlignmentMethod.allCases,
                          estimateRoll: Bool = true) throws -> [SyntheticPair] {
        let truth = SIMD2<Float>(SyntheticScene.trueShift, 0)
        return try Comparison.alignPairs(scenario.render(), methods: methods, estimateRoll: estimateRoll).map { measure in
            SyntheticPair(measure: measure, shiftError: Double(simd_length(measure.shift - truth)),
                          initialShiftError: Double(simd_length(measure.initialShift - truth)),
                          trueRoll: Double(scenario.roll(measure.pair + 1) - scenario.roll(measure.pair)) * 180 / .pi)
        }
    }

    /// Shift-and-roll placement of the sequence (the reference panorama is defined for it).
    static func analysis(_ frames: [CapturedFrame], alignment: AlignmentMethod = .gaussNewton) throws -> AnalysisResult {
        try PanoramaStitcher.analyze(frames: frames, options: StitchOptions(alignment: alignment, removeGhosts: false,
                                                                            rotationModel: false, seamAlignment: false)) { _, _ in }
    }

    static func blending(_ scenario: Scenario, exposureCompensation: Bool = true, seams: [SeamMethod] = SeamMethod.allCases,
                         blends: [BlendMethod] = BlendMethod.allCases) throws -> [SyntheticRender] {
        let frames = scenario.render()
        let analysis = try analysis(frames)
        var reference: RGBAImage?
        return try Comparison.renderAll(analysis, yaws: frames.map(\.yaw), seams: seams, blends: blends,
                                        exposureCompensation: exposureCompensation).map { render in
            // Every render of one alignment has the same canvas, so one reference serves them all.
            let expected = reference ?? scenario.reference(for: render.result, analysis: analysis)
            reference = expected
            let quality = Metrics.againstReference(render.result.image, expected, seams: render.result.seamColumns)
            return SyntheticRender(seam: render.seam, blend: render.blend, psnr: quality.psnr, seamJump: quality.seamJump,
                                   seamExcess: Metrics.seamExcess(render.result), seconds: render.seconds, result: render.result)
        }
    }

    /// The frames are aligned without the object, so only the seam and the blending are checked; the
    /// reference is the scene without the object.
    static func movingObject(_ scenario: Scenario, seams: [SeamMethod] = SeamMethod.allCases,
                             blends: [BlendMethod] = [.poisson, .feather]) throws -> [MovingObjectRender] {
        var frames = scenario.render()
        let analysis = try analysis(frames)
        let layouts = FrameRecord.makeRecords(from: analysis, yaws: frames.map(\.yaw)).map(\.layout)
        let inserted = MovingObject.insert(into: frames[MovingObject.frame])
        frames[MovingObject.frame] = inserted.frame
        let warped = try PanoramaStitcher.warpAll(frames.map(\.image), focalLength: SyntheticScene.focalLength)
        let mask = CylindricalProjection.warp(inserted.mask, focal: SyntheticScene.focalLength).image
        var reference: RGBAImage?
        var renders: [MovingObjectRender] = []
        for seam in seams {
            for blend in blends {
                for removeGhosts in [false, true] {
                    let options = StitchOptions(seam: seam, blend: blend, removeGhosts: removeGhosts, seamAlignment: false)
                    let result = try PanoramaStitcher.render(frames: warped, layouts: layouts, shear: analysis.shear,
                                                             lambda: PanoramaStitcher.defaultLambda, scale: 1, options: options)
                    let expected = reference ?? scenario.reference(for: result, analysis: analysis)
                    reference = expected
                    let seen = Metrics.movingObject(result, reference: expected, mask: mask,
                                                    position: analysis.positions[MovingObject.frame], shear: analysis.shear)
                    renders.append(MovingObjectRender(seam: seam, blend: blend, mask: removeGhosts, object: seen.object,
                                                      background: seen.background, ghost: seen.ghost, cutRows: seen.cutRows,
                                                      result: result))
                }
            }
        }
        return renders
    }
}
