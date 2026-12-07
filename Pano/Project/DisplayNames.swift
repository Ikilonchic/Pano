// Display text lives here; the Imaging and Project types store only data.

import Foundation

nonisolated extension AlignmentMethod {
    var title: String {
        switch self {
        case .gaussNewton: return String(localized: "Gauss–Newton")
        case .ecc: return String(localized: "ECC")
        case .featuresOnly: return String(localized: "Keypoints only")
        }
    }

    var hint: String {
        switch self {
        case .gaussNewton: return String(localized: "Fast and accurate variational method — recommended.")
        case .ecc: return String(localized: "Maximises correlation instead of the sum of squares: same accuracy, but about twice as slow.")
        case .featuresOnly: return String(localized: "No variational refinement: fastest, but shifts of 1–10 pixels are possible.")
        }
    }

    /// Short form used in pair alignment descriptions, e.g. "keypoints → refined".
    var refinementTitle: String {
        switch self {
        case .gaussNewton: return String(localized: "refined")
        case .ecc: return String(localized: "ECC")
        case .featuresOnly: return ""
        }
    }
}

nonisolated extension SeamMethod {
    var title: String {
        switch self {
        case .dynamicProgramming: return String(localized: "Dynamic programming")
        case .graphCut: return String(localized: "Graph cut")
        }
    }

    var hint: String {
        switch self {
        case .dynamicProgramming: return String(localized: "The seam runs top to bottom — fast and predictable.")
        case .graphCut: return String(localized: "The seam can go around objects and turn back: less visible on textures, but 20–40 times slower.")
        }
    }
}

nonisolated extension BlendMethod {
    var title: String {
        switch self {
        case .poisson: return String(localized: "Gradient")
        case .multiband: return String(localized: "Multi-band")
        case .feather: return String(localized: "Feather")
        case .none: return String(localized: "Seam only")
        }
    }

    var hint: String {
        switch self {
        case .poisson: return String(localized: "Poisson equation: hides brightness differences at seams best.")
        case .multiband: return String(localized: "Laplacian pyramids: keeps detail sharp, but brightness differences may remain.")
        case .feather: return String(localized: "Weighted averaging: simplest, but imprecise alignment can cause ghosting.")
        case .none: return String(localized: "No blending: the boundary between frames is visible — for comparison.")
        }
    }
}

nonisolated extension AdjustmentTool {
    var title: String {
        switch self {
        case .auto: return String(localized: "Auto")
        case .exposure: return String(localized: "Exposure")
        case .brightness: return String(localized: "Brightness")
        case .contrast: return String(localized: "Contrast")
        case .highlights: return String(localized: "Highlights")
        case .shadows: return String(localized: "Shadows")
        case .saturation: return String(localized: "Saturation")
        case .warmth: return String(localized: "Warmth")
        case .tint: return String(localized: "Tint")
        case .localContrast: return String(localized: "Local contrast")
        case .sharpness: return String(localized: "Sharpness")
        case .vignette: return String(localized: "Vignette")
        }
    }

    var symbol: String {
        switch self {
        case .auto: return "wand.and.stars"
        case .exposure: return "plusminus.circle"
        case .brightness: return "sun.max"
        case .contrast: return "circle.lefthalf.filled"
        case .highlights: return "sun.max.fill"
        case .shadows: return "moon.fill"
        case .saturation: return "drop.fill"
        case .warmth: return "thermometer.medium"
        case .tint: return "paintpalette"
        case .localContrast: return "camera.filters"
        case .sharpness: return "triangle"
        case .vignette: return "circle.dashed"
        }
    }
}

nonisolated extension StitchStage {
    var title: String {
        switch self {
        case .projection: return String(localized: "Projecting onto a cylinder")
        case .alignment: return String(localized: "Aligning frames")
        case .exposure: return String(localized: "Exposure compensation")
        case .seams: return String(localized: "Finding optimal seams")
        case .blending: return String(localized: "Gradient-domain blending")
        case .saving: return String(localized: "Saving project")
        }
    }
}

nonisolated extension StitchProgressDetail {
    var text: String {
        switch self {
        case .none:
            return ""
        case .frames(let count):
            return String.frameCount(count)
        case .preparingFeatures:
            return String(localized: "building pyramids and keypoints")
        case .pair(let index, let count, let source):
            guard let source else { return String(localized: "pair \(index + 1) of \(count)") }
            return String(localized: "pair \(index + 1) of \(count) · \(source.title)")
        case .includedFrames(let included, let total):
            return String(localized: "\(included) of \(total) frames")
        case .seams(let count):
            return String(localized: "\(count) seams")
        case .blending(let method):
            return method.title
        case .saving:
            return String(localized: "frames, settings, result")
        }
    }
}

nonisolated extension InitialEstimate {
    var title: String {
        switch self {
        case .features: return String(localized: "keypoints")
        case .correlation: return String(localized: "correlation")
        case .gyroscope: return String(localized: "gyroscope")
        case .manual: return String(localized: "manual")
        }
    }
}

nonisolated extension AlignmentSource {
    var title: String {
        guard let refinement, refinement != .featuresOnly else { return initial.title }
        return "\(initial.title) → \(refinement.refinementTitle)"
    }
}

nonisolated extension BenchmarkStep {
    var title: String {
        switch self {
        case .alignment(let method): return method.title
        case .render(let seam, let blend): return "\(seam.title) + \(blend.title)"
        }
    }
}

nonisolated extension TimingStage {
    var title: String {
        switch self {
        case .projection: return String(localized: "Cylindrical projection")
        case .features: return String(localized: "Pyramids and keypoints")
        case .pairAlignment: return String(localized: "Pairwise alignment")
        case .rotationModel: return String(localized: "Camera rotation model")
        case .exposure: return String(localized: "Exposure compensation")
        case .seams: return String(localized: "Seam search")
        case .seamAlignment: return String(localized: "Alignment along seams")
        case .blending: return String(localized: "Blending")
        case .other: return String(localized: "Other")
        }
    }
}

nonisolated extension PanoProject {
    /// The numbered title of a project that has no name of its own.
    var defaultTitle: String { String(localized: "Panorama \(number)") }

    var title: String { name ?? defaultTitle }
}

nonisolated extension String {
    /// Plural variants are defined in the String Catalog.
    static func frameCount(_ count: Int) -> String {
        String(localized: "\(count) frames")
    }
}
