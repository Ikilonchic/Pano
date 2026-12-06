// Algorithm choices per stage. Stored in the project so the editor re-renders a panorama the way it was built;
// UI names live in Project/DisplayNames.swift.

import Foundation

nonisolated enum AlignmentMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case gaussNewton, ecc, featuresOnly
    var id: String { rawValue }
}

nonisolated enum SeamMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case dynamicProgramming, graphCut
    var id: String { rawValue }
}

nonisolated enum BlendMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case poisson, multiband, feather, none
    var id: String { rawValue }
}

nonisolated struct StitchOptions: Codable, Sendable, Equatable {
    var estimateRoll = true
    var alignment: AlignmentMethod = .gaussNewton
    var seam: SeamMethod = .dynamicProgramming
    var blend: BlendMethod = .poisson
    var exposureCompensation = true
    var straighten = true
    /// Seams avoid moving objects (GhostDetector motion mask).
    var removeGhosts = true
    /// Three-angle camera rotation model (RotationModel) instead of shift and roll on the cylinder.
    var rotationModel = true
    var seamAlignment = true

    init(estimateRoll: Bool = true, alignment: AlignmentMethod = .gaussNewton, seam: SeamMethod = .dynamicProgramming,
         blend: BlendMethod = .poisson, exposureCompensation: Bool = true, straighten: Bool = true,
         removeGhosts: Bool = true, rotationModel: Bool = true, seamAlignment: Bool = true) {
        self.estimateRoll = estimateRoll
        self.alignment = alignment
        self.seam = seam
        self.blend = blend
        self.exposureCompensation = exposureCompensation
        self.straighten = straighten
        self.removeGhosts = removeGhosts
        self.rotationModel = rotationModel
        self.seamAlignment = seamAlignment
    }

    private enum CodingKeys: String, CodingKey {
        case estimateRoll, alignment, seam, blend, exposureCompensation, straighten, removeGhosts, rotationModel
        case seamAlignment, gradientBlending
    }

    /// Missing keys and unknown values (a method from a newer version) fall back to defaults.
    /// First-version projects stored blending as the `gradientBlending` flag.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = StitchOptions()
        estimateRoll = c.decodeLeniently(Bool.self, forKey: .estimateRoll) ?? defaults.estimateRoll
        alignment = c.decodeLeniently(AlignmentMethod.self, forKey: .alignment) ?? defaults.alignment
        seam = c.decodeLeniently(SeamMethod.self, forKey: .seam) ?? defaults.seam
        if let method = c.decodeLeniently(BlendMethod.self, forKey: .blend) {
            blend = method
        } else if let gradient = c.decodeLeniently(Bool.self, forKey: .gradientBlending) {
            blend = gradient ? .poisson : .none
        } else {
            blend = defaults.blend
        }
        exposureCompensation = c.decodeLeniently(Bool.self, forKey: .exposureCompensation) ?? defaults.exposureCompensation
        straighten = c.decodeLeniently(Bool.self, forKey: .straighten) ?? defaults.straighten
        // Projects built before the motion mask decode to false so they re-render as they were.
        removeGhosts = c.decodeLeniently(Bool.self, forKey: .removeGhosts) ?? false
        // Likewise, older projects keep the shift-and-roll model and no seam alignment.
        rotationModel = c.decodeLeniently(Bool.self, forKey: .rotationModel) ?? false
        seamAlignment = c.decodeLeniently(Bool.self, forKey: .seamAlignment) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(estimateRoll, forKey: .estimateRoll)
        try c.encode(alignment, forKey: .alignment)
        try c.encode(seam, forKey: .seam)
        try c.encode(blend, forKey: .blend)
        try c.encode(exposureCompensation, forKey: .exposureCompensation)
        try c.encode(straighten, forKey: .straighten)
        try c.encode(removeGhosts, forKey: .removeGhosts)
        try c.encode(rotationModel, forKey: .rotationModel)
        try c.encode(seamAlignment, forKey: .seamAlignment)
    }
}

nonisolated extension KeyedDecodingContainer {
    /// nil if the key is missing or undecodable (e.g. an unknown enum case), so saved data stays
    /// readable by both older and newer app versions.
    func decodeLeniently<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}
