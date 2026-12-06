import Foundation

nonisolated enum AdjustmentTool: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto, exposure, brightness, contrast, highlights, shadows
    case saturation, warmth, tint, localContrast, sharpness, vignette

    var id: String { rawValue }

    /// Spatial and image-global tools only make sense on the whole panorama.
    var allowsFragmentScope: Bool {
        switch self {
        case .auto, .localContrast, .vignette: return false
        default: return true
        }
    }
}

/// Values in −100…100; a missing key means 0.
nonisolated struct Adjustments: Codable, Sendable, Equatable {
    var values: [String: Float] = [:]

    subscript(tool: AdjustmentTool) -> Float {
        get { values[tool.rawValue] ?? 0 }
        set { values[tool.rawValue] = abs(newValue) < 0.5 ? nil : newValue }
    }

    var isIdentity: Bool { values.isEmpty }
}
