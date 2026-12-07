import SwiftUI
import Observation

nonisolated enum ThemeMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return String(localized: "System")
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

nonisolated struct SettingsValues: Codable, Sendable, Equatable {
    var theme: ThemeMode = .system
    var autoCapture = true
    var overlap: Double = 0.4
    var maxFrames = 12
    var resolution: CaptureResolution = .hd720
    var haptics = true
    var showHorizon = true
    var stitch = StitchOptions()
    /// Decay length of the seam correction ℓ = 1/√λ, pixels.
    var smoothingLength: Double = 220
    var autoSaveToPhotos = false
    var exportFormat: ExportFormat = .jpeg
    var keepFrames = true
    var showInfoAfterProcessing = false
    var developerMode = false
    var developerMotionLog = true

    init() {}

    var lambda: Float { Float(1 / (smoothingLength * smoothingLength)) }

    /// The frame limit also depends on the frame size.
    var frameLimit: Int { min(maxFrames, resolution.frameLimit) }

    /// Method options are stored as flat keys, as in earlier versions.
    private enum CodingKeys: String, CodingKey {
        case theme, autoCapture, overlap, maxFrames, resolution, haptics, showHorizon
        /// Earlier versions stored the choice between 720p and 1080p as a flag.
        case fullHD
        case estimateRoll, alignment, seam, blend, exposureCompensation, straighten, removeGhosts, rotationModel, seamAlignment
        case smoothingLength, autoSaveToPhotos, exportFormat, keepFrames, showInfoAfterProcessing
        case developerMode, developerMotionLog = "devMotionLog"
    }

    /// Missing keys (e.g. after an app update) and unknown values fall back to defaults;
    /// the other settings are preserved.
    init(from decoder: Decoder) throws {
        let d = SettingsValues()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = c.decodeLeniently(ThemeMode.self, forKey: .theme) ?? d.theme
        autoCapture = c.decodeLeniently(Bool.self, forKey: .autoCapture) ?? d.autoCapture
        overlap = c.decodeLeniently(Double.self, forKey: .overlap) ?? d.overlap
        maxFrames = c.decodeLeniently(Int.self, forKey: .maxFrames) ?? d.maxFrames
        resolution = c.decodeLeniently(CaptureResolution.self, forKey: .resolution)
            ?? c.decodeLeniently(Bool.self, forKey: .fullHD).map { $0 ? .hd1080 : .hd720 } ?? d.resolution
        haptics = c.decodeLeniently(Bool.self, forKey: .haptics) ?? d.haptics
        showHorizon = c.decodeLeniently(Bool.self, forKey: .showHorizon) ?? d.showHorizon
        stitch = StitchOptions(
            estimateRoll: c.decodeLeniently(Bool.self, forKey: .estimateRoll) ?? d.stitch.estimateRoll,
            alignment: c.decodeLeniently(AlignmentMethod.self, forKey: .alignment) ?? d.stitch.alignment,
            seam: c.decodeLeniently(SeamMethod.self, forKey: .seam) ?? d.stitch.seam,
            blend: c.decodeLeniently(BlendMethod.self, forKey: .blend) ?? d.stitch.blend,
            exposureCompensation: c.decodeLeniently(Bool.self, forKey: .exposureCompensation) ?? d.stitch.exposureCompensation,
            straighten: c.decodeLeniently(Bool.self, forKey: .straighten) ?? d.stitch.straighten,
            removeGhosts: c.decodeLeniently(Bool.self, forKey: .removeGhosts) ?? d.stitch.removeGhosts,
            rotationModel: c.decodeLeniently(Bool.self, forKey: .rotationModel) ?? d.stitch.rotationModel,
            seamAlignment: c.decodeLeniently(Bool.self, forKey: .seamAlignment) ?? d.stitch.seamAlignment)
        smoothingLength = c.decodeLeniently(Double.self, forKey: .smoothingLength) ?? d.smoothingLength
        autoSaveToPhotos = c.decodeLeniently(Bool.self, forKey: .autoSaveToPhotos) ?? d.autoSaveToPhotos
        exportFormat = c.decodeLeniently(ExportFormat.self, forKey: .exportFormat) ?? d.exportFormat
        keepFrames = c.decodeLeniently(Bool.self, forKey: .keepFrames) ?? d.keepFrames
        showInfoAfterProcessing = c.decodeLeniently(Bool.self, forKey: .showInfoAfterProcessing) ?? d.showInfoAfterProcessing
        developerMode = c.decodeLeniently(Bool.self, forKey: .developerMode) ?? d.developerMode
        developerMotionLog = c.decodeLeniently(Bool.self, forKey: .developerMotionLog) ?? d.developerMotionLog
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(theme, forKey: .theme)
        try c.encode(autoCapture, forKey: .autoCapture)
        try c.encode(overlap, forKey: .overlap)
        try c.encode(maxFrames, forKey: .maxFrames)
        try c.encode(resolution, forKey: .resolution)
        try c.encode(haptics, forKey: .haptics)
        try c.encode(showHorizon, forKey: .showHorizon)
        try c.encode(stitch.estimateRoll, forKey: .estimateRoll)
        try c.encode(stitch.alignment, forKey: .alignment)
        try c.encode(stitch.seam, forKey: .seam)
        try c.encode(stitch.blend, forKey: .blend)
        try c.encode(stitch.exposureCompensation, forKey: .exposureCompensation)
        try c.encode(stitch.straighten, forKey: .straighten)
        try c.encode(stitch.removeGhosts, forKey: .removeGhosts)
        try c.encode(stitch.rotationModel, forKey: .rotationModel)
        try c.encode(stitch.seamAlignment, forKey: .seamAlignment)
        try c.encode(smoothingLength, forKey: .smoothingLength)
        try c.encode(autoSaveToPhotos, forKey: .autoSaveToPhotos)
        try c.encode(exportFormat, forKey: .exportFormat)
        try c.encode(keepFrames, forKey: .keepFrames)
        try c.encode(showInfoAfterProcessing, forKey: .showInfoAfterProcessing)
        try c.encode(developerMode, forKey: .developerMode)
        try c.encode(developerMotionLog, forKey: .developerMotionLog)
    }
}

@Observable
final class AppSettings {
    private static let key = "pano.settings"

    var values: SettingsValues {
        didSet { save() }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(SettingsValues.self, from: data) {
            values = decoded
        } else {
            values = SettingsValues()
        }
    }

    func reset() {
        values = SettingsValues()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(values) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
