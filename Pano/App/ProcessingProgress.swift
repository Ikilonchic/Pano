import Observation
import UIKit

nonisolated enum StageState: Equatable, Sendable {
    case pending
    case active(StitchProgressDetail)
    case done(StitchProgressDetail)
}

@Observable
final class ProcessingProgress {
    private(set) var stages: [StitchStage: StageState] = [:]
    private(set) var thumbnails: [UIImage] = []
    private(set) var subtitle = ""
    /// Mosaic stitched live during capture, if any.
    private(set) var preview: UIImage?

    func begin(thumbnails: [UIImage], subtitle: String, preview: UIImage? = nil) {
        self.thumbnails = thumbnails
        self.preview = preview
        self.subtitle = subtitle
        stages = Dictionary(uniqueKeysWithValues: StitchStage.allCases.map { ($0, .pending) })
    }

    func update(_ stage: StitchStage, _ detail: StitchProgressDetail) {
        for previous in StitchStage.allCases where previous.rawValue < stage.rawValue {
            switch stages[previous] {
            case .active(let d): stages[previous] = .done(d)
            case .pending, nil: stages[previous] = .done(.none)
            case .done: break
            }
        }
        stages[stage] = .active(detail)
    }

    func finish() {
        thumbnails = []
        preview = nil
    }

    var fraction: Double {
        let done = stages.values.filter { if case .done = $0 { return true }; return false }.count
        let active = stages.values.contains { if case .active = $0 { return true }; return false }
        return (Double(done) + (active ? 0.5 : 0)) / Double(StitchStage.allCases.count)
    }
}
