import Foundation

/// The editor's "Snap to neighbour" result. Kept apart from the automatic pair alignment, which is
/// measured against the previous frame and must stay as the pipeline produced it.
nonisolated struct ManualRefinement: Codable, Sendable, Equatable {
    var method: AlignmentMethod
    /// Index of the frame it was refined against: the nearest included one, not necessarily the previous.
    var referenceIndex: Int
    /// Roll relative to the reference frame, radians.
    var angle: Float
    var rms: Float
}

nonisolated struct FrameRecord: Codable, Sendable {
    var fileName: String
    var yaw: Double?
    /// Camera rotation for the three-angle model (3×3, row-major); nil for the shift-and-roll model.
    var rotation: [Double]?
    /// Automatically found position (full-size pixels, before cropping).
    var autoX: Float
    var autoY: Float
    var manualDX: Float = 0
    var manualDY: Float = 0
    /// Frame roll in radians: automatic and manual correction.
    var autoAngle: Float = 0
    var manualAngle: Float = 0
    /// Manual exposure multiplier on top of automatic compensation.
    var exposureGain: Float = 1
    var included = true
    var priority = false
    var adjustments = Adjustments()
    /// Automatic gains from the last render.
    var autoGain = SIMD3<Float>(1, 1, 1)
    /// Automatic alignment relative to the previous frame (nil for the first); never changed by edits.
    var alignSource: AlignmentSource?
    var alignRMS: Float?
    var alignShift: Float?
    /// Roll relative to the previous frame, radians.
    var alignAngle: Float?
    /// Set while the manual position comes from "Snap to neighbour"; absent in older projects.
    var manualRefinement: ManualRefinement?
    var rect: FragmentRect?

    var x: Float { autoX + manualDX }
    var y: Float { autoY + manualDY }
    var angle: Float { autoAngle + manualAngle }

    var hasManualPosition: Bool { manualDX != 0 || manualDY != 0 || manualAngle != 0 }

    /// How the frame got its current position: the manual refinement if there is one, otherwise the
    /// automatic alignment.
    var positionSource: AlignmentSource? {
        manualRefinement.map { AlignmentSource(initial: .manual, refinement: $0.method) } ?? alignSource
    }

    var layout: FrameLayout {
        FrameLayout(position: SIMD2(x, y), angle: angle, included: included, priority: priority,
                    exposureGain: exposureGain, adjustments: adjustments)
    }

    init(fileName: String, yaw: Double?, autoX: Float, autoY: Float) {
        self.fileName = fileName
        self.yaw = yaw
        self.autoX = autoX
        self.autoY = autoY
    }

    private enum CodingKeys: String, CodingKey {
        case fileName = "file", yaw, rotation, autoX, autoY, manualDX, manualDY, autoAngle, manualAngle
        case exposureGain = "exposure", included, priority, adjustments, autoGain
        case alignSource, alignMethod, alignRMS, alignShift, alignAngle, manualRefinement, rect
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fileName = try c.decode(String.self, forKey: .fileName)
        yaw = c.decodeLeniently(Double.self, forKey: .yaw)
        rotation = c.decodeLeniently([Double].self, forKey: .rotation)
        autoX = c.decodeLeniently(Float.self, forKey: .autoX) ?? 0
        autoY = c.decodeLeniently(Float.self, forKey: .autoY) ?? 0
        manualDX = c.decodeLeniently(Float.self, forKey: .manualDX) ?? 0
        manualDY = c.decodeLeniently(Float.self, forKey: .manualDY) ?? 0
        autoAngle = c.decodeLeniently(Float.self, forKey: .autoAngle) ?? 0
        manualAngle = c.decodeLeniently(Float.self, forKey: .manualAngle) ?? 0
        exposureGain = c.decodeLeniently(Float.self, forKey: .exposureGain) ?? 1
        included = c.decodeLeniently(Bool.self, forKey: .included) ?? true
        priority = c.decodeLeniently(Bool.self, forKey: .priority) ?? false
        adjustments = c.decodeLeniently(Adjustments.self, forKey: .adjustments) ?? Adjustments()
        autoGain = c.decodeLeniently(SIMD3<Float>.self, forKey: .autoGain) ?? SIMD3(1, 1, 1)
        alignSource = c.decodeLeniently(AlignmentSource.self, forKey: .alignSource)
            ?? c.decodeLeniently(String.self, forKey: .alignMethod).flatMap(AlignmentSource.init(legacyDescription:))
        alignRMS = c.decodeLeniently(Float.self, forKey: .alignRMS)
        alignShift = c.decodeLeniently(Float.self, forKey: .alignShift)
        alignAngle = c.decodeLeniently(Float.self, forKey: .alignAngle)
        manualRefinement = c.decodeLeniently(ManualRefinement.self, forKey: .manualRefinement)
        rect = c.decodeLeniently(FragmentRect.self, forKey: .rect)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fileName, forKey: .fileName)
        try c.encodeIfPresent(yaw, forKey: .yaw)
        try c.encodeIfPresent(rotation, forKey: .rotation)
        try c.encode(autoX, forKey: .autoX)
        try c.encode(autoY, forKey: .autoY)
        try c.encode(manualDX, forKey: .manualDX)
        try c.encode(manualDY, forKey: .manualDY)
        try c.encode(autoAngle, forKey: .autoAngle)
        try c.encode(manualAngle, forKey: .manualAngle)
        try c.encode(exposureGain, forKey: .exposureGain)
        try c.encode(included, forKey: .included)
        try c.encode(priority, forKey: .priority)
        try c.encode(adjustments, forKey: .adjustments)
        try c.encode(autoGain, forKey: .autoGain)
        try c.encodeIfPresent(alignSource, forKey: .alignSource)
        try c.encodeIfPresent(alignRMS, forKey: .alignRMS)
        try c.encodeIfPresent(alignShift, forKey: .alignShift)
        try c.encodeIfPresent(alignAngle, forKey: .alignAngle)
        try c.encodeIfPresent(manualRefinement, forKey: .manualRefinement)
        try c.encodeIfPresent(rect, forKey: .rect)
    }
}

/// Source frames are stored as-is; alignment, manual edits and adjustments are parameters, so any edit
/// is reversible and the panorama can be re-rendered from the same frames.
/// project.json must be readable by older and newer app versions, so decoding is lenient: missing keys
/// and unknown values fall back to defaults.
nonisolated struct PanoProject: Codable, Sendable, Identifiable {
    var id: UUID
    var number: Int
    /// Name given by the user; nil while the project still has its numbered default title.
    var name: String?
    var creationDate: Date
    var modificationDate: Date
    var edited = false
    /// In frame pixels.
    var focalLength: Float
    var frameWidth: Int
    var frameHeight: Int
    var sweepDegrees: Double
    var frames: [FrameRecord]
    var shear: Float
    var lambda: Float
    var adjustments = Adjustments()
    var options = StitchOptions()
    /// false when source frames were not saved; fragments cannot be edited.
    var framesSaved = true
    var resultWidth = 0
    var resultHeight = 0
    /// Seams in result pixels: for each pair of adjacent included frames, one column per row.
    var seamColumns: [[Int]] = []
    var timings: [StageTiming] = []

    var megapixels: Double { Double(resultWidth * resultHeight) / 1_000_000 }

    var includedCount: Int { frames.filter(\.included).count }

    var canEdit: Bool { framesSaved }

    /// A project without stored options predates the motion mask, the rotation model and seam alignment,
    /// so it must re-render without them (the same rule as for missing keys inside `StitchOptions`).
    private static let optionsBeforeTheyWereStored = StitchOptions(removeGhosts: false, rotationModel: false,
                                                                   seamAlignment: false)

    init(id: UUID, number: Int, creationDate: Date, focalLength: Float, frameWidth: Int, frameHeight: Int,
         sweepDegrees: Double, frames: [FrameRecord], shear: Float, lambda: Float) {
        self.id = id
        self.number = number
        self.creationDate = creationDate
        self.modificationDate = creationDate
        self.focalLength = focalLength
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.sweepDegrees = sweepDegrees
        self.frames = frames
        self.shear = shear
        self.lambda = lambda
    }

    static let maxNameLength = 60

    /// A name as it is stored: without surrounding whitespace or line breaks, at most `maxNameLength`
    /// characters; nil when nothing is left.
    static func normalizedName(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
    }

    /// Frame size relative to 1080p, for scaling pixel-based render tuning (1 up to 1080p).
    var detail: Float { PanoramaStitcher.detail(frameWidth: frameWidth, frameHeight: frameHeight) }

    mutating func apply(_ render: RenderResult) {
        resultWidth = render.image.width
        resultHeight = render.image.height
        seamColumns = render.seamColumns
        for i in frames.indices {
            frames[i].rect = render.rects[i]
            if let gain = render.gains[i] { frames[i].autoGain = gain }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, number, name, creationDate = "created", modificationDate = "modified", edited
        case focalLength = "focal", frameWidth, frameHeight, sweepDegrees, frames, shear, lambda, adjustments
        case options, framesSaved = "hasFrames", resultWidth, resultHeight, seamColumns = "seams", timings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        number = c.decodeLeniently(Int.self, forKey: .number) ?? 0
        name = c.decodeLeniently(String.self, forKey: .name).flatMap(Self.normalizedName)
        creationDate = c.decodeLeniently(Date.self, forKey: .creationDate) ?? .distantPast
        modificationDate = c.decodeLeniently(Date.self, forKey: .modificationDate) ?? creationDate
        edited = c.decodeLeniently(Bool.self, forKey: .edited) ?? false
        focalLength = try c.decode(Float.self, forKey: .focalLength)
        frameWidth = try c.decode(Int.self, forKey: .frameWidth)
        frameHeight = try c.decode(Int.self, forKey: .frameHeight)
        sweepDegrees = c.decodeLeniently(Double.self, forKey: .sweepDegrees) ?? 0
        frames = try c.decode([FrameRecord].self, forKey: .frames)
        shear = c.decodeLeniently(Float.self, forKey: .shear) ?? 0
        lambda = c.decodeLeniently(Float.self, forKey: .lambda) ?? PanoramaStitcher.defaultLambda
        adjustments = c.decodeLeniently(Adjustments.self, forKey: .adjustments) ?? Adjustments()
        options = c.decodeLeniently(StitchOptions.self, forKey: .options) ?? Self.optionsBeforeTheyWereStored
        framesSaved = c.decodeLeniently(Bool.self, forKey: .framesSaved) ?? true
        resultWidth = c.decodeLeniently(Int.self, forKey: .resultWidth) ?? 0
        resultHeight = c.decodeLeniently(Int.self, forKey: .resultHeight) ?? 0
        seamColumns = c.decodeLeniently([[Int]].self, forKey: .seamColumns) ?? []
        timings = (c.decodeLeniently([StoredStageTiming].self, forKey: .timings) ?? []).map(\.timing)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(number, forKey: .number)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(creationDate, forKey: .creationDate)
        try c.encode(modificationDate, forKey: .modificationDate)
        try c.encode(edited, forKey: .edited)
        try c.encode(focalLength, forKey: .focalLength)
        try c.encode(frameWidth, forKey: .frameWidth)
        try c.encode(frameHeight, forKey: .frameHeight)
        try c.encode(sweepDegrees, forKey: .sweepDegrees)
        try c.encode(frames, forKey: .frames)
        try c.encode(shear, forKey: .shear)
        try c.encode(lambda, forKey: .lambda)
        try c.encode(adjustments, forKey: .adjustments)
        try c.encode(options, forKey: .options)
        try c.encode(framesSaved, forKey: .framesSaved)
        try c.encode(resultWidth, forKey: .resultWidth)
        try c.encode(resultHeight, forKey: .resultHeight)
        try c.encode(seamColumns, forKey: .seamColumns)
        try c.encode(timings, forKey: .timings)
    }
}
