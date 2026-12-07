// Pairwise alignment on synthetic sequences, where the exact shift and roll between frames are known.
// The thresholds leave a margin over the measured values; the measured values themselves are printed
// by `realbench synthetic alignment`.

import Foundation
import Testing
@testable import Pano

/// Scenarios are rendered and aligned once and shared by the tests.
private enum Runs {
    static let a1 = Result { try SyntheticRuns.alignment(.a1) }
    static let a2 = Result { try SyntheticRuns.alignment(.a2) }
    static let a3 = Result { try SyntheticRuns.alignment(.a3) }
    static let a4 = Result { try SyntheticRuns.alignment(.a4) }
    static let a5 = Result { try SyntheticRuns.alignment(.a5) }
}

private extension Array where Element == SyntheticPair {
    func of(_ method: AlignmentMethod) -> [SyntheticPair] { filter { $0.measure.method == method } }
    func mean(_ value: (SyntheticPair) -> Double) -> Double { map(value).reduce(0, +) / Double(Swift.max(count, 1)) }
    var meanRMS: Double { mean { Double($0.measure.rms ?? .nan) } }
}

@Suite("Alignment on synthetic sequences")
struct AlignmentTests {

    @Test("Every pair of every scenario gets an initial estimate")
    func allPairsAligned() throws {
        for run in [Runs.a1, Runs.a2, Runs.a3, Runs.a4, Runs.a5] {
            #expect(try run.get().count == (SyntheticScene.frameCount - 1) * AlignmentMethod.allCases.count)
        }
    }

    @Test("Textured scene: refinement is sub-pixel and better than keypoints alone")
    func texturedScene() throws {
        let pairs = try Runs.a1.get()
        let refined = pairs.of(.gaussNewton)
        #expect(refined.allSatisfy { $0.measure.initial == .features })
        #expect(refined.allSatisfy { $0.shiftError < 0.2 })
        #expect(refined.mean(\.shiftError) < 0.1)
        #expect(refined.mean(\.shiftError) < pairs.of(.featuresOnly).mean(\.shiftError))
    }

    /// No reliable keypoints: the start is the correlation search, several pixels off.
    @Test("Smooth scene: refinement reaches sub-pixel accuracy from a coarse start")
    func smoothScene() throws {
        let refined = try Runs.a3.get().of(.gaussNewton)
        #expect(refined.allSatisfy { $0.measure.initial == .correlation })
        #expect(refined.mean(\.initialShiftError) > 3)
        #expect(refined.allSatisfy { $0.shiftError < 0.5 })
    }

    @Test("Roll between frames is recovered")
    func roll() throws {
        let pairs = try Runs.a2.get()
        let refined = pairs.of(.gaussNewton)
        #expect(refined.allSatisfy { abs($0.trueRoll) > 0.5 })
        #expect(refined.allSatisfy { $0.rollError < 0.05 })
        // Keypoints alone give no roll, and the residual shows it.
        #expect(refined.meanRMS < 0.4 * pairs.of(.featuresOnly).meanRMS)
    }

    @Test("Five parameters fit rolled frames better than four")
    func rollParameter() throws {
        let withRoll = try Runs.a2.get().of(.gaussNewton)
        let withoutRoll = try SyntheticRuns.alignment(.a2, methods: [.gaussNewton], estimateRoll: false)
        #expect(withoutRoll.allSatisfy { $0.measure.angle == 0 })
        #expect(withRoll.meanRMS < 0.4 * withoutRoll.meanRMS)
    }

    @Test("Noise and a ±25 % exposure difference do not spoil the estimate")
    func noiseAndExposure() throws {
        let refined = try Runs.a4.get().of(.gaussNewton)
        #expect(refined.allSatisfy { $0.shiftError < 0.25 })
        #expect(refined.mean(\.shiftError) < 0.12)
    }

    @Test("Roll lowers the residual when the camera also tilts")
    func rollUnderTilt() throws {
        let pairs = try Runs.a5.get()
        #expect(pairs.of(.gaussNewton).meanRMS < 0.7 * pairs.of(.featuresOnly).meanRMS)
    }

    @Test("ECC agrees with Gauss–Newton")
    func eccAgreement() throws {
        for run in [Runs.a1, Runs.a2, Runs.a3, Runs.a4, Runs.a5] {
            let pairs = try run.get()
            for (ecc, newton) in zip(pairs.of(.ecc), pairs.of(.gaussNewton)) {
                #expect(abs(ecc.estimatedRoll - newton.estimatedRoll) < 0.02)
            }
            #expect(abs(pairs.of(.ecc).meanRMS - pairs.of(.gaussNewton).meanRMS) < 0.001)
        }
        // The true shift is defined for a turn without tilt.
        for run in [Runs.a1, Runs.a2, Runs.a3, Runs.a4] {
            let pairs = try run.get()
            #expect(abs(pairs.of(.ecc).mean(\.shiftError) - pairs.of(.gaussNewton).mean(\.shiftError)) < 0.05)
        }
    }
}
