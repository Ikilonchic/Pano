// Building blocks of the model checked one by one on problems with a known answer.

import Foundation
import simd
import Testing
@testable import Pano

@Suite("Components")
struct ComponentTests {

    @Test("Gaussian elimination solves a system and rejects a singular one")
    func linearSolve() throws {
        let solution = try #require(LinearAlgebra.solve([4, 1, 0, 1, 3, 1, 0, 1, 2], size: 3, rhs: [6, 10, 8]))
        for (value, expected) in zip(solution, [1.0, 2, 3]) { #expect(abs(value - expected) < 1e-12) }
        #expect(LinearAlgebra.solve([1, 2, 2, 4], size: 2, rhs: [1, 2]) == nil)
    }

    @Test("Least-squares line through points on a line")
    func lineFit() {
        let x = (0..<10).map(Double.init)
        let line = LinearAlgebra.fitLine(x: x, y: x.map { 2 * $0 + 1 })
        #expect(abs(line.slope - 2) < 1e-12)
        #expect(abs(line.intercept - 1) < 1e-12)
    }

    /// (L + λ)x = b on a disc: b is built from a known x with the graph Laplacian of the masked pixels.
    @Test("Multigrid solver recovers a known solution of the screened Poisson equation")
    func multigrid() {
        let w = 96, h = 80, lambda: Float = 0.01
        var mask = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w where (x - 48) * (x - 48) + (y - 40) * (y - 40) < 36 * 36 { mask[y * w + x] = 1 }
        }
        var expected = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w where mask[y * w + x] != 0 {
                expected[y * w + x] = 10 * sin(Float(x) * 0.21) * cos(Float(y) * 0.17) + 0.05 * Float(x)
            }
        }
        var rhs = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w where mask[y * w + x] != 0 {
                let i = y * w + x
                var value = lambda * expected[i]
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                where nx >= 0 && ny >= 0 && nx < w && ny < h && mask[ny * w + nx] != 0 {
                    value += expected[i] - expected[ny * w + nx]
                }
                rhs[i] = value
            }
        }
        let solver = MultigridSolver(width: w, height: h, mask: mask, lambda: lambda)
        let solution = solver.solve(rhs: rhs, maxCycles: 40, tolerance: 1e-6)
        var worst: Float = 0
        for i in 0..<(w * h) where mask[i] != 0 { worst = max(worst, abs(solution[i] - expected[i])) }
        #expect(worst < 0.05, "largest error \(worst) for values of the order of 10")
    }

    /// The network from Cormen et al., «Introduction to Algorithms»: maximum flow 23, cut {s, 1, 2, 4} | {3, t}.
    @Test("Maximum flow and minimum cut on a textbook network")
    func maxFlow() {
        var network = MaxFlow(nodes: 6)
        let edges: [(Int, Int, Float)] = [(0, 1, 16), (0, 2, 13), (1, 3, 12), (2, 1, 4), (2, 4, 14), (3, 2, 9), (3, 5, 20), (4, 3, 7), (4, 5, 4)]
        for (u, v, capacity) in edges { network.addEdge(from: u, to: v, capacity: capacity, reverseCapacity: 0) }
        #expect(network.run(source: 0, sink: 5) == 23)
        #expect(network.reachable(from: 0) == [true, true, true, false, true, false])
    }

    /// A source column at distance d from the centre lands at f·atan(d / f) on the cylinder.
    @Test("Cylindrical projection places a column where the formula says")
    func cylindricalProjection() {
        let w = 400, h = 300, focal: Float = 300, d = 150
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 255 }
        let column = (w - 1) / 2 + d
        for y in 0..<h {
            for x in (column - 1)...(column + 1) {
                for c in 0..<3 { pixels[(y * w + x) * 4 + c] = 255 }
            }
        }
        let warped = CylindricalProjection.warp(RGBAImage(width: w, height: h, pixels: pixels), focal: focal)
        let image = warped.image
        #expect(image.width < w)
        #expect(!warped.fullRows.isEmpty)
        let row = image.height / 2
        let brightest = (0..<image.width).max { image.pixels[(row * image.width + $0) * 4] < image.pixels[(row * image.width + $1) * 4] }!
        let expected = Float(image.width - 1) / 2 + focal * atan(Float(d) / focal)
        #expect(abs(Float(brightest) - expected) <= 1.5)
    }

    @Test("RANSAC finds the translation among one third of wrong matches")
    func robustTranslation() throws {
        var state: UInt64 = 1
        func random(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        var query: [Keypoint] = [], train: [Keypoint] = [], matches: [FeatureMatch] = []
        for i in 0..<60 {
            let q = Keypoint(x: 50 + random(300), y: 50 + random(500), response: 1)
            // p_train = p_query − t with t = (25, −7); every third match is wrong.
            let t = i % 3 == 2 ? Keypoint(x: random(400), y: random(600), response: 1)
                               : Keypoint(x: q.x - 25 + random(3) - 1, y: q.y + 7 + random(3) - 1, response: 1)
            query.append(q); train.append(t)
            matches.append(FeatureMatch(queryIndex: i, trainIndex: i, distance: 0))
        }
        let estimate = try #require(RobustEstimator.translation(query: query, train: train, matches: matches, threshold: 2, minInliers: 10))
        #expect(abs(estimate.shift.x - 25) < 0.5)
        #expect(abs(estimate.shift.y + 7) < 0.5)
        #expect(estimate.inliers >= 38)
    }

    @Test("Corner detector finds points on texture and none on a plain frame")
    func cornerDetector() throws {
        let frames = Scenario.a1.render()
        let warped = CylindricalProjection.warp(frames[0].image, focal: frames[0].focalLength)
        let textured = PanoramaStitcher.features(for: warped)
        #expect(textured.keypoints.count > 300)
        #expect(textured.keypoints.count == textured.descriptors.count)
        // A frame matched with itself gives zero shift.
        let matches = FeatureDetector.match(query: textured.keypoints, queryDescriptors: textured.descriptors,
                                            train: textured.keypoints, trainDescriptors: textured.descriptors, expectedShift: nil)
        let shift = try #require(RobustEstimator.translation(query: textured.keypoints, train: textured.keypoints, matches: matches,
                                                             threshold: 2, minInliers: 12))
        #expect(shift.shift == .zero)

        let plain = RGBAImage(width: 360, height: 640, pixels: [UInt8](repeating: 128, count: 360 * 640 * 4))
        #expect(PanoramaStitcher.features(for: CylindricalProjection.warp(plain, focal: 500)).keypoints.isEmpty)
    }

    @Test("Options of projects saved by older versions keep their meaning")
    func legacyOptions() throws {
        let old = try JSONDecoder().decode(StitchOptions.self, from: Data(#"{"gradientBlending": false}"#.utf8))
        #expect(old.blend == .none)
        #expect(!old.removeGhosts && !old.rotationModel && !old.seamAlignment)
        let current = StitchOptions(seam: .graphCut, blend: .multiband)
        #expect(try JSONDecoder().decode(StitchOptions.self, from: JSONEncoder().encode(current)) == current)
    }

    @Test("A project keeps its name; one saved before names existed gets the numbered title")
    func projectName() throws {
        let project = PanoProject(id: UUID(), number: 7, creationDate: Date(timeIntervalSince1970: 0), focalLength: 1000,
                                  frameWidth: 720, frameHeight: 1280, sweepDegrees: 90, frames: [], shear: 0, lambda: 0)
        #expect(project.name == nil && project.title == project.defaultTitle)

        let unnamed = try ProjectStore.makeEncoder().encode(project)
        #expect(!String(decoding: unnamed, as: UTF8.self).contains("\"name\""))
        #expect(try ProjectStore.makeDecoder().decode(PanoProject.self, from: unnamed).name == nil)

        var named = project
        named.name = "Balcony at dusk"
        let restored = try ProjectStore.makeDecoder().decode(PanoProject.self, from: ProjectStore.makeEncoder().encode(named))
        #expect(restored.name == "Balcony at dusk" && restored.title == "Balcony at dusk")

        #expect(PanoProject.normalizedName("  Kitchen \n") == "Kitchen")
        #expect(PanoProject.normalizedName("first\nsecond") == "first second")
        #expect(PanoProject.normalizedName(" \n\t ") == nil)
        #expect(PanoProject.normalizedName(String(repeating: "a", count: 200))?.count == PanoProject.maxNameLength)
    }

    // MARK: Frame sizes

    @Test("Frame resolution saved by older versions keeps its meaning")
    func legacyResolution() throws {
        func decode(_ json: String) throws -> SettingsValues {
            try JSONDecoder().decode(SettingsValues.self, from: Data(json.utf8))
        }
        #expect(try decode(#"{"fullHD": true}"#).resolution == .hd1080)
        #expect(try decode(#"{"fullHD": false}"#).resolution == .hd720)
        #expect(try decode("{}").resolution == .hd720)
        #expect(try decode(#"{"resolution": "8K", "maxFrames": 24}"#).maxFrames == 24)

        var values = SettingsValues()
        values.resolution = .uhd2160
        values.maxFrames = 32
        #expect(try JSONDecoder().decode(SettingsValues.self, from: JSONEncoder().encode(values)) == values)
        // 4K frames all stay in memory during stitching, so fewer of them are taken.
        #expect(values.frameLimit == 16)
        values.resolution = .qhd1440
        #expect(values.frameLimit == 32)
        #expect(CaptureResolution.allCases.map(\.shortSide) == [720, 1080, 1440, 2160])
    }

    @Test("Frames larger than 2K are aligned at quarter size and scale the render tuning")
    func largeFrames() throws {
        func scale(_ width: Int, _ height: Int) -> Float {
            PanoramaStitcher.alignmentScale(for: RGBAImage(width: width, height: height))
        }
        #expect(scale(720, 1280) == 2 && scale(1080, 1920) == 2 && scale(1440, 2560) == 2)
        #expect(scale(2160, 3840) == 4)
        #expect(PanoramaStitcher.detail(frameWidth: 720, frameHeight: 1280) == 1)
        #expect(PanoramaStitcher.detail(frameWidth: 1080, frameHeight: 1920) == 1)
        #expect(PanoramaStitcher.detail(frameWidth: 2160, frameHeight: 3840) == 2)

        // The same three frames three times larger: shifts must be three times larger too.
        let small = Array(Scenario.a1.render().prefix(3))
        let large = small.map {
            CapturedFrame(image: Self.enlarged($0.image, by: 3), focalLength: $0.focalLength * 3, yaw: $0.yaw)
        }
        let options = StitchOptions(removeGhosts: false, rotationModel: false)
        let reference = try PanoramaStitcher.analyze(frames: small, options: options) { _, _ in }
        let analysis = try PanoramaStitcher.analyze(frames: large, options: options) { _, _ in }
        for (pair, expected) in zip(analysis.pairs, reference.pairs) {
            #expect(simd_length(pair.shift - 3 * expected.shift) < 1.5)
        }
    }

    @Test("Render that gives its source frames away produces the same panorama")
    func renderWithoutSources() throws {
        let analysis = try SyntheticRuns.analysis(Scenario.b1.render())
        let layouts = FrameRecord.makeRecords(from: analysis, yaws: [Double?](repeating: nil, count: analysis.positions.count)).map(\.layout)
        func render(keepsSources: Bool) throws -> RenderResult {
            try PanoramaStitcher.render(frames: analysis.warped, layouts: layouts, shear: analysis.shear,
                                        lambda: PanoramaStitcher.defaultLambda, scale: 1, keepsSources: keepsSources)
        }
        let kept = try render(keepsSources: true), released = try render(keepsSources: false)
        #expect(kept.image.pixels == released.image.pixels)
        #expect(kept.placements.count == layouts.count && released.placements.isEmpty)
        #expect(kept.rects == released.rects)
    }

    /// Bilinear enlargement by an integer factor.
    private static func enlarged(_ image: RGBAImage, by factor: Int) -> RGBAImage {
        let width = image.width * factor, height = image.height * factor
        var out = [UInt8](repeating: 255, count: width * height * 4)
        image.pixels.withUnsafeBufferPointer { source in
            for y in 0..<height {
                let sy = min(max((Float(y) + 0.5) / Float(factor) - 0.5, 0), Float(image.height - 1))
                for x in 0..<width {
                    let sx = min(max((Float(x) + 0.5) / Float(factor) - 0.5, 0), Float(image.width - 1))
                    let color = BilinearTap(x: sx, y: sy, width: image.width, height: image.height).sampleRGB(source)
                    let o = (y * width + x) * 4
                    out[o] = PixelMath.byte(color.x)
                    out[o + 1] = PixelMath.byte(color.y)
                    out[o + 2] = PixelMath.byte(color.z)
                }
            }
        }
        return RGBAImage(width: width, height: height, pixels: out)
    }
}
