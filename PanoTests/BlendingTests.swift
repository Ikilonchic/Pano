// Seams, exposure compensation and blending on synthetic sequences with a pure turn, where a reference
// panorama exists: the same scene in the coordinates of the result, without seams and with one exposure.
// Measured values are printed by `realbench synthetic blending`.

import Foundation
import Testing
@testable import Pano

private enum Runs {
    static let b1 = Result { try SyntheticRuns.blending(.b1, seams: [.dynamicProgramming]) }
    static let b1GraphCut = Result { try SyntheticRuns.blending(.b1, seams: [.graphCut], blends: [.none]) }
    static let b2 = Result { try SyntheticRuns.blending(.b2, seams: [.dynamicProgramming]) }
    /// B3: the smooth scene with the ±8 % exposure difference left in.
    static let b3 = Result { try SyntheticRuns.blending(.b2, exposureCompensation: false, seams: [.dynamicProgramming]) }
}

private extension Array where Element == SyntheticRender {
    func with(_ blend: BlendMethod) throws -> SyntheticRender { try #require(first { $0.blend == blend }) }
}

@Suite("Seams and blending on synthetic sequences")
struct BlendingTests {

    @Test("Six frames give a panorama of the expected size")
    func panoramaSize() throws {
        let image = try Runs.b1.get().with(.poisson).result.image
        // Five offsets of f·Δψ plus one cylindrical frame.
        let expectedWidth = 5 * SyntheticScene.trueShift + 2 * SyntheticScene.focalLength * atan(Float(SyntheticScene.frameWidth) / 2 / SyntheticScene.focalLength)
        #expect(abs(Float(image.width) - expectedWidth) < 20)
        #expect(image.height > 1150 && image.height <= SyntheticScene.frameHeight)
    }

    @Test("Every blending method reproduces the scene")
    func reproducesScene() throws {
        #expect(try Runs.b1.get().allSatisfy { $0.psnr > 26 })
        #expect(try Runs.b2.get().allSatisfy { $0.psnr > 38 })
    }

    @Test("Blending hides the seam")
    func hidesSeam() throws {
        let textured = try Runs.b1.get(), smooth = try Runs.b2.get()
        for blend in [BlendMethod.poisson, .multiband, .feather] {
            #expect(try textured.with(blend).seamJump < textured.with(.none).seamJump)
            #expect(try smooth.with(blend).seamJump < 0.3 * smooth.with(.none).seamJump)
        }
        #expect(try textured.with(.poisson).seamExcess < 0.5 * textured.with(.none).seamExcess)
        #expect(try smooth.with(.poisson).seamExcess < 0.3 * smooth.with(.none).seamExcess)
    }

    @Test("Gains follow the exposure of the frames")
    func exposureGains() throws {
        let scenario = Scenario.b1
        let gains = try Runs.b1.get().with(.none).result.gains.map { try #require($0) }
        for k in 0..<(gains.count - 1) {
            // Compensated brightness g·gain is equal across frames, so gains are inverse to the exposure.
            let expected = scenario.gain(k) / scenario.gain(k + 1)
            for c in 0..<3 {
                let estimated = gains[k + 1][c] / gains[k][c]
                #expect(abs(estimated / expected - 1) < 0.05, "pair \(k + 1): \(estimated) instead of \(expected)")
            }
        }
        // The compensation only redistributes brightness: the mean gain stays near one.
        let mean = gains.map { ($0.x + $0.y + $0.z) / 3 }.reduce(0, +) / Float(gains.count)
        #expect(abs(mean - 1) < 0.03)
    }

    @Test("With exposure left uncompensated, gradient-domain blending is the one that spreads the difference")
    func uncompensatedExposure() throws {
        let renders = try Runs.b3.get()
        let poisson = try renders.with(.poisson)
        #expect(try renders.with(.none).result.gains.allSatisfy { $0 == SIMD3(1, 1, 1) })
        for blend in [BlendMethod.multiband, .feather, .none] {
            #expect(try poisson.psnr > renders.with(blend).psnr + 1.5)
        }
        #expect(try renders.with(.none).seamJump > 5 * poisson.seamJump)
        // The same scene with compensation: the uncompensated seam is several times stronger.
        #expect(try renders.with(.none).seamJump > 3 * Runs.b2.get().with(.none).seamJump)
    }

    @Test("Graph-cut seam is at least as good as dynamic programming on texture")
    func graphCutSeam() throws {
        let graphCut = try Runs.b1GraphCut.get().with(.none), dynamic = try Runs.b1.get().with(.none)
        #expect(graphCut.seamJump <= dynamic.seamJump)
        #expect(abs(graphCut.psnr - dynamic.psnr) < 0.5)
    }
}
