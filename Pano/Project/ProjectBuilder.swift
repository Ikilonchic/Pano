import Foundation
import simd

nonisolated enum ProjectBuilder {

    /// `sweepDegrees` is the gyroscope turn angle; nil (photo import) computes it from frame positions.
    /// The frames are consumed: once analysed and saved they are released, so that rendering, the most
    /// memory-hungry step, runs without them.
    static func create(frames: consuming [CapturedFrame], number: Int, sweepDegrees: Double?,
                       options: StitchOptions, lambda: Float, keepFrames: Bool,
                       progress: @escaping StitchProgress) throws -> PanoProject {
        var analysis = try PanoramaStitcher.analyze(frames: frames, options: options, progress: progress)
        var project = PanoProject(
            id: UUID(), number: number, creationDate: Date(),
            focalLength: frames[0].focalLength, frameWidth: frames[0].image.width, frameHeight: frames[0].image.height,
            sweepDegrees: sweepDegrees ?? estimatedSweep(analysis, focalLength: frames[0].focalLength), frames: FrameRecord.makeRecords(from: analysis, yaws: frames.map(\.yaw)),
            shear: analysis.shear, lambda: lambda
        )
        project.options = options
        project.framesSaved = keepFrames
        try ProjectStore.beginCreating(project, frames: keepFrames ? frames.map(\.image) : [])
        frames = []
        do {
            let warped = analysis.warped
            analysis.warped = []
            let render = try PanoramaStitcher.render(frames: consume warped, layouts: project.frames.map(\.layout),
                                                     shear: project.shear, lambda: project.lambda,
                                                     scale: 1, detail: project.detail, options: options,
                                                     keepsSources: false, progress: progress)
            project.apply(render)
            project.timings = analysis.timings + render.timings

            progress(.saving, .saving)
            try ProjectStore.finishCreating(project, result: render.image)
        } catch {
            ProjectStore.discardUnfinished(project.id)
            throw error
        }
        return project
    }

    /// Angle between the outermost frame centres: cylinder offset divided by focal length.
    private static func estimatedSweep(_ analysis: AnalysisResult, focalLength: Float) -> Double {
        let xs = analysis.positions.map(\.x)
        guard let lo = xs.min(), let hi = xs.max(), focalLength > 0 else { return 0 }
        return Double((hi - lo) / focalLength) * 180 / .pi
    }
}

/// Passes the captured frames to the processing task. The task takes them out, so that nothing else keeps
/// them in memory once the builder has released them.
nonisolated final class FrameHandoff: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [CapturedFrame]

    init(_ frames: [CapturedFrame]) {
        self.frames = frames
    }

    func take() -> [CapturedFrame] {
        lock.lock()
        defer { lock.unlock() }
        let taken = frames
        frames = []
        return taken
    }
}

nonisolated extension FrameRecord {
    static func makeRecords(from analysis: AnalysisResult, yaws: [Double?]) -> [FrameRecord] {
        analysis.positions.indices.map { i in
            let position = analysis.positions[i]
            var record = FrameRecord(fileName: String(format: "%02d.png", i), yaw: yaws[i],
                                     autoX: position.x, autoY: position.y)
            record.autoAngle = analysis.angles[i]
            record.rotation = analysis.rotations?[i]
            if i > 0 {
                let pair = analysis.pairs[i - 1]
                record.alignSource = pair.source
                record.alignRMS = pair.rms
                record.alignShift = simd_length(pair.shift)
                record.alignAngle = pair.angle
            }
            return record
        }
    }
}
