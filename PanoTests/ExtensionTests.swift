// Extensions of the basic model for hand-held shooting: the motion mask, the three-angle placement and
// the alignment along seams. Each is checked on a synthetic sequence that breaks one assumption of the
// basic model in a known way.

import Foundation
import simd
import Testing
@testable import Pano

@Suite("Extensions of the basic model")
struct ExtensionTests {

    // MARK: Motion mask

    private static let texturedObject = Result { try SyntheticRuns.movingObject(.b5(SyntheticScene.textured, name: "textured")) }
    private static let smoothObject = Result {
        try SyntheticRuns.movingObject(.b5(SyntheticScene.smooth, name: "smooth"), seams: [.dynamicProgramming], blends: [.feather])
    }

    private func render(_ renders: [MovingObjectRender], _ seam: SeamMethod, _ blend: BlendMethod, mask: Bool) throws -> MovingObjectRender {
        try #require(renders.first { $0.seam == seam && $0.blend == blend && $0.mask == mask })
    }

    @Test("Without the motion mask, feathering turns a moving object into a ghost")
    func ghostWithoutMask() throws {
        #expect(try render(Self.texturedObject.get(), .dynamicProgramming, .feather, mask: false).ghost > 50)
        #expect(try render(Self.smoothObject.get(), .dynamicProgramming, .feather, mask: false).ghost > 50)
    }

    @Test("With the motion mask the object is kept whole or removed whole")
    func maskRemovesGhost() throws {
        var renders = try Self.texturedObject.get().filter(\.mask)
        renders += try Self.smoothObject.get().filter(\.mask)
        for render in renders {
            #expect(render.ghost < 10, "\(render.seam) + \(render.blend): ghost \(render.ghost) %")
            #expect(max(render.object, render.background) > 85, "\(render.seam) + \(render.blend)")
        }
    }

    // MARK: Three-angle placement

    private struct Placement {
        let scenario: Scenario
        /// Shift-and-roll placement and the three-angle one.
        let plain: AnalysisResult, full: AnalysisResult

        init(_ scenario: Scenario) throws {
            self.scenario = scenario
            let frames = scenario.render()
            plain = try PanoramaStitcher.analyze(frames: frames, options: StitchOptions(removeGhosts: false, rotationModel: false)) { _, _ in }
            full = try PanoramaStitcher.analyze(frames: frames, options: StitchOptions(removeGhosts: false, rotationModel: true)) { _, _ in }
        }

        var rotations: [simd_double3x3]? { full.rotations?.compactMap(RotationModel.decode) }

        /// Angle between the estimated and the true rotation from frame k to frame k+1, degrees.
        func relativeErrors(_ rotations: [simd_double3x3]) -> [Double] {
            (0..<(rotations.count - 1)).map { k in
                let estimated = rotations[k].transpose * rotations[k + 1]
                let truth = scenario.rotation(k).transpose * scenario.rotation(k + 1)
                let difference = estimated.transpose * truth
                let trace = difference[0][0] + difference[1][1] + difference[2][2]
                return acos(max(-1, min(1, (trace - 1) / 2))) * 180 / .pi
            }
        }

        /// Rows of the panorama left after rectangular cropping.
        func height(_ analysis: AnalysisResult) throws -> Int {
            let layouts = FrameRecord.makeRecords(from: analysis, yaws: [Double?](repeating: nil, count: analysis.positions.count)).map(\.layout)
            return try PanoramaStitcher.render(frames: analysis.warped, layouts: layouts, shear: analysis.shear,
                                               lambda: PanoramaStitcher.defaultLambda, scale: 1,
                                               options: StitchOptions(blend: .none, removeGhosts: false, seamAlignment: false)).image.height
        }
    }

    private static let tilted4 = Result { try Placement(.tilted(4)) }
    private static let tilted8 = Result { try Placement(.tilted(8)) }
    private static let drifting = Result { try Placement(.a5) }

    @Test("Three angles recover the rotation between frames under tilt drift and roll")
    func rotationsUnderDrift() throws {
        let placement = try Self.drifting.get()
        let rotations = try #require(placement.rotations)
        #expect(placement.relativeErrors(rotations).allSatisfy { $0 < 0.1 })
    }

    @Test("Three angles find a constant 4° tilt and level the panorama")
    func constantTilt() throws {
        let placement = try Self.tilted4.get()
        let rotations = try #require(placement.rotations)
        #expect(placement.relativeErrors(rotations).allSatisfy { $0 < 0.1 })
        for rotation in rotations {
            let tilt = abs(asin(rotation.columns.2.y)) * 180 / .pi
            #expect(abs(tilt - 4) < 0.3)
        }
        // The shift-and-roll model turns every next frame further on the cylinder and loses height to the crop.
        let accumulated = abs(Double(try #require(placement.plain.angles.last))) * 180 / .pi
        #expect(accumulated > 5)
        #expect(placement.full.angles.allSatisfy { $0 == 0 })
        #expect(try placement.height(placement.full) > placement.height(placement.plain) + 100)
    }

    /// At 8° the frames are turned by 10° and more on the cylinder by the fourth pair, so keypoints of the
    /// neighbours must be matched around the offset taken in the frame's own coordinates, not the canvas's.
    @Test("Three angles under a constant 8° tilt")
    func steepTilt() throws {
        let placement = try Self.tilted8.get()
        let rotations = try #require(placement.rotations)
        #expect(placement.relativeErrors(rotations).allSatisfy { $0 < 0.2 })
        for rotation in rotations {
            let tilt = asin(min(max(rotation.columns.2.y, -1), 1)) * 180 / .pi
            #expect(abs(abs(tilt) - 8) < 0.3)
        }
        #expect(try placement.height(placement.full) > placement.height(placement.plain) + 100)
    }

    // MARK: Alignment along seams

    /// Under a tilt drift the shift-and-roll model leaves the frames a few pixels apart along the seams.
    @Test("Seam alignment brings the frames together along the seams")
    func seamAlignment() throws {
        let analysis = try Self.drifting.get().plain
        let layouts = FrameRecord.makeRecords(from: analysis, yaws: [Double?](repeating: nil, count: analysis.positions.count)).map(\.layout)
        let result = try PanoramaStitcher.render(frames: analysis.warped, layouts: layouts, shear: analysis.shear,
                                                 lambda: PanoramaStitcher.defaultLambda, scale: 1,
                                                 options: StitchOptions(blend: .none, removeGhosts: false, seamAlignment: false))
        let before = Metrics.seamMisalignment(result.placements, result: result)
        let after = Metrics.seamMisalignment(Metrics.seamAligned(result), result: result)
        #expect(before.blocks > 100)
        #expect(before.mean > 1)
        #expect(after.mean < 0.5 * before.mean)
        #expect(after.p90 < before.p90)
    }
}
