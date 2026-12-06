// Reading projects saved by earlier app versions, which stored localized (Ukrainian) names where current
// ones store stable identifiers. Kept out of Imaging: the numerical core knows nothing about saved files.

import Foundation

nonisolated extension TimingStage {
    /// Stage names stored by projects from earlier versions.
    init(legacyName: String) {
        switch legacyName {
        case "Циліндрична проєкція": self = .projection
        case "Піраміди і ключові точки": self = .features
        case "Вирівнювання пар": self = .pairAlignment
        case "Компенсація експозиції": self = .exposure
        case "Пошук швів": self = .seams
        case "Змішування": self = .blending
        default: self = .other
        }
    }
}

nonisolated extension AlignmentSource {
    /// Parses the localized description string stored by earlier project versions.
    init?(legacyDescription: String) {
        let parts = legacyDescription.components(separatedBy: " → ")
        let initial: InitialEstimate
        switch parts.first {
        case "ключові точки": initial = .features
        case "кореляція": initial = .correlation
        case "гіроскоп": initial = .gyroscope
        case "вручну": initial = .manual
        default: return nil
        }
        let refinement: AlignmentMethod?
        switch parts.count > 1 ? parts[1] : nil {
        case "ECC": refinement = .ecc
        case "уточн.": refinement = .gaussNewton
        default: refinement = nil
        }
        self.init(initial: initial, refinement: refinement)
    }
}

/// A stage timing as stored in project.json. Earlier versions stored the stage's Ukrainian name under
/// `name`; a stage this version doesn't know (written by a newer one) becomes `.other`.
nonisolated struct StoredStageTiming: Decodable {
    let timing: StageTiming

    private enum CodingKeys: String, CodingKey { case stage, seconds, name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let stage = c.decodeLeniently(TimingStage.self, forKey: .stage)
            ?? TimingStage(legacyName: c.decodeLeniently(String.self, forKey: .name) ?? "")
        timing = StageTiming(stage: stage, seconds: c.decodeLeniently(Double.self, forKey: .seconds) ?? 0)
    }
}
