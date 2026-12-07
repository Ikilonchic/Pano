import Foundation

nonisolated struct CapturedFrame: Sendable {
    let image: RGBAImage
    /// In frame pixels.
    let focalLength: Float
    /// Accumulated yaw about the vertical axis (rad); nil without a gyroscope.
    let yaw: Double?
}

nonisolated enum StitchError: LocalizedError {
    case notEnoughFrames
    case alignmentFailed(Int)
    case emptyResult

    var errorDescription: String? {
        switch self {
        case .notEnoughFrames:
            return String(localized: "At least two frames are needed.")
        case .alignmentFailed(let index):
            return String(localized: "Couldn’t match frames \(index + 1) and \(index + 2). Move more slowly, with more overlap.")
        case .emptyResult:
            return String(localized: "Couldn’t build the panorama.")
        }
    }
}

// MARK: - Stages and progress

nonisolated enum StitchStage: Int, CaseIterable, Sendable, Hashable {
    case projection, alignment, exposure, seams, blending, saving
}

nonisolated enum StitchProgressDetail: Sendable, Equatable {
    case none
    case frames(Int)
    case preparingFeatures
    case pair(index: Int, count: Int, source: AlignmentSource?)
    case includedFrames(Int, total: Int)
    case seams(Int)
    case blending(BlendMethod)
    case saving
}

typealias StitchProgress = @Sendable (StitchStage, StitchProgressDetail) -> Void

/// Measured stage durations are persisted in the project.
nonisolated enum TimingStage: String, Codable, CaseIterable, Sendable {
    case projection, features, pairAlignment, rotationModel, exposure, seams, seamAlignment, blending, other
}

nonisolated struct StageTiming: Codable, Sendable {
    var stage: TimingStage
    var seconds: Double
}

nonisolated struct StageClock {
    private(set) var timings: [StageTiming] = []
    private var last = DispatchTime.now().uptimeNanoseconds

    mutating func lap(_ stage: TimingStage) {
        let now = DispatchTime.now().uptimeNanoseconds
        timings.append(StageTiming(stage: stage, seconds: Double(now - last) / 1e9))
        last = now
    }
}

// MARK: - Alignment

nonisolated enum InitialEstimate: String, Codable, Sendable {
    case features, correlation, gyroscope, manual
}

/// `refinement` is nil when the initial estimate was kept unrefined.
nonisolated struct AlignmentSource: Codable, Sendable, Equatable {
    var initial: InitialEstimate
    var refinement: AlignmentMethod?
}

nonisolated struct PairAlignment: Sendable {
    /// Shift and roll of frame k+1 in frame k's coordinates: p_k = R(φ)·(p_{k+1} − c) + c + t.
    var shift: SIMD2<Float>
    var angle: Float = 0
    var source: AlignmentSource
    var rms: Float?
}

nonisolated struct AnalysisResult: Sendable {
    var warped: [WarpedFrame]
    var pairs: [PairAlignment]
    /// Automatic frame positions (full-size pixels) and roll (radians).
    var positions: [SIMD2<Float>]
    var angles: [Float]
    var shear: Float
    var timings: [StageTiming]
    /// Three-angle-model rotations (9 values per frame, row-major); nil for the shift-and-roll model.
    var rotations: [[Double]]? = nil
}

// MARK: - Render

nonisolated struct FrameLayout: Sendable {
    /// Full-size pixels.
    var position: SIMD2<Float>
    var angle: Float
    var included = true
    /// In an overlap with a non-priority frame, this frame is shown entirely.
    var priority = false
    /// Manual exposure multiplier on top of automatic compensation.
    var exposureGain: Float = 1
    var adjustments = Adjustments()
}

/// Normalized to the result size (0…1).
nonisolated struct FragmentRect: Codable, Sendable, Equatable {
    var x: Float
    var y: Float
    var width: Float
    var height: Float
}

nonisolated struct RenderResult: Sendable {
    var image: RGBAImage
    /// Seams between x-adjacent included frames: a result-pixel column for every row.
    var seamColumns: [[Int]]
    /// Per frame in capture order; nil if the frame is excluded.
    var rects: [FragmentRect?]
    var gains: [SIMD3<Float>?]
    var timings: [StageTiming]
    /// Included frames sorted by x, with the gains used in the render; empty if the render was asked not to
    /// keep its source frames.
    var placements: [FramePlacement]
    /// Top-left corner of the result on the canvas (pixels at render scale).
    var originX: Int
    var originY: Int
}
