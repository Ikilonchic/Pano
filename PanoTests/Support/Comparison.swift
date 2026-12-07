// Measurements behind the method comparison: every adjacent pair aligned with every method from the same
// initial estimate, and the same alignment rendered with every seam and blending method. Pair alignment
// calls the app's own code (PanoramaStitcher.features / initialEstimate / refine), so the numbers describe
// the shipped pipeline. No gyro prior is used: every method starts from keypoints or the correlation search.

import Foundation
import simd
#if canImport(Pano)
@testable import Pano
#endif

/// One pair aligned with one method.
struct PairMeasure {
    /// Index of the left frame of the pair.
    let pair: Int
    let method: AlignmentMethod
    /// Where the common initial estimate came from, and the estimate itself, full-size pixels.
    let initial: InitialEstimate
    let initialShift: SIMD2<Float>
    /// Offset of the right frame, full-size pixels.
    let shift: SIMD2<Float>
    /// Roll of the right frame, radians.
    let angle: Float
    /// Photometric residual in the overlap after a linear brightness fit.
    let rms: Float?
    let milliseconds: Double
}

/// One render of a fixed alignment.
struct RenderMeasure {
    let seam: SeamMethod
    let blend: BlendMethod
    let result: RenderResult
    let seconds: Double
}

enum Comparison {

    static func seconds(since start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 }

    /// Pairs without an initial estimate are left out.
    static func alignPairs(_ frames: [CapturedFrame], methods: [AlignmentMethod] = AlignmentMethod.allCases,
                           estimateRoll: Bool = true) throws -> [PairMeasure] {
        guard frames.count >= 2 else { return [] }
        let warped = try PanoramaStitcher.warpAll(frames.map(\.image), focalLength: frames[0].focalLength)
        let features = warped.map(PanoramaStitcher.features)
        let scale = PanoramaStitcher.alignmentScale(for: warped[0].image)
        var measures: [PairMeasure] = []
        for k in 0..<(frames.count - 1) {
            let a = features[k], b = features[k + 1]
            guard let start = PanoramaStitcher.initialEstimate(a, b, prior: nil) else { continue }
            for method in methods {
                let t0 = DispatchTime.now().uptimeNanoseconds
                let refined = PanoramaStitcher.refine(a, b, from: start.shift, startLevel: start.startLevel,
                                                      method: method, estimateRoll: estimateRoll)
                let milliseconds = seconds(since: t0) * 1000
                let shift = refined?.shift ?? start.shift, angle = refined?.angle ?? 0
                let rms = DirectAligner.residualRMS(reference: a.pyramid, moving: b.pyramid, shift: shift, angle: angle)
                measures.append(PairMeasure(pair: k, method: method, initial: start.source, initialShift: start.shift * scale,
                                            shift: shift * scale, angle: angle, rms: rms, milliseconds: milliseconds))
            }
        }
        return measures
    }

    /// Renders `analysis` with every combination of the given seam and blending methods; the motion mask
    /// and the seam alignment are off, so only the seam and the blending differ.
    static func renderAll(_ analysis: AnalysisResult, yaws: [Double?], seams: [SeamMethod] = SeamMethod.allCases,
                          blends: [BlendMethod] = BlendMethod.allCases, exposureCompensation: Bool = true) throws -> [RenderMeasure] {
        let layouts = FrameRecord.makeRecords(from: analysis, yaws: yaws).map(\.layout)
        var measures: [RenderMeasure] = []
        for seam in seams {
            for blend in blends {
                let options = StitchOptions(seam: seam, blend: blend, exposureCompensation: exposureCompensation,
                                            removeGhosts: false, seamAlignment: false)
                let t0 = DispatchTime.now().uptimeNanoseconds
                let result = try PanoramaStitcher.render(frames: analysis.warped, layouts: layouts, shear: analysis.shear,
                                                         lambda: PanoramaStitcher.defaultLambda, scale: 1, options: options)
                measures.append(RenderMeasure(seam: seam, blend: blend, result: result, seconds: seconds(since: t0)))
            }
        }
        return measures
    }

    /// Mean over the pairs of one method.
    static func mean(_ measures: [PairMeasure], _ method: AlignmentMethod, _ value: (PairMeasure) -> Double?) -> Double? {
        let values = measures.filter { $0.method == method }.compactMap(value)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
}
