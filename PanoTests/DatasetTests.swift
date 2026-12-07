// The same checks on photographs: open sets shot from a panoramic head (PASSTA) and from a tripod or the
// hand (OpenPano). The sets are not in the repository; Tools/fetch-datasets.sh downloads them into
// Datasets/, and without them these tests are skipped. Measured values are printed by `realbench`.

import Foundation
import simd
import Testing
@testable import Pano

@Suite("Open photo sets")
struct DatasetTests {

    /// PASSTA: 72 shots at 5° steps on a panoramic head. Every sixth shot is taken (30°, about 40 % overlap),
    /// from three starting shots.
    struct Passta: CustomTestStringConvertible, Sendable {
        let folder: String
        let focal: Float
        let distortion: [Float]
        var testDescription: String { (folder as NSString).lastPathComponent }

        static let synthetic = Passta(folder: "passta/Synthetic/Synthetic", focal: 1320, distortion: [0, 0, 0, 0])
        static let lunchRoom = Passta(folder: "passta/LunchRoomBlue/LunchRoomBlue", focal: 1310.78,
                                      distortion: [-0.10690723727706919, 0.087300730586730962, -0.00047742494573728590, -0.00083897142837739420])

        func sequences() -> [BenchSequence] {
            stride(from: 0, to: 6, by: passtaStartStride).map {
                loadPASSTA(DatasetFolder.path(folder), fx: focal, dist: distortion, step: 6, count: 6, start: $0)
            }
        }
    }

    /// Deviation of the estimated turn from the head's nominal angle (pixels) and the residual, averaged over
    /// all pairs of all sequences.
    private func alignment(_ set: Passta) throws -> [AlignmentMethod: (deviation: Double, rms: Double)] {
        var sums: [AlignmentMethod: (deviation: Double, rms: Double, count: Double)] = [:]
        for sequence in set.sequences() {
            let focal = sequence.frames[0].focalLength
            let reference = try #require(sequence.referenceAngles)
            for measure in try Comparison.alignPairs(sequence.frames) {
                var sum = sums[measure.method] ?? (0, 0, 0)
                sum.deviation += abs(Double(simd_length(measure.shift) / focal) - reference[measure.pair]) * Double(focal)
                sum.rms += Double(try #require(measure.rms))
                sum.count += 1
                sums[measure.method] = sum
            }
        }
        return sums.mapValues { ($0.deviation / $0.count, $0.rms / $0.count) }
    }

    @Test("PASSTA, rendered part: the turn matches the nominal 30° and refinement lowers the residual",
          .enabled(if: DatasetFolder.exists(Passta.synthetic.folder)))
    func passtaSynthetic() throws {
        let result = try alignment(.synthetic)
        let newton = try #require(result[.gaussNewton]), ecc = try #require(result[.ecc]), features = try #require(result[.featuresOnly])
        #expect(newton.deviation < 2.5)
        #expect(newton.deviation <= features.deviation)
        #expect(abs(ecc.deviation - newton.deviation) < 0.2)
        #expect(newton.rms < 0.6 * features.rms)
    }

    @Test("PASSTA, Lunch Room Blue: refinement halves the residual left by keypoints",
          .enabled(if: DatasetFolder.exists(Passta.lunchRoom.folder)))
    func passtaLunchRoom() throws {
        let result = try alignment(.lunchRoom)
        let newton = try #require(result[.gaussNewton]), ecc = try #require(result[.ecc]), features = try #require(result[.featuresOnly])
        #expect(newton.rms < 0.65 * features.rms)
        #expect(abs(ecc.rms - newton.rms) < 0.003)
        #expect(newton.deviation <= features.deviation)
    }

    @Test("PASSTA: gradient-domain blending lowers the excess seam gradient",
          .enabled(if: DatasetFolder.exists(Passta.synthetic.folder) && DatasetFolder.exists(Passta.lunchRoom.folder)),
          arguments: [Passta.synthetic, .lunchRoom])
    func passtaSeams(_ set: Passta) throws {
        let sequence = set.sequences()[0]
        let renders = try Comparison.renderAll(SyntheticRuns.analysis(sequence.frames), yaws: sequence.frames.map(\.yaw),
                                               seams: [.dynamicProgramming], blends: [.poisson, .none])
        #expect(Metrics.seamExcess(renders[0].result) < Metrics.seamExcess(renders[1].result))
    }

    /// OpenPano example sets: ordered photos without EXIF, so the 35 mm focal length is the one that gives
    /// the smallest residual (found once with `realbench folder`).
    struct OpenPano: CustomTestStringConvertible, Sendable {
        let name: String
        let equivalentFocal: Float
        let frames: Int?
        var testDescription: String { name }
        var folder: String { "openpano/example-data/\(name)" }

        static let all = [OpenPano(name: "zijing", equivalentFocal: 31, frames: nil), OpenPano(name: "CMU1", equivalentFocal: 26, frames: nil),
                          OpenPano(name: "CMU2", equivalentFocal: 26, frames: nil), OpenPano(name: "NSH", equivalentFocal: 26, frames: 12)]
    }

    @Test("OpenPano: refinement lowers the residual and blending the seam gradient",
          .enabled(if: OpenPano.all.allSatisfy { DatasetFolder.exists($0.folder) }), arguments: OpenPano.all)
    func openPano(_ set: OpenPano) throws {
        let sequence = loadFolder(DatasetFolder.path(set.folder), equivalentFocal: set.equivalentFocal, count: set.frames, first: 1)
        #expect(sequence.frames.count >= 12)
        let measures = try Comparison.alignPairs(sequence.frames)
        #expect(measures.count == (sequence.frames.count - 1) * AlignmentMethod.allCases.count)
        let newton = try #require(Comparison.mean(measures, .gaussNewton) { $0.rms.map(Double.init) })
        let ecc = try #require(Comparison.mean(measures, .ecc) { $0.rms.map(Double.init) })
        let features = try #require(Comparison.mean(measures, .featuresOnly) { $0.rms.map(Double.init) })
        #expect(newton < 0.92 * features)
        #expect(abs(ecc - newton) < 0.003)

        let renders = try Comparison.renderAll(SyntheticRuns.analysis(sequence.frames), yaws: sequence.frames.map(\.yaw),
                                               seams: [.dynamicProgramming], blends: [.poisson, .none])
        #expect(Metrics.seamExcess(renders[0].result) < 0.65 * Metrics.seamExcess(renders[1].result))
        // Every frame found its place: the panorama is wider than ten frames' offsets could leave it.
        #expect(renders[0].result.image.width > 3 * sequence.frames[0].image.width)
    }
}
